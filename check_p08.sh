#!/bin/bash
# P08 4-, 5-, 6-, 7-qadamlar: o'lchovlar, eskirgan natija, invalidatsiya va issiq kalitni ILOVANGIZDA o'zi bajaradi,
# Docs/cache-experiment.md ni haqiqiy sonlar bilan yozadi. Docker Desktop ishlab turishi kerak.
# Ishga tushirish:  bash check_p08.sh      (taxminan 1-2 daqiqa)
set -e
cd "$(dirname "$0")"
PY=.venv/bin/python
if ! docker info >/dev/null 2>&1; then echo "XATO: Docker Desktop ishlamayapti. Uni ishga tushiring va 'Engine running' deguncha kuting."; exit 1; fi

mkdir -p /tmp/p08v
cp hotel_booking/api.py /tmp/p08_final_api.py
cp main.py /tmp/p08_final_main.py
APP_PID=""
stop_app() { if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; APP_PID=""; fi; }
restore_final() { cp /tmp/p08_final_api.py hotel_booking/api.py; cp /tmp/p08_final_main.py main.py; }
cleanup() { stop_app; restore_final; }
trap cleanup EXIT

cat > /tmp/p08v/api1.py << 'EOF_V'
# hotel_booking/api.py
"""The HTTP API: three endpoints that turn HTTP requests into BookingService calls and back,
and GET /stats with what the searches cost.

It lives outside the four modules and uses only their public contracts. main.py decides
which store the endpoints use, through unit_of_work.
"""
from __future__ import annotations

import re
import threading
from contextlib import AbstractContextManager
from datetime import date
from pathlib import Path
from typing import Any, Callable

from fastapi import Body, FastAPI
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, Response

from hotel_booking.reservations import BookingResult, BookingService, DateRange, Guest, Reservation, ReservationStore
from hotel_booking.rooms import Room

# One request's work: "with unit_of_work() as service:" gives the endpoint a BookingService,
# and whatever changed is saved when the with-block ends.
UnitOfWork = Callable[[], AbstractContextManager[BookingService]]

FIELDS = ("guestName", "guestEmail", "room", "checkIn", "checkOut")
BODY_DETAIL = "The body must be JSON with guestName, guestEmail, room, checkIn and checkOut."
DATE_DETAIL = "checkIn and checkOut must be dates such as 2026-11-12."


