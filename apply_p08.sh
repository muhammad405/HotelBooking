#!/bin/bash
# P08: 1-3, 6 va 8-qadamlarning kodi va hujjatlari. Hotel_booking papkasiga qo'ying:  bash apply_p08.sh
set -e
cd "$(dirname "$0")"
if [ ! -f hotel_booking/api.py ] || [ ! -f main.py ] || [ ! -d Docs ] || [ ! -f Docs/openapi.yaml ] || [ ! -d .venv ]; then echo "XATO: skriptni P07 loyihasi papkasiga qo'ying (hotel_booking/api.py, Docs/openapi.yaml va .venv yonida)."; exit 1; fi
echo "== Fayllar yoziladi"
cat > 'docker-compose.yml' << 'EOF_FILE'
# The hotel booking app's database and cache. Start: docker compose up -d   Stop: docker compose down
services:
  db:
    image: postgres:18
    environment:
      POSTGRES_DB: hotel
      POSTGRES_USER: hotel
      POSTGRES_PASSWORD: hotel       # for your laptop only
    ports:
      - "5432:5432"
    volumes:
      - ./db/init.sql:/docker-entrypoint-initdb.d/init.sql:ro   # runs once, on the first start
      - hotel-data:/var/lib/postgresql                          # the data survives a restart

  cache:
    image: redis:8
    ports:
      - "6379:6379"                  # P08: copies of search answers, nothing that must survive

volumes:
  hotel-data:
EOF_FILE
cat > 'requirements.txt' << 'EOF_FILE'
# Everything the Python project needs: import-linter from P06, the five packages P07 adds and redis from P08.
# Install them all at once:  python -m pip install -r requirements.txt
fastapi==0.162.0
uvicorn==0.54.0
sqlalchemy==2.1.6
psycopg[binary]==3.3.6
httpx==0.28.1
redis==8.1.0
import-linter
EOF_FILE
mkdir -p 'hotel_booking'
cat > 'hotel_booking/api_cache.py' << 'EOF_FILE'
# hotel_booking/api_cache.py
"""The cache for the free-room search (P08): cache-aside in Redis, with a TTL and a version.

PostgreSQL is the source of truth. Redis keeps copies of search answers for 30 seconds.
Booking and cancelling never read the cache.
"""
from __future__ import annotations

from typing import Protocol

from redis import Redis

TTL_SECONDS = 30
VERSION_KEY = "availability:version"


class KeyValueStore(Protocol):
    """The three Redis commands the cache uses: GET, SET with a time to live, and INCR."""

    def get(self, key: str) -> str | None: ...
    def set(self, key: str, value: str, ttl_seconds: int) -> None: ...
    def increment(self, key: str) -> None: ...


class RedisKeyValueStore:
    """The three commands, sent to Redis."""

    def __init__(self, redis: Redis) -> None:
        self._redis = redis

    def get(self, key: str) -> str | None:
        return self._redis.get(key)

    def set(self, key: str, value: str, ttl_seconds: int) -> None:
        self._redis.set(key, value, ex=ttl_seconds)

    def increment(self, key: str) -> None:
        self._redis.incr(key)


class AvailabilityCache:
    """Copies of search answers: the free room numbers for one stay, such as "R7,R8"."""

    def __init__(self, store: KeyValueStore) -> None:
        self._store = store

    def key(self, check_in: str, check_out: str) -> str:
        # The version is part of the key, so raising it makes every older copy unreachable.
        version = self._store.get(VERSION_KEY) or "0"
        return f"availability:v{version}:{check_in}:{check_out}"

    def get(self, key: str) -> str | None:
        return self._store.get(key)

    def set(self, key: str, room_numbers: str) -> None:
        self._store.set(key, room_numbers, TTL_SECONDS)

    def invalidate(self) -> None:
        """A booking or a cancellation changed what is free: every cached search is now out of date."""
        self._store.increment(VERSION_KEY)
EOF_FILE
mkdir -p 'hotel_booking'
cat > 'hotel_booking/api.py' << 'EOF_FILE'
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
        if result.outcome == "Accepted":
            cache.invalidate()  # after the unit of work: the booking is saved in PostgreSQL
        return to_http(result)

    @app.delete("/reservations/{reservation_id}")
    def cancel(reservation_id: str) -> Response:
        with unit_of_work() as service:
            cancelled = service.cancel(reservation_id)
        if not cancelled:
            return problem(404, "NotFound", f"There is no confirmed reservation {reservation_id}.")
        cache.invalidate()  # after the unit of work: the cancel is saved in PostgreSQL
        return Response(status_code=204)

    return app
