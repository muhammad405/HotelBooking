# hotel_booking/api.py
"""The HTTP API: three endpoints that turn HTTP requests into BookingService calls and back,
and GET /stats with what the searches cost.

It lives outside the four modules and uses only their public contracts. main.py decides
which store the endpoints use, through unit_of_work.
"""
from __future__ import annotations

import hashlib
import os
import re
import threading
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Callable

from fastapi import Body, FastAPI, Header, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, Response

from hotel_booking.api_cache import AvailabilityCache
from hotel_booking.api_saga import BookingSaga, Outcome, SagaAnswer
from hotel_booking.api_reads import ReadAnswer, ReadFrom, ReadYourWrites
from hotel_booking.notifications import NotificationCounts
from hotel_booking.reservations import (BookingService, DateRange, Guest, IdempotencyStore, Reservation,
                                        ReservationStore)
from hotel_booking.rooms import Room

# One request's work. The endpoint hands unit_of_work a function that does the work with a BookingService
# and the idempotency keys and returns the answer. The unit of work runs it in ONE transaction and commits
# only when the answer is a 2xx (P11): a refused booking leaves no key behind.
Work = Callable[[BookingService, IdempotencyStore], Response]
UnitOfWork = Callable[[Work], Response]
ReadUnitOfWork = Callable[[ReadFrom, Work], ReadAnswer]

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


def hash_request(*values: str) -> str:
    """A fingerprint of a booking request: md5 of the five fields joined with |, in that order."""
    return hashlib.md5("|".join(values).encode("utf-8")).hexdigest()


def to_http(answer: SagaAnswer) -> JSONResponse:
    """Turns the saga's answer into an HTTP status code and a JSON body (L04)."""
    if answer.outcome == Outcome.BOOKED:
        # The confirmation is a row in the same commit as the booking (the outbox): it cannot fail apart.
        return JSONResponse({"id": answer.reservation_id, "status": "Confirmed", "notificationFailed": False}, 201)
    if answer.outcome == Outcome.DEPOSIT_DECLINED:
        return problem(402, "DepositDeclined", "The card company declined the deposit for this stay. Nothing was taken.")
    if answer.outcome == Outcome.ROOM_WITHDRAWN:
        return problem(409, "RoomWithdrawn", "The room went out of service before the booking could be confirmed. "
                                             "Any deposit taken is being refunded.")
    if answer.outcome == Outcome.DEPOSIT_UNCONFIRMED:
        return problem(503, "DepositUnconfirmed", "The card company did not answer, so nothing was booked. "
                                                  "Any deposit it took will be refunded.")
    if answer.in_progress:
        response = problem(409, "BookingInProgress", "This booking is still being made. Send the same request "
                                                     "again in a moment.")
        response.headers["Retry-After"] = "1"
        return response
    if answer.key_reused:
        return problem(422, "IdempotencyKeyReused", "This key was used for a different request.")
    if answer.refused == "Unavailable":
        return problem(409, "Unavailable", "The room is booked, or out of service, for at least one night of this stay.")
    return problem(400, "InvalidDates", "checkOut must be after checkIn.")