class Stats:
    """The four counters of GET /stats. FastAPI runs requests on several threads at once,
    so a lock makes every += 1 exact."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._counts = {"searches": 0, "databaseQueries": 0, "cacheHits": 0, "cacheMisses": 0}

    def add(self, name: str) -> None:
        with self._lock:
            self._counts[name] += 1

    def as_dict(self) -> dict[str, int]:
        with self._lock:
            return dict(self._counts)


class CountingReservationStore:
    """Passes every call on to the real store and counts it: each call is one question to the database."""

    def __init__(self, store: ReservationStore, stats: Stats) -> None:
        self._store = store
        self._stats = stats

    def count(self) -> int:
        self._stats.add("databaseQueries")
        return self._store.count()

    def has_overlap(self, room: Room, stay: DateRange) -> bool:
        self._stats.add("databaseQueries")
        return self._store.has_overlap(room, stay)

    def save(self, reservation: Reservation) -> None:
        self._stats.add("databaseQueries")
        self._store.save(reservation)

    def find(self, reservation_id: str) -> Reservation | None:
        self._stats.add("databaseQueries")
        return self._store.find(reservation_id)

    def count_confirmed(self, room: Room, stay: DateRange) -> int:
        self._stats.add("databaseQueries")
        return self._store.count_confirmed(room, stay)


def problem(status: int, title: str, detail: str) -> JSONResponse:
    """Problem details (RFC 9457): every error has the same three keys."""
    return JSONResponse({"title": title, "status": status, "detail": detail}, status,
                        media_type="application/problem+json")


def parse_date(text: Any) -> date | None:
    """A date written exactly like 2026-11-12, otherwise None."""
    if not isinstance(text, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", text):
        return None
    try:
        return date.fromisoformat(text)
    except ValueError:
        return None


def to_http(result: BookingResult) -> JSONResponse:
    """Turns a booking answer into an HTTP status code and a JSON body (L04)."""
    if result.outcome == "Accepted":
        return JSONResponse({"id": result.reservation_id, "status": "Confirmed",
                             "notificationFailed": result.notification_failed}, 201)
    if result.outcome == "Unavailable":
        return problem(409, "Unavailable", "The room is booked for at least one night of this stay.")
    return problem(400, "InvalidDates", "checkOut must be after checkIn.")


def create_app(rooms: list[Room], unit_of_work: UnitOfWork, stats: Stats) -> FastAPI:
    # Docs/openapi.yaml is the contract, so FastAPI must not publish one of its own.
    app = FastAPI(openapi_url=None, docs_url=None, redoc_url=None)

    @app.exception_handler(RequestValidationError)
    def not_json(request, error) -> JSONResponse:
        return problem(400, "InvalidRequest", BODY_DETAIL)

    @app.get("/openapi.yaml")
    def contract() -> Response:
        return Response(Path("Docs/openapi.yaml").read_text(encoding="utf-8"), media_type="application/yaml")

    @app.get("/stats")
    def read_stats() -> JSONResponse:
        return JSONResponse(stats.as_dict())

    @app.get("/rooms/availability")
    def find_free_rooms(checkIn: str = "", checkOut: str = "", limit: str = "20", after: str = "") -> JSONResponse:
        check_in, check_out = parse_date(checkIn), parse_date(checkOut)
        if check_in is None or check_out is None:
            return problem(400, "InvalidDates", DATE_DETAIL)
        stay = DateRange(check_in, check_out)
        if not stay.is_valid():
            return problem(400, "InvalidDates", "checkOut must be after checkIn.")
        if not re.fullmatch(r"[0-9]{1,3}", limit) or not 1 <= int(limit) <= 100:
            return problem(400, "InvalidRequest", "limit must be a whole number from 1 to 100.")

        stats.add("searches")
        with unit_of_work() as service:
            free = service.find_free_rooms(stay)
        # Cursor pagination (L04): the rooms after the last one the client has seen, in text order.
        rest = sorted((room for room in free if room.number > after), key=lambda room: room.number)
        page = rest[:int(limit)]
        return JSONResponse({
            "checkIn": checkIn, "checkOut": checkOut,
            "rooms": [{"number": room.number, "type": room.type} for room in page],
            "next": page[-1].number if len(rest) > len(page) else None,
        })

    @app.post("/reservations")
    def reserve(body: Any = Body(None)) -> JSONResponse:
        if not isinstance(body, dict) or not all(isinstance(body.get(field), str) and body[field] for field in FIELDS):
            return problem(400, "InvalidRequest", BODY_DETAIL)
        check_in, check_out = parse_date(body["checkIn"]), parse_date(body["checkOut"])
        if check_in is None or check_out is None:
            return problem(400, "InvalidDates", DATE_DETAIL)
        room = next((room for room in rooms if room.number == body["room"]), None)
        if room is None:
            return problem(400, "UnknownRoom", f"There is no room {body['room']}.")

        with unit_of_work() as service:
            result = service.reserve(Guest(body["guestName"], body["guestEmail"]), room, DateRange(check_in, check_out))
        return to_http(result)

    @app.delete("/reservations/{reservation_id}")
    def cancel(reservation_id: str) -> Response:
        with unit_of_work() as service:
            cancelled = service.cancel(reservation_id)
        if not cancelled:
            return problem(404, "NotFound", f"There is no confirmed reservation {reservation_id}.")
        return Response(status_code=204)

    return app
EOF_V
cat > /tmp/p08v/api3.py << 'EOF_V'
# hotel_booking/api.py
"""The HTTP API: three endpoints that turn HTTP requests into BookingService calls and back,
and GET /stats with what the searches cost.