EOF_FILE
mkdir -p 'tools'
cat > 'tools/measure.py' << 'EOF_FILE'
# tools/measure.py
"""Sends 1,000 searches to the running app, one after another, and prints how long they took
and what they cost: the difference of GET /stats before and after.

python tools/measure.py                         -> 12-14 Nov
python tools/measure.py 2026-12-31 2027-01-02   -> other dates
"""
import http.client
import json
import math
import sys
import time

SEARCHES = 1000
NAMES = ("searches", "databaseQueries", "cacheHits", "cacheMisses")

check_in, check_out = sys.argv[1:3] if len(sys.argv) >= 3 else ("2026-11-12", "2026-11-14")
connection = http.client.HTTPConnection("localhost", 5080)  # one connection for every request


def get(path: str) -> str:
    connection.request("GET", path)
    response = connection.getresponse()
    body = response.read().decode("utf-8")
    if response.status != 200:
        sys.exit(f"GET {path} answered {response.status}: {body}")
    return body


before = json.loads(get("/stats"))
times = []
started = time.perf_counter()
for _ in range(SEARCHES):
    start = time.perf_counter()
    get(f"/rooms/availability?checkIn={check_in}&checkOut={check_out}")
    times.append((time.perf_counter() - start) * 1000)
total = time.perf_counter() - started
after = json.loads(get("/stats"))

times.sort()
p95 = times[math.ceil(0.95 * SEARCHES) - 1]  # 950 of the 1,000 searches were this fast or faster
difference = ",".join(f'"{name}":{after[name] - before[name]}' for name in NAMES)
print(f"{SEARCHES} searches for {check_in} to {check_out}")
print(f"Average: {sum(times) / SEARCHES:.1f} ms")
print(f"p95: {p95:.1f} ms")
print(f"Total: {total:.1f} s")
print(f"GET /stats difference: {{{difference}}}")
EOF_FILE
cat > 'main.py' << 'EOF_FILE'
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
from redis import Redis
from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from hotel_booking.api import CountingReservationStore, Stats, create_app
from hotel_booking.api_cache import AvailabilityCache, RedisKeyValueStore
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
    redis = Redis(host="localhost", port=int(os.getenv("HOTEL_REDIS_PORT", "6379")), decode_responses=True)
    redis.ping()  # stop here if Redis is not running
    cache = AvailabilityCache(RedisKeyValueStore(redis))

    @contextmanager
    def unit_of_work():
        # One request: a fresh store over its own session, counted for GET /stats; save what changed at the end.
        with Session(engine) as session:
            store = PostgresReservationStore(session, rooms)
            yield BookingService(rooms, CountingReservationStore(store, stats), email)
            store.save_changes()

    uvicorn.run(create_app(rooms, unit_of_work, stats, cache), host="localhost", port=5080)


if __name__ == "__main__":
    if "--race" in sys.argv:
        run_race()
    elif "--demo" in sys.argv:
        run_demo()
    else:
        run_api()
EOF_FILE
cat > 'test_api.py' << 'EOF_FILE'
# test_api.py
"""The six API tests: HTTP in, HTTP out, with the reservations in a list and the cache in a dictionary.

Run them with the other tests from the hotel-booking folder:  python -m unittest -v
"""
import unittest
from contextlib import contextmanager

from fastapi.testclient import TestClient

from hotel_booking.api import CountingReservationStore, Stats, create_app
from hotel_booking.api_cache import AvailabilityCache
from hotel_booking.notifications.internal import EmailNotificationSender
from hotel_booking.reservations import BookingService
from hotel_booking.reservations.internal import InMemoryReservationStore
from hotel_booking.rooms import Room

R7 = Room("R7", "Standard")
R8 = Room("R8", "Deluxe")
SEARCH = "/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
MAYA = {"guestName": "Maya", "guestEmail": "maya@example.com", "room": "R7", "checkIn": "2026-11-12", "checkOut": "2026-11-14"}
OMAR = {"guestName": "Omar", "guestEmail": "omar@example.com", "room": "R7", "checkIn": "2026-11-13", "checkOut": "2026-11-15"}
BOTH_FREE = ('{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R7","type":"Standard"},'
             '{"number":"R8","type":"Deluxe"}],"next":null}')
ONLY_R8 = '{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R8","type":"Deluxe"}],"next":null}'


