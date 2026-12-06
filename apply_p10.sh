#!/bin/bash
# P10: kod o'zgarishlari (1, 2, 4, 6-qadamlar). Hotel_booking papkasiga qo'ying:  bash apply_p10.sh
set -e
cd "$(dirname "$0")"
if [ ! -f tools/race_http.py ] || [ ! -f main.py ] || [ ! -d Docs ] || [ ! -d .venv ] || [ ! -f hotel_booking/reservations/booking.py ]; then echo "XATO: skriptni P09 loyihasi papkasiga qo'ying (tools/race_http.py va .venv yonida)."; exit 1; fi
echo "== Fayllar yoziladi"
mkdir -p 'hotel_booking/notifications'
cat > 'hotel_booking/notifications/__init__.py' << 'EOF_FILE'
# hotel_booking/notifications/__init__.py
"""Notifications: telling guests what happened. Public contract: Confirmation, NotificationSender
and the four counters a queued sender publishes."""
from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from typing import Protocol


@dataclass(frozen=True)
class Confirmation:
    """Notifications' own message: it no longer needs the Reservation class."""
    reservation_id: str
    guest_email: str
    room_number: str
    check_in: date
    check_out: date


class NotificationSender(Protocol):
    def send_confirmation(self, confirmation: Confirmation) -> None: ...


@dataclass(frozen=True)
class NotificationCounts:
    """What a queued sender has promised, refused, finished and still owes.

    Once nothing is in flight, accepted == completed + queued. If that ever fails to hold, work
    has been lost somewhere, and these counters are the only place it would show.
    """
    accepted: int
    rejected: int
    completed: int
    queued: int
EOF_FILE
mkdir -p 'hotel_booking/notifications'
cat > 'hotel_booking/notifications/internal.py' << 'EOF_FILE'
# hotel_booking/notifications/internal.py
from __future__ import annotations

import queue
import threading

from hotel_booking.notifications import Confirmation, NotificationCounts, NotificationSender


class EmailNotificationSender:
    """Simulated: counts the emails it would send and needs no network.

    send_seconds makes it as slow as a real mail server. P10 Step 1 turns it up to one second,
    which is how a 4 ms booking becomes a one-second request.
    """

    def __init__(self, send_seconds: float = 0) -> None:
        self.sent = 0
        self._send_seconds = send_seconds
        self._lock = threading.Lock()

    def send_confirmation(self, confirmation: Confirmation) -> None:
        if self._send_seconds:
            threading.Event().wait(self._send_seconds)
        with self._lock:
            self.sent += 1


class SmsNotificationSender:
    """Simulated, like the email sender."""

    def __init__(self) -> None:
        self.sent = 0

    def send_confirmation(self, confirmation: Confirmation) -> None:
        self.sent += 1


class QueuedNotificationSender:
    """Takes confirmations off the request and gives them to a background worker.

    It keeps the NotificationSender promise, so BookingService cannot tell the difference: the
    booking hands over a Confirmation and carries on. What changes is when the email is sent, and
    what happens when there are more of them than the worker can keep up with.

    The queue is bounded. When it is full a confirmation is refused and counted rather than waited
    for, because making the booking wait is the thing this class exists to stop. A refused
    confirmation is not a failed booking - the room is already the guest's - but it is not free
    either, and the rejected counter is what makes the cost visible instead of invisible.
    """

    def __init__(self, sender: NotificationSender, capacity: int = 10, workers: int = 1) -> None:
        self._sender = sender
        self._queue: queue.Queue[Confirmation] = queue.Queue(maxsize=capacity)
        self._lock = threading.Lock()
        self._accepted = 0
        self._rejected = 0
        self._completed = 0
        self._stopping = threading.Event()
        self._workers = [
            threading.Thread(target=self._drain, name=f"notifications-{number}", daemon=True)
            for number in range(workers)
        ]
        for worker in self._workers:
            worker.start()

    def send_confirmation(self, confirmation: Confirmation) -> None:
        """Put the confirmation on the queue, or count it as refused. Never waits, never raises."""
        try:
            self._queue.put_nowait(confirmation)
        except queue.Full:
            with self._lock:
                self._rejected += 1
            return
        with self._lock:
            self._accepted += 1

    def counts(self) -> NotificationCounts:
        with self._lock:
            return NotificationCounts(self._accepted, self._rejected, self._completed, self._queue.qsize())

    def close(self, drain: bool = True) -> None:
        """Stop the workers. With drain=True the queue is emptied first, so a clean shutdown owes
        nobody an email; without it, whatever is still queued dies with the process."""
        if drain:
            self._queue.join()
        self._stopping.set()
        for worker in self._workers:
            worker.join(timeout=5)

    def _drain(self) -> None:
        while not self._stopping.is_set():
            try:
                confirmation = self._queue.get(timeout=0.05)
            except queue.Empty:
                continue
            try:
                self._sender.send_confirmation(confirmation)
                with self._lock:
                    self._completed += 1
            except Exception:
                # A confirmation that could not be sent is lost, and saying so is the point:
                # it stays counted as accepted but never completed, so accepted != completed
                # + queued, which is exactly the signal that work went missing.
                pass
            finally:
                self._queue.task_done()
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
from hotel_booking.notifications import NotificationCounts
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

    def next_reservation_id(self) -> str:
        self._stats.add("databaseQueries")
        return self._store.next_reservation_id()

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