It lives outside the four modules and uses only their public contracts. main.py decides
which store the endpoints use, through unit_of_work.
"""
from __future__ import annotations

import re
import threading
from contextlib import AbstractContextManager
from datetime import date
from pathlib import Path
from typing import Any, Callable

from fastapi import Body, FastAPI
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, Response

from hotel_booking.api_cache import AvailabilityCache
from hotel_booking.reservations import BookingResult, BookingService, DateRange, Guest, Reservation, ReservationStore
from hotel_booking.rooms import Room

# One request's work: "with unit_of_work() as service:" gives the endpoint a BookingService,
# and whatever changed is saved when the with-block ends.
UnitOfWork = Callable[[], AbstractContextManager[BookingService]]

FIELDS = ("guestName", "guestEmail", "room", "checkIn", "checkOut")
BODY_DETAIL = "The body must be JSON with guestName, guestEmail, room, checkIn and checkOut."
DATE_DETAIL = "checkIn and checkOut must be dates such as 2026-11-12."


class Stats:
    """The four counters of GET /stats. FastAPI runs requests on several threads at once,
    so a lock makes every += 1 exact."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._counts = {"searches": 0, "databaseQueries": 0, "cacheHits": 0, "cacheMisses": 0}

    def add(self, name: str) -> None:
        with self._lock:
            self._counts[name] += 1

    def as_dict(self) -> dict[str, int]:
        with self._lock:
            return dict(self._counts)


class CountingReservationStore:
    """Passes every call on to the real store and counts it: each call is one question to the database."""

    def __init__(self, store: ReservationStore, stats: Stats) -> None:
        self._store = store
        self._stats = stats

    def count(self) -> int:
        self._stats.add("databaseQueries")
        return self._store.count()

    def has_overlap(self, room: Room, stay: DateRange) -> bool:
        self._stats.add("databaseQueries")
        return self._store.has_overlap(room, stay)

    def save(self, reservation: Reservation) -> None:
        self._stats.add("databaseQueries")
        self._store.save(reservation)

    def find(self, reservation_id: str) -> Reservation | None:
        self._stats.add("databaseQueries")
        return self._store.find(reservation_id)

    def count_confirmed(self, room: Room, stay: DateRange) -> int:
        self._stats.add("databaseQueries")
        return self._store.count_confirmed(room, stay)


def problem(status: int, title: str, detail: str) -> JSONResponse:
    """Problem details (RFC 9457): every error has the same three keys."""
    return JSONResponse({"title": title, "status": status, "detail": detail}, status,
                        media_type="application/problem+json")