class InMemoryKeyValueStore:
    """Redis's three commands on a dictionary. The tests run in a second, so the 30 s TTL never ends."""

    def __init__(self) -> None:
        self._values: dict[str, str] = {}

    def get(self, key: str) -> str | None:
        return self._values.get(key)

    def set(self, key: str, value: str, ttl_seconds: int) -> None:
        self._values[key] = value

    def increment(self, key: str) -> None:
        self._values[key] = str(int(self._values.get(key, "0")) + 1)


def new_client() -> TestClient:
    """The web app with the in-memory store and cache; FastAPI's TestClient sends the requests without a network."""
    stats = Stats()
    service = BookingService([R7, R8], CountingReservationStore(InMemoryReservationStore(), stats), EmailNotificationSender())

    @contextmanager
    def unit_of_work():
        yield service  # a list in memory has nothing to save at the end of a request

    return TestClient(create_app([R7, R8], unit_of_work, stats, AvailabilityCache(InMemoryKeyValueStore())))


class ApiTests(unittest.TestCase):
    def test_search_answers_200_with_the_free_rooms(self):
        response = new_client().get(SEARCH)
        self.assertEqual(200, response.status_code)
        self.assertEqual(BOTH_FREE, response.text)

    def test_booking_answers_201_then_409_for_a_shared_night(self):
        client = new_client()
        first = client.post("/reservations", json=MAYA)
        self.assertEqual(201, first.status_code)
        self.assertEqual('{"id":"R101","status":"Confirmed","notificationFailed":false}', first.text)
        second = client.post("/reservations", json=OMAR)
        self.assertEqual(409, second.status_code)
        self.assertEqual("Unavailable", second.json()["title"])

    def test_wrong_dates_answer_400_with_problem_details(self):
        response = new_client().post("/reservations", json={**OMAR, "room": "R8", "checkIn": "2026-11-15", "checkOut": "2026-11-15"})
        self.assertEqual(400, response.status_code)
        self.assertEqual("application/problem+json", response.headers["content-type"])
        self.assertEqual('{"title":"InvalidDates","status":400,"detail":"checkOut must be after checkIn."}', response.text)

    def test_cancel_answers_204_then_404(self):
        client = new_client()
        client.post("/reservations", json=MAYA)
        self.assertEqual(204, client.delete("/reservations/R101").status_code)
        second = client.delete("/reservations/R101")
        self.assertEqual(404, second.status_code)
        self.assertEqual("NotFound", second.json()["title"])

    def test_the_second_search_is_answered_by_the_cache(self):
        client = new_client()
        first = client.get(SEARCH)
        second = client.get(SEARCH)
        self.assertEqual(first.text, second.text)
        self.assertEqual('{"searches":2,"databaseQueries":2,"cacheHits":1,"cacheMisses":1}', client.get("/stats").text)

    def test_a_booking_and_a_cancel_make_the_next_search_fresh(self):
        client = new_client()
        self.assertEqual(BOTH_FREE, client.get(SEARCH).text)
        self.assertEqual(201, client.post("/reservations", json=MAYA).status_code)
        self.assertEqual(ONLY_R8, client.get(SEARCH).text)
        self.assertEqual(204, client.delete("/reservations/R101").status_code)
        self.assertEqual(BOTH_FREE, client.get(SEARCH).text)


if __name__ == "__main__":
    unittest.main()
EOF_FILE
mkdir -p 'Docs'
cat > 'Docs/adr-002-cache-availability.md' << 'EOF_FILE'
# ADR-002: Bo'sh xonalar qidiruvini Redis da keshlash

Status: Accepted, 4 December 2026

## Context
Har bir qidiruv PostgreSQL dan har bir xona uchun bir martadan so'raydi: ikki xonada 1000 ta
qidiruvga 2000 ta so'rov, 40 xonada esa taxminiy cho'qqida soniyasiga 133 ta (Docs/capacity.md).
Qidiruv javobi faqat kimdir bron qilganda yoki bekor qilganda o'zgaradi. Bron qoidasi (S2)
hech qachon eski nusxaga bog'liq bo'lmasligi kerak.

## Decision
Faqat GET /rooms/availability uchun Redis da cache-aside. Kalit
availability:v{version}:{checkIn}:{checkOut}, qiymat bo'sh xona raqamlari, TTL 30 soniya.
Har bir muvaffaqiyatli bron yoki bekor qilish availability:version ni oshiradi.
POST va DELETE hech qachon keshni o'qimaydi: haqiqat manbai PostgreSQL.