def create_app(rooms: list[Room], unit_of_work: UnitOfWork, stats: Stats, cache: AvailabilityCache,
               notification_counts: Callable[[], NotificationCounts] | None = None) -> FastAPI:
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
        body: dict[str, int] = stats.as_dict()
        if notification_counts is not None:
            # P10: the queue's four counters, read through the Notifications contract.
            counts = notification_counts()
            body |= {"notificationsAccepted": counts.accepted, "notificationsRejected": counts.rejected,
                     "notificationsCompleted": counts.completed, "notificationsQueued": counts.queued}
        return JSONResponse(body)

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
cat > 'main.py' << 'EOF_FILE'
# main.py
"""P09 - Hotel booking: the P08 app with the booking rule protected by PostgreSQL.

  python main.py             the HTTP API on http://localhost:5080 (HOTEL_PORT changes the port)
  python main.py --demo      the P06 demo, on a list in memory
  python main.py --race      the P06 race, on a list in memory

HOTEL_SLOW_STEP makes every booking wait that many seconds between checking and saving, which is
what makes the race in tools/race_http.py happen on every run instead of now and then.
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
from hotel_booking.notifications.internal import EmailNotificationSender, QueuedNotificationSender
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
    # P10: the mail server is slow, and the booking no longer waits for it. HOTEL_EMAIL_SECONDS
    # makes the sender as slow as a real one; the queue is what keeps that out of the request.
    email = EmailNotificationSender(send_seconds=float(os.getenv("HOTEL_EMAIL_SECONDS", "0")))
    notifications = QueuedNotificationSender(
        email,
        capacity=int(os.getenv("HOTEL_QUEUE_CAPACITY", "10")),
        workers=int(os.getenv("HOTEL_WORKERS", "1")),
    )
    stats = Stats()
    redis = Redis(host="localhost", port=int(os.getenv("HOTEL_REDIS_PORT", "6379")), decode_responses=True)
    redis.ping()  # stop here if Redis is not running
    cache = AvailabilityCache(RedisKeyValueStore(redis))
    # Step 1 widens the gap between the check and the save, so the race happens every run.
    slow_step = float(os.getenv("HOTEL_SLOW_STEP", "0"))

    @contextmanager
    def unit_of_work():
        # One request: a fresh store over its own session, counted for GET /stats; save what changed at the end.
        with Session(engine) as session:
            store = PostgresReservationStore(session, rooms)
            yield BookingService(rooms, CountingReservationStore(store, stats), notifications, slow_step_seconds=slow_step)
            store.save_changes()

    # Step 4 of P09 starts a second instance with HOTEL_PORT=5081, against the same database.
    try:
        uvicorn.run(create_app(rooms, unit_of_work, stats, cache, notifications.counts),
                    host="localhost", port=int(os.getenv("HOTEL_PORT", "5080")))
    finally:
        # P10 Step 6: drain the queue before the worker stops, so a polite shutdown owes nobody
        # an email. Nothing here helps with kill -9: see docs/queue-trace.md.
        print("Draining the notification queue...")
        notifications.close(drain=True)
        print(f"Notification worker stopped. {notifications.counts()}")

if __name__ == "__main__":
    if "--race" in sys.argv:
        run_race()
    elif "--demo" in sys.argv:
        run_demo()
    else:
        run_api()
EOF_FILE
mkdir -p 'tools'
cat > 'tools/burst.py' << 'EOF_FILE'
# tools/burst.py
"""Sends a burst of bookings as fast as it can, then reads GET /stats.

  python tools/burst.py

Every booking is for a different room and night - R7 and R8, one night each, 1 to 15 December -
so all 30 are legal under P09's exclusion constraint and nothing is refused by the booking rule.
Whatever is refused here was refused by the notification queue, which is the thing being measured.