def parse_date(text: Any) -> date | None:
    """A date written exactly like 2026-11-12, otherwise None."""
    if not isinstance(text, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", text):
        return None
    try:
        return date.fromisoformat(text)
    except ValueError:
        return None


def to_http(result: BookingResult) -> JSONResponse:
    """Turns a booking answer into an HTTP status code and a JSON body (L04)."""
    if result.outcome == "Accepted":
        return JSONResponse({"id": result.reservation_id, "status": "Confirmed",
                             "notificationFailed": result.notification_failed}, 201)
    if result.outcome == "Unavailable":
        return problem(409, "Unavailable", "The room is booked for at least one night of this stay.")
    return problem(400, "InvalidDates", "checkOut must be after checkIn.")


def create_app(rooms: list[Room], unit_of_work: UnitOfWork, stats: Stats, cache: AvailabilityCache) -> FastAPI:
    # Docs/openapi.yaml is the contract, so FastAPI must not publish one of its own.
    app = FastAPI(openapi_url=None, docs_url=None, redoc_url=None)

    @app.exception_handler(RequestValidationError)
    def not_json(request, error) -> JSONResponse:
        return problem(400, "InvalidRequest", BODY_DETAIL)

    @app.get("/openapi.yaml")
    def contract() -> Response:
        return Response(Path("Docs/openapi.yaml").read_text(encoding="utf-8"), media_type="application/yaml")

    @app.get("/stats")
    def read_stats() -> JSONResponse:
        return JSONResponse(stats.as_dict())

    @app.get("/rooms/availability")
    def find_free_rooms(checkIn: str = "", checkOut: str = "", limit: str = "20", after: str = "") -> JSONResponse:
        check_in, check_out = parse_date(checkIn), parse_date(checkOut)
        if check_in is None or check_out is None:
            return problem(400, "InvalidDates", DATE_DETAIL)
        stay = DateRange(check_in, check_out)
        if not stay.is_valid():
            return problem(400, "InvalidDates", "checkOut must be after checkIn.")
        if not re.fullmatch(r"[0-9]{1,3}", limit) or not 1 <= int(limit) <= 100:
            return problem(400, "InvalidRequest", "limit must be a whole number from 1 to 100.")

        stats.add("searches")
        # Cache-aside (L04): Redis first; only on a miss ask PostgreSQL, then keep a copy.
        key = cache.key(checkIn, checkOut)
        cached = cache.get(key)
        if cached is not None:
            stats.add("cacheHits")
            numbers = cached.split(",")
            free = [room for room in rooms if room.number in numbers]
        else:
            stats.add("cacheMisses")
            with unit_of_work() as service:
                free = service.find_free_rooms(stay)
            cache.set(key, ",".join(sorted(room.number for room in free)))
        # Cursor pagination (L04): the rooms after the last one the client has seen, in text order.
        rest = sorted((room for room in free if room.number > after), key=lambda room: room.number)
        page = rest[:int(limit)]
        return JSONResponse({
            "checkIn": checkIn, "checkOut": checkOut,
            "rooms": [{"number": room.number, "type": room.type} for room in page],
            "next": page[-1].number if len(rest) > len(page) else None,
        })

    @app.post("/reservations")
    def reserve(body: Any = Body(None)) -> JSONResponse:
        if not isinstance(body, dict) or not all(isinstance(body.get(field), str) and body[field] for field in FIELDS):
            return problem(400, "InvalidRequest", BODY_DETAIL)
        check_in, check_out = parse_date(body["checkIn"]), parse_date(body["checkOut"])
        if check_in is None or check_out is None:
            return problem(400, "InvalidDates", DATE_DETAIL)
        room = next((room for room in rooms if room.number == body["room"]), None)
        if room is None:
            return problem(400, "UnknownRoom", f"There is no room {body['room']}.")

        with unit_of_work() as service:
            result = service.reserve(Guest(body["guestName"], body["guestEmail"]), room, DateRange(check_in, check_out))
        return to_http(result)

    @app.delete("/reservations/{reservation_id}")
    def cancel(reservation_id: str) -> Response:
        with unit_of_work() as service:
            cancelled = service.cancel(reservation_id)
        if not cancelled:
            return problem(404, "NotFound", f"There is no confirmed reservation {reservation_id}.")
        return Response(status_code=204)

    return app
EOF_V
cat > /tmp/p08v/main1.py << 'EOF_V'
# main.py
"""P08 - Hotel booking: the P07 app with a Redis cache for the free-room search.

python main.py          -> the API on http://localhost:5080 (first: docker compose up -d)
python main.py --demo   -> the P06 demo, with the data in lists
python main.py --race   -> two guests book the same room at the same moment
"""
from __future__ import annotations

import os
import sys
import threading
import time
from contextlib import contextmanager
from datetime import date

import uvicorn
from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from hotel_booking.api import CountingReservationStore, Stats, create_app
from hotel_booking.notifications.internal import EmailNotificationSender
from hotel_booking.reservations import BookingResult, BookingService, DateRange, Guest
from hotel_booking.reservations.internal import InMemoryReservationStore, PostgresReservationStore
from hotel_booking.rooms import Room
from hotel_booking.rooms.internal import InMemoryRoomCatalog, PostgresRoomCatalog

R7 = Room("R7", "Standard")
R8 = Room("R8", "Deluxe")
MAYA = Guest("Maya", "maya@example.com")
OMAR = Guest("Omar", "omar@example.com")
NORA = Guest("Nora", "nora@example.com")

# The wiring: the only app code that imports the internal modules.
CATALOG = InMemoryRoomCatalog([R7, R8])


def nov(check_in: int, check_out: int) -> DateRange:
    return DateRange(date(2026, 11, check_in), date(2026, 11, check_out))


def names(rooms: list[Room]) -> str:
    return ", ".join(room.number for room in rooms)


def run_demo() -> None:
    store = InMemoryReservationStore()
    email = EmailNotificationSender()
    service = BookingService(CATALOG.all(), store, email)

    print(f"Free rooms 12-14 Nov: {names(service.find_free_rooms(nov(12, 14)))}")
    print(f"Maya books R7 12-14 Nov: {service.reserve(MAYA, R7, nov(12, 14))}")
    print(f"Omar books R7 13-15 Nov: {service.reserve(OMAR, R7, nov(13, 15))}")
    print(f"Nora books R7 14-16 Nov: {service.reserve(NORA, R7, nov(14, 16))}")
    print(f"Omar books R8 15-15 Nov: {service.reserve(OMAR, R8, nov(15, 15))}")
    print(f"Free rooms 12-14 Nov: {names(service.find_free_rooms(nov(12, 14)))}")
    print(f"Maya cancels R101: {service.cancel('R101')}")
    print(f"Free rooms 12-14 Nov: {names(service.find_free_rooms(nov(12, 14)))}")
    print(f"Confirmation emails sent: {email.sent}")


def run_race() -> None:
    store = InMemoryReservationStore()
    # Each request now spends half a second between checking and saving.
    service = BookingService(CATALOG.all(), store, EmailNotificationSender(), slow_step_seconds=0.5)
    stay = nov(12, 14)
    results: dict[str, BookingResult] = {}

    print("Maya and Omar both book R7 for 12-14 Nov at the same moment...")
    maya_request = threading.Thread(target=lambda: results.update(Maya=service.reserve(MAYA, R7, stay)))
    omar_request = threading.Thread(target=lambda: results.update(Omar=service.reserve(OMAR, R7, stay)))
    maya_request.start()
    time.sleep(0.1)  # Omar clicks a moment after Maya
    omar_request.start()
    maya_request.join()
    omar_request.join()

    print(f"Maya: {results['Maya']}")
    print(f"Omar: {results['Omar']}")
    confirmed = store.count_confirmed(R7, stay)
    print(f"Confirmed reservations for R7 on 12-14 Nov: {confirmed}")
    print("Double booking! Both requests checked before either one saved."
          if confirmed > 1 else "Only one guest has R7.")


def run_api() -> None:
    # The wiring for the web app: PostgreSQL and Redis from docker-compose.yml
    # (HOTEL_DB_PORT and HOTEL_REDIS_PORT only if 5432 or 6379 is taken).
    engine = create_engine(f"postgresql+psycopg://hotel:hotel@localhost:{os.getenv('HOTEL_DB_PORT', '5432')}/hotel")
    rooms = PostgresRoomCatalog(engine).all()
    email = EmailNotificationSender()
    stats = Stats()

    @contextmanager
    def unit_of_work():
        # One request: a fresh store over its own session, counted for GET /stats; save what changed at the end.
        with Session(engine) as session:
            store = PostgresReservationStore(session, rooms)
            yield BookingService(rooms, CountingReservationStore(store, stats), email)
            store.save_changes()

    uvicorn.run(create_app(rooms, unit_of_work, stats), host="localhost", port=5080)


if __name__ == "__main__":
    if "--race" in sys.argv:
        run_race()
    elif "--demo" in sys.argv:
        run_demo()
    else:
        run_api()
EOF_V

wait_services() {
  for i in $(seq 1 90); do
    if docker compose exec -T db psql -U hotel -d hotel -tAc "SELECT count(*) FROM rooms" 2>/dev/null | grep -q '^2$' \
       && docker compose exec -T cache redis-cli ping 2>/dev/null | grep -q PONG; then return 0; fi
    sleep 1
  done
  echo "XATO: PostgreSQL yoki Redis ishga tushmadi"; exit 1
}
reset_all() { stop_app; docker compose down -v >/dev/null 2>&1; docker compose up -d >/dev/null 2>&1; wait_services; }
start_app() {
  $PY main.py > /tmp/p08_app.log 2>&1 &
  APP_PID=$!
  for i in $(seq 1 40); do
    if curl -s -o /dev/null http://localhost:5080/stats; then return 0; fi
    sleep 1
  done
  echo "XATO: ilova ishga tushmadi:"; cat /tmp/p08_app.log; exit 1
}

cat > /tmp/p08_requests.py << 'EOF_PY'
import json, sys, urllib.request, urllib.error
BASE = "http://localhost:5080"
SEARCH = "/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
def call(method, path, data_file=None):
    data = open(data_file, "rb").read().strip() if data_file else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    if data: req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req) as r: return r.status, r.read().decode()
    except urllib.error.HTTPError as e: return e.code, e.read().decode()