def create_app(rooms: list[Room], unit_of_work: UnitOfWork, stats: Stats, cache: AvailabilityCache,
               saga: BookingSaga,
               notification_counts: Callable[[], NotificationCounts] | None = None,
               read_unit_of_work: ReadUnitOfWork | None = None,
               read_your_writes: ReadYourWrites | None = None) -> FastAPI:
    # Docs/openapi.yaml is the contract, so FastAPI must not publish one of its own.
    app = FastAPI(openapi_url=None, docs_url=None, redoc_url=None)

    own_writes = read_your_writes or ReadYourWrites(
        lambda: datetime.now(timezone.utc),
        timedelta(seconds=float(os.getenv("HOTEL_READ_YOUR_WRITES_SECONDS", "5"))),
    )

    def read(request: Request, work: Work) -> ReadAnswer:
        read_from = own_writes.choose(request)
        if read_unit_of_work is None:
            return ReadAnswer(unit_of_work(work), ReadFrom.PRIMARY)
        return read_unit_of_work(read_from, work)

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
    def find_free_rooms(request: Request, checkIn: str = "", checkOut: str = "", limit: str = "20", after: str = "") -> Response:
        check_in, check_out = parse_date(checkIn), parse_date(checkOut)
        if check_in is None or check_out is None:
            return problem(400, "InvalidDates", DATE_DETAIL)
        stay = DateRange(check_in, check_out)
        if not stay.is_valid():
            return problem(400, "InvalidDates", "checkOut must be after checkIn.")
        if not re.fullmatch(r"[0-9]{1,3}", limit) or not 1 <= int(limit) <= 100:
            return problem(400, "InvalidRequest", "limit must be a whole number from 1 to 100.")

        def page_of(free: list[Room]) -> JSONResponse:
            # Cursor pagination (L04): the rooms after the last one the client has seen, in text order.
            rest = sorted((room for room in free if room.number > after), key=lambda room: room.number)
            page = rest[:int(limit)]
            return JSONResponse({
                "checkIn": checkIn, "checkOut": checkOut,
                "rooms": [{"number": room.number, "type": room.type} for room in page],
                "next": page[-1].number if len(rest) > len(page) else None,
            })

        stats.add("searches")
        # Cache-aside (L04): Redis first; only on a miss ask PostgreSQL, then keep a copy.
        key = cache.key(checkIn, checkOut)
        cached = cache.get(key)
        if cached is not None:
            stats.add("cacheHits")
            numbers = cached.split(",")
            return page_of([room for room in rooms if room.number in numbers])

        stats.add("cacheMisses")

        def search(service: BookingService, keys: IdempotencyStore) -> Response:
            free = service.find_free_rooms(stay)
            cache.set(key, ",".join(sorted(room.number for room in free)))
            return page_of(free)

        answer = read(request, search)
        answer.result.headers["Hotel-Read-From"] = answer.read_from.value
        return answer.result

    @app.post("/reservations")
    def reserve(body: Any = Body(None),
                idempotency_key: str | None = Header(default=None, alias="Idempotency-Key")) -> Response:
        if not isinstance(body, dict) or not all(isinstance(body.get(field), str) and body[field] for field in FIELDS):
            return problem(400, "InvalidRequest", BODY_DETAIL)
        check_in, check_out = parse_date(body["checkIn"]), parse_date(body["checkOut"])
        if check_in is None or check_out is None:
            return problem(400, "InvalidDates", DATE_DETAIL)
        room = next((room for room in rooms if room.number == body["room"]), None)
        if room is None:
            return problem(400, "UnknownRoom", f"There is no room {body['room']}.")
        guest, stay = Guest(body["guestName"], body["guestEmail"]), DateRange(check_in, check_out)

        # P11: a request that carries an Idempotency-Key is made once, however often it is sent.
        # P12c: the booking is a saga - hold, charge, confirm - and the saga claims the key in its first step.
        key = idempotency_key or None
        request_hash = hash_request(*(body[field] for field in FIELDS))

        answer = to_http(saga.book(guest, room, stay, key, request_hash))
        if answer.status_code == 201:
            # The saga cleared the search cache after each step that held or let go of a room.
            own_writes.remember(answer)
        return answer

    @app.get("/reservations/{reservation_id}")
    def find_reservation(reservation_id: str, request: Request) -> Response:
        def lookup(service: BookingService, keys: IdempotencyStore) -> Response:
            reservation = service.find_reservation(reservation_id)
            if reservation is None:
                return problem(404, "NotFound",
                              f"There is no reservation {reservation_id}.")
            return JSONResponse({
                "id": reservation.id,
                "status": reservation.status.value,
                "guestName": reservation.guest.name,
                "guestEmail": reservation.guest.email,
                "room": reservation.room.number,
                "checkIn": reservation.stay.check_in.isoformat(),
                "checkOut": reservation.stay.check_out.isoformat(),
            })

        answer = read(request, lookup)
        answer.result.headers["Hotel-Read-From"] = answer.read_from.value
        return answer.result

    @app.delete("/reservations/{reservation_id}")
    def cancel(reservation_id: str, request: Request) -> Response:
        def work(service: BookingService, keys: IdempotencyStore) -> Response:
            if not service.cancel(reservation_id):
                return problem(404, "NotFound", f"There is no confirmed reservation {reservation_id}.")
            return Response(status_code=204)

        answer = unit_of_work(work)
        if answer.status_code == 204:
            cache.invalidate()  # after the unit of work: the cancel is saved in PostgreSQL
            own_writes.remember(answer)
        return answer

    return app