Start the app with HOTEL_EMAIL_SECONDS=1 first, so the confirmation sender is as slow as a real
mail server.
"""
from __future__ import annotations

import json
import time
import urllib.error
import urllib.request

BASE = "http://localhost:5080"
BURST = 30


def book(night: int, room: str) -> tuple[int, float]:
    body = {
        "guestName": f"Guest{night}{room}", "guestEmail": f"guest{night}{room}@example.com",
        "room": room, "checkIn": f"2026-12-{night:02d}", "checkOut": f"2026-12-{night + 1:02d}",
    }
    request = urllib.request.Request(f"{BASE}/reservations", method="POST",
                                     data=json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"})
    started = time.monotonic()
    try:
        with urllib.request.urlopen(request) as response:
            response.read()
            return response.status, time.monotonic() - started
    except urllib.error.HTTPError as error:
        error.read()
        return error.code, time.monotonic() - started


def main() -> None:
    print(f"Sending {BURST} bookings, one after another...")
    print()
    accepted = rejected = 0
    slowest = 0.0
    started = time.monotonic()
    for index in range(BURST):
        night, room = 1 + index // 2, "R7" if index % 2 == 0 else "R8"
        status, seconds = book(night, room)
        slowest = max(slowest, seconds)
        if status == 201:
            accepted += 1
        else:
            rejected += 1
    total = time.monotonic() - started

    print(f"Accepted: {accepted}")
    print(f"Rejected: {rejected}")
    print(f"Slowest booking: {slowest * 1000:.0f} ms" if slowest < 1 else f"Slowest booking: {slowest:.2f} s")
    print(f"Total: {total:.1f} s")
    print()
    with urllib.request.urlopen(f"{BASE}/stats") as response:
        print("GET /stats")
        print(response.read().decode())


if __name__ == "__main__":
    main()
EOF_FILE
cat > 'test_api.py' << 'EOF_FILE'
# test_api.py
"""The eleven API tests: HTTP in, HTTP out, with the reservations in a list and the cache in a dictionary.

Run them with the other tests from the hotel-booking folder:  python -m unittest -v
"""
import threading
import time
import unittest
from contextlib import contextmanager
from datetime import date

from fastapi.testclient import TestClient

from hotel_booking.api import CountingReservationStore, Stats, create_app
from hotel_booking.api_cache import AvailabilityCache
from hotel_booking.notifications import Confirmation
from hotel_booking.notifications.internal import EmailNotificationSender, QueuedNotificationSender
from hotel_booking.reservations import BookingService, DateRange, Guest, OverlapRejected, Reservation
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


def new_app(slow_step_seconds: float = 0):
    """The same web app, but with a wider gap between the check and the save, and the store handed back."""
    stats = Stats()
    store = InMemoryReservationStore()
    service = BookingService([R7, R8], CountingReservationStore(store, stats), EmailNotificationSender(),
                             slow_step_seconds=slow_step_seconds)

    @contextmanager
    def unit_of_work():
        yield service

    return create_app([R7, R8], unit_of_work, stats, AvailabilityCache(InMemoryKeyValueStore())), store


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

    # ---------------------------------------------------------------- P09
    def test_two_bookings_at_the_same_moment_give_the_room_one_reservation(self) -> None:
        """Step 1's race, as a test. Both requests pass the pre-check; only one may be saved."""
        app, store = new_app(slow_step_seconds=0.3)  # wide enough that both pass the check first
        client = TestClient(app)
        answers: dict[str, int] = {}

        maya = threading.Thread(target=lambda: answers.update(maya=client.post("/reservations", json=MAYA).status_code))
        omar = threading.Thread(target=lambda: answers.update(omar=client.post("/reservations", json=OMAR).status_code))
        maya.start()
        omar.start()
        maya.join()
        omar.join()

        self.assertEqual([201, 409], sorted(answers.values()))
        stay = DateRange(date(2026, 11, 12), date(2026, 11, 14))
        self.assertEqual(1, store.count_confirmed(R7, stay))

    def test_the_store_refuses_an_overlapping_save_even_without_the_pre_check(self) -> None:
        """The promise the exclusion constraint keeps in PostgreSQL, kept by the list store too.
        Nothing calls has_overlap here: save itself must refuse."""
        store = InMemoryReservationStore()
        stay = DateRange(date(2026, 11, 12), date(2026, 11, 14))
        store.save(Reservation("R101", Guest("Maya", "maya@example.com"), R7, stay))

        overlapping = Reservation("R102", Guest("Omar", "omar@example.com"), R7,
                                  DateRange(date(2026, 11, 13), date(2026, 11, 15)))
        with self.assertRaises(OverlapRejected):
            store.save(overlapping)
        self.assertEqual(1, store.count_confirmed(R7, stay))

    # ---------------------------------------------------------------- P10
    @staticmethod
    def _confirmation(number: int) -> Confirmation:
        return Confirmation(f"R{100 + number}", "guest@example.com", "R7", date(2026, 12, 1), date(2026, 12, 2))

    def test_a_booking_does_not_wait_for_a_slow_confirmation(self) -> None:
        """The whole point of the queue: a one-second email must not cost the guest a second."""
        slow = EmailNotificationSender(send_seconds=1)
        notifications = QueuedNotificationSender(slow, capacity=10, workers=1)
        self.addCleanup(notifications.close, False)

        started = time.monotonic()
        notifications.send_confirmation(self._confirmation(1))
        handed_over = time.monotonic() - started

        self.assertLess(handed_over, 0.1, "handing the email to the queue must be immediate")
        self.assertEqual(0, slow.sent, "and the email has not been sent yet")
        self.assertEqual(1, notifications.counts().accepted)

    def test_a_burst_larger_than_the_bound_is_refused_and_counted(self) -> None:
        """Thirty confirmations into a queue of ten.

        The exact split depends on whether the worker got a turn during the burst, which differs
        between runtimes and between runs, so what is asserted here is what the bound actually
        promises rather than a number."""
        notifications = QueuedNotificationSender(EmailNotificationSender(send_seconds=1),
                                                 capacity=10, workers=1)
        self.addCleanup(notifications.close, False)

        for number in range(30):
            notifications.send_confirmation(self._confirmation(number))

        counts = notifications.counts()
        self.assertEqual(30, counts.accepted + counts.rejected, "every confirmation is accounted for")
        self.assertLessEqual(counts.queued, 10, "the queue never grows past its bound")
        self.assertGreater(counts.rejected, 0, "and the bound really did refuse some")
        # Not an equality: a worker may be part-way through sending one job, so it is neither
        # queued nor completed yet. At most one per worker can be in flight.
        in_flight = counts.accepted - counts.completed - counts.queued
        self.assertGreaterEqual(in_flight, 0)
        self.assertLessEqual(in_flight, 1, "at most one job per worker can be in flight")

    def test_a_drained_shutdown_finishes_everything_it_accepted(self) -> None:
        """accepted == completed and nothing left queued, which is what "owes nobody an email" means."""
        slow = EmailNotificationSender(send_seconds=0.02)
        notifications = QueuedNotificationSender(slow, capacity=10, workers=1)
        for number in range(10):
            notifications.send_confirmation(self._confirmation(number))

        notifications.close(drain=True)

        counts = notifications.counts()
        self.assertEqual(10, counts.accepted)
        self.assertEqual(10, counts.completed)
        self.assertEqual(0, counts.queued)
        self.assertEqual(10, slow.sent)