tag = sys.argv[1]
out = [call("GET", SEARCH), call("POST", "/reservations", "Docs/requests/maya-r7.json"), call("GET", SEARCH),
       call("POST", "/reservations", "Docs/requests/omar-r7.json")]
for status, body in out: print(status, body)
json.dump(out, open(f"/tmp/p08_{tag}.json", "w"))
EOF_PY

echo "== Servislar (PostgreSQL + Redis) bo'sh holatdan ishga tushadi"
reset_all
docker compose exec -T cache redis-cli ping

echo "== 1. Keshsiz o'lchov (1-qadam kodi)"
cp /tmp/p08v/api1.py hotel_booking/api.py; cp /tmp/p08v/main1.py main.py
start_app
$PY tools/measure.py | tee /tmp/p08_nocache.txt
stop_app

echo "== 4. Kesh bilan o'lchov (FLUSHALL, keyin 1000 ta qidiruv)"
restore_final
docker compose exec -T cache redis-cli FLUSHALL
start_app
$PY tools/measure.py | tee /tmp/p08_cache.txt
stop_app

echo "== 5. Eskirgan natija (invalidatsiyasiz kod, 3-qadam holati)"
cp /tmp/p08v/api3.py hotel_booking/api.py
reset_all
start_app
$PY /tmp/p08_requests.py stale
stop_app
restore_final