## Alternatives considered
- Keshsiz: doim yangi va eng sodda, lekin har bir qidiruv har bir xona uchun bitta so'rovga tushadi.
- Faqat TTL: sodda, lekin qidiruv 30 soniyagacha band xonani ko'rsatishi mumkin.
- Faqat invalidatsiya: har bir o'zgarishdan keyin yangi, lekin bitta o'tkazib yuborilgan
  invalidatsiya noto'g'ri nusxani Redis qayta ishga tushguncha saqlab qoladi.

## Consequences
+ Bir xil yashash muddati uchun 1000 ta qidiruv 2000 ta o'rniga 2 ta ma'lumotlar bazasi
  so'roviga tushadi (Docs/cache-experiment.md).
+ Agar invalidatsiya bir marta o'tkazib yuborilsa, nusxa ko'pi bilan 30 soniya noto'g'ri bo'ladi.
- Har bir bron barcha keshlangan qidiruvlarni bo'shatadi: band chegirmalarda topilish ulushi tushadi.
- Redis yana bitta dastur. U ishlamay turganda qidiruvlar javob olmaydi, bron yoki bekor qilish esa
  saqlanadi, lekin xato bilan javob beradi, chunki versiyani oshirib bo'lmaydi.
  Hozircha PostgreSQL ga qaytish (fallback) yo'q.
- Bir paytdagi ikkita topilmaslik ikkalasi ham PostgreSQL dan so'raydi.

## Revisit when
Ilovani qidiruvlar emas, bronlar cheklay boshlasa (P09) yoki yuklama ostida o'lchangan topilish
ulushi (P23) Docs/cache-experiment.md dagidan ancha past bo'lsa.
EOF_FILE
python3 - << 'EOF_PY'
p = 'Docs/openapi.yaml'
t = open(p, encoding='utf-8').read()
if '/stats:' not in t:
    t = t.replace('version: 1.0.0', 'version: 1.1.0', 1)
    t = t.replace('\ncomponents:\n', '\n' + '  /stats:\n    get:\n      operationId: getStats\n      summary: What the searches cost since the app started\n      description: Four counters for measuring the search. They start at 0 when the app starts and count this running app only (each instance has its own). databaseQueries counts every question the reservation store sends to PostgreSQL.\n      responses:\n        "200":\n          description: The four counters.\n          content:\n            application/json:\n              schema: { $ref: "#/components/schemas/Stats" }\n              example: { searches: 1000, databaseQueries: 2000, cacheHits: 0, cacheMisses: 0 }\n' + 'components:\n', 1)
    t = t.replace('\n  responses:\n    Problem:', '\n' + '    Stats:\n      type: object\n      required: [searches, databaseQueries, cacheHits, cacheMisses]\n      properties:\n        searches: { type: integer, minimum: 0, description: Answers of GET /rooms/availability that reached the search. }\n        databaseQueries: { type: integer, minimum: 0, description: Questions the reservation store sent to PostgreSQL. }\n        cacheHits: { type: integer, minimum: 0, description: Searches answered from a copy in Redis. }\n        cacheMisses: { type: integer, minimum: 0, description: Searches that found no copy and asked PostgreSQL. }\n' + '  responses:\n    Problem:', 1)
    open(p, 'w', encoding='utf-8').write(t)
EOF_PY
cat >> Docs/design-notes.md << 'EOF_FILE'

# P08 design notes

## Cache rule

Bron qilish va bekor qilish hech qachon keshni o'qimaydi: ular doim PostgreSQL ni (haqiqat manbai) o'qiydi. Kesh faqat bo'sh xonalar qidiruvi uchun; muvaffaqiyatli bron yoki bekor qilish uni faqat eskirgan deb belgilaydi (availability:version ni oshiradi).
EOF_FILE
echo "== Paketlar (redis qo'shiladi, internet kerak)"
.venv/bin/python -m pip install -q -r requirements.txt
find . -name __pycache__ -not -path "./.venv/*" -prune -exec rm -rf {} + 2>/dev/null || true
echo "== Testlar (kutilgan: Ran 14 tests, OK)"
.venv/bin/python -m unittest 2>&1 | tail -3
echo "== Arxitektura tekshiruvi (kutilgan: 3 kept, 0 broken)"
.venv/bin/lint-imports | tail -2
echo "== Namoyish (kutilgan: 9 qator)"
.venv/bin/python main.py --demo | wc -l
echo "== Poyga (kutilgan: Double booking!)"
.venv/bin/python main.py --race | tail -1
find . -name __pycache__ -not -path "./.venv/*" -prune -exec rm -rf {} + 2>/dev/null || true
echo "TAYYOR. Keyingi: Docker Desktop ni ishga tushiring, keyin  bash check_p08.sh"