if __name__ == "__main__":
    unittest.main()
EOF_FILE
python3 - << 'EOF_PY'
p = 'Docs/openapi.yaml'
t = open(p, encoding='utf-8').read()
if 'notificationsAccepted' not in t:
    t = t.replace('version: 1.1.0', 'version: 1.2.0', 1)
    anchor = '        cacheMisses: { type: integer, minimum: 0, description: Searches that found no copy and asked PostgreSQL. }\n'
    assert anchor in t
    add = ('        notificationsAccepted: { type: integer, description: Confirmation emails the queue took. }\n'
           '        notificationsRejected: { type: integer, description: Confirmation emails refused because the queue was full. The booking still succeeded. }\n'
           '        notificationsCompleted: { type: integer, description: Confirmation emails the worker has finished sending. }\n'
           '        notificationsQueued: { type: integer, description: Confirmation emails waiting right now. }\n')
    t = t.replace(anchor, anchor + add, 1)
    open(p, 'w', encoding='utf-8').write(t)
EOF_PY
grep -q '^# P10 design notes' Docs/design-notes.md || printf '\n# P10 design notes\n' >> Docs/design-notes.md
find . -name __pycache__ -not -path "./.venv/*" -prune -exec rm -rf {} + 2>/dev/null || true
echo "== Testlar (kutilgan: Ran 19 tests, OK; bir necha soniya ketadi)"
.venv/bin/python -m unittest 2>&1 | tail -3
echo "== Arxitektura tekshiruvi (kutilgan: 3 kept, 0 broken)"
.venv/bin/lint-imports | tail -2
echo "== Namoyish (kutilgan: 9 qator)"
.venv/bin/python main.py --demo | wc -l
echo "== --race (kutilgan: Only one guest has R7.)"
.venv/bin/python main.py --race | tail -1
find . -name __pycache__ -not -path "./.venv/*" -prune -exec rm -rf {} + 2>/dev/null || true
echo "TAYYOR. Keyingi: Docker Desktop ni ishga tushiring, keyin  bash check_p10.sh"