echo "== 6. Invalidatsiya bilan: o'sha to'rtta so'rov"
reset_all
start_app
$PY /tmp/p08_requests.py fixed
stop_app

echo "== 6. Ataylab buzamiz: POST dagi invalidate qatorini olib tashlab testni ishga tushiramiz (qizil bo'lishi kerak)"
$PY - << 'EOF_PY'
p = "hotel_booking/api.py"
t = open(p, encoding="utf-8").read()
t = t.replace('        if result.outcome == "Accepted":\n            cache.invalidate()  # after the unit of work: the booking is saved in PostgreSQL\n', "")
open(p, "w", encoding="utf-8").write(t)
EOF_PY
set +e
$PY -m unittest 2>&1 | tail -6
MUTANT=$?
set -e
restore_final
echo "== Qaytardik: testlar yana yashil bo'lishi kerak"
$PY -m unittest 2>&1 | tail -3
$PY -m unittest >/dev/null 2>&1 || { echo "XATO: testlar yashil emas"; exit 1; }

echo "== 7. Issiq kalit: Yangi yil (31-dekabr - 2-yanvar)"
reset_all
start_app
$PY tools/measure.py 2026-12-31 2027-01-02 | tee /tmp/p08_hot.txt
docker compose exec -T cache redis-cli KEYS "availability:*" | tr -d '\r' | sort | tee /tmp/p08_keys1.txt
sed 's/2026-11-12/2026-12-31/; s/2026-11-14/2027-01-02/' Docs/requests/maya-r7.json > /tmp/p08_ny.json
curl -s -o /dev/null -w "Yangi yil broni: %{http_code}\n" -X POST -H "Content-Type: application/json" --data "@/tmp/p08_ny.json" http://localhost:5080/reservations
curl -s -o /dev/null "http://localhost:5080/rooms/availability?checkIn=2026-12-31&checkOut=2027-01-02"
docker compose exec -T cache redis-cli KEYS "availability:*" | tr -d '\r' | sort | tee /tmp/p08_keys2.txt
stop_app

echo "== Docs/cache-experiment.md va design-notes.md yoziladi"
$PY - << 'EOF_PY'
import json, re
def measure(path):
    t = open(path, encoding="utf-8").read()
    avg = float(re.search(r"Average: ([0-9.]+) ms", t).group(1)); p95 = float(re.search(r"p95: ([0-9.]+) ms", t).group(1))
    d = json.loads(re.search(r"difference: (\{.*\})", t).group(1))
    return avg, p95, d
a0, p0, d0 = measure("/tmp/p08_nocache.txt")
a1, p1, d1 = measure("/tmp/p08_cache.txt")
ah, ph, dh = measure("/tmp/p08_hot.txt")
stale = json.load(open("/tmp/p08_stale.json")); fixed = json.load(open("/tmp/p08_fixed.json"))
BOTH = '"rooms":[{"number":"R7","type":"Standard"},{"number":"R8","type":"Deluxe"}]'
ONLY8 = '"rooms":[{"number":"R8","type":"Deluxe"}]'
checks = {
  "keshsiz: 2000 ta so'rov": d0["databaseQueries"] == 2000 and d0["cacheHits"] == 0,
  "kesh bilan: 2 ta so'rov, 999 topilish": d1["databaseQueries"] == 2 and d1["cacheHits"] == 999 and d1["cacheMisses"] == 1,
  "eskirgan natija: 3-javobda R7 hamon bo'sh, 4-javob 409": BOTH in stale[2][1] and stale[3][0] == 409,
  "invalidatsiyadan keyin: 3-javob faqat R8, 4-javob 409": ONLY8 in fixed[2][1] and fixed[3][0] == 409,
  "issiq kalit: 999 topilish": dh["cacheHits"] == 999,
}
bad = [k for k, v in checks.items() if not v]
for k, v in checks.items(): print(("✓" if v else "XATO"), k)
keys1 = open("/tmp/p08_keys1.txt").read().split(); keys2 = open("/tmp/p08_keys2.txt").read().split()
s1 = "ha" if p0 <= 1000 else "yo'q"; s2 = "ha" if p1 <= 1000 else "yo'q"
doc = f"""# Cache experiment: the free-room search

PostgreSQL is the source of truth. Redis keeps copies of search answers for 30 seconds.

## Measurements

12–14-noyabr uchun 1000 ta qidiruv, ketma-ket, o'lchov vositasi bilan.
Vaqtlar bitta noutbukdan olingan; sizniki boshqacha bo'ladi.

| Run | Searches | Database queries | Cache hits | Average | p95 |
|---|---|---|---|---|---|
| No cache | 1,000 | {d0['databaseQueries']:,} | {d0['cacheHits']} | {a0:.1f} ms | {p0:.1f} ms |
| Cache-aside, TTL 30 s | 1,000 | {d1['databaseQueries']} | {d1['cacheHits']} | {a1:.1f} ms | {p1:.1f} ms |

S1 p95 ≤ 1 soniya talab qiladi: keshsiz ishga tushirish ({p0:.1f} ms) uchun {s1}, kesh bilan ({p1:.1f} ms) uchun {s2}. Bu yerda ikkita xona va bitta foydalanuvchi bor.
Kesh {d0['databaseQueries']:,} ta ma'lumotlar bazasi so'rovidan {d0['databaseQueries'] - d1['databaseQueries']:,} tasini olib tashladi. 40 xonada u 40 000 dan 39 960 tasini olib tashlardi.

## Stale result (Step 5, before invalidation)

1. Bo'sh kesh. 12–14-noyabrni qidirish: R7 va R8 (topilmadi: javob 30 soniyaga saqlandi).
2. Maya R7 ni 12–14-noyabrga bron qiladi: {stale[1][0]} R101.
3. 30 soniya ichida yana qidirish: R7 va R8. ESKIRGAN: R7 band.
4. Omar R7 ni 13–15-noyabrga so'raydi: {stale[3][0]} Unavailable. Bron qilish keshni emas, PostgreSQL ni o'qiydi, shuning uchun bron qoidasi saqlanadi.

## After invalidation (Step 6)

Muvaffaqiyatli POST va DELETE availability:version ni oshiradi. O'sha to'rtta so'rov:

1. Bo'sh kesh. Qidirish: R7 va R8.
2. Maya R7 ni bron qiladi: {fixed[1][0]} R101 (versiya oshdi).
3. Yana qidirish: faqat R8 (yangi kalit keshda topilmadi, PostgreSQL dan so'radi).
4. Omar R7 ni 13–15-noyabrga so'raydi: {fixed[3][0]} Unavailable.

## Hot key and the next bottleneck (Step 7)

- Yangi yil: hamma 31-dekabr – 2-yanvarni qidiradi, shuning uchun deyarli har bir qidiruvga bitta kalit javob beradi (o'lchov: {dh['cacheHits']} ta topilish, {dh['databaseQueries']} ta ma'lumotlar bazasi so'rovi, o'rtacha {ah:.1f} ms, p95 {ph:.1f} ms).
- Qidiruvdan keyingi kalitlar: {", ".join(keys1)}.
- Bitta bron versiyani oshirgandan va yana qidirgandan keyin: {", ".join(keys2)}. Eski kalit 30 soniya tugaganda o'zi yo'qoladi.
- Har bir bron versiyani oshiradi, shuning uchun band chegirmada har bir bron o'sha nusxani tashlab yuboradi va keyingi qidiruv PostgreSQL dan so'raydi.
- Qidiruvlar endi PostgreSQL ga emas, Redis ga yuk bo'ladi. PostgreSQL ga POST /reservations qoladi: har bir bronga 3 ta savol, ular aniq bo'lishi kerak. Keyingi tor joy shu: P09.
"""
open("Docs/cache-experiment.md", "w", encoding="utf-8").write(doc)
after = f"""
## After

- Tests: 17 ta tekshiruv yashil (14 ta test va 3 ta arxitektura kontrakti).
- Measurements: keshsiz 1000 ta qidiruv {d0['databaseQueries']:,} ta so'rov ({a0:.1f} ms o'rtacha, p95 {p0:.1f} ms), kesh bilan {d1['databaseQueries']} ta so'rov ({a1:.1f} ms o'rtacha, p95 {p1:.1f} ms).
- Stale result: invalidatsiyadan oldin Maya bronidan keyin qidiruv R7 ni hamon bo'sh ko'rsatdi, Omar esa 409 oldi; invalidatsiyadan keyin uchinchi javob faqat R8.
"""
open("Docs/design-notes.md", "a", encoding="utf-8").write(after)
import sys
if bad: print("DIQQAT: kutilganidek bo'lmagan tekshiruvlar:", bad); sys.exit(1)
EOF_PY
echo "TAYYOR: Docs/cache-experiment.md yozildi, design-notes.md ga After qo'shildi. Servislar ishlab turibdi (to'xtatish: docker compose down, -v siz)."
