#!/bin/bash
# P07: 1-7-qadamlar (fayllar, API, testlar, PostgreSQL omborlari). Hotel_booking papkasiga qo'ying:  bash apply_p07.sh
set -e
cd "$(dirname "$0")"
if [ ! -d hotel_booking/rooms ] || [ ! -f main.py ] || [ ! -d Docs ] || [ ! -f pyproject.toml ]; then echo "XATO: skriptni P06 loyihasi papkasiga (main.py, Docs, pyproject.toml yoniga) qo'ying."; exit 1; fi
echo "== Fayllar yoziladi"
mkdir -p 'db'
cat > 'db/init.sql' << 'EOF_FILE'
-- The hotel booking app's tables. PostgreSQL runs this file once, when the database is first created.
-- Rooms owns the rooms table and Reservations owns the reservations table, so there is no foreign key
-- between them: each module keeps its own data (L03).

CREATE TABLE rooms (
    number text PRIMARY KEY,
    type   text NOT NULL
);

CREATE TABLE reservations (
    id          text PRIMARY KEY,   -- R101, R102 ...: a second R101 is refused
    guest_name  text NOT NULL,
    guest_email text NOT NULL,
    room        text NOT NULL,
    check_in    date NOT NULL,
    check_out   date NOT NULL,
    status      text NOT NULL CHECK (status IN ('Confirmed', 'Cancelled')),
    CHECK (check_out > check_in)
);

INSERT INTO rooms (number, type) VALUES ('R7', 'Standard'), ('R8', 'Deluxe');
EOF_FILE
cat > 'docker-compose.yml' << 'EOF_FILE'
# The hotel booking app's database. Start: docker compose up -d   Stop: docker compose down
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

volumes:
  hotel-data:
EOF_FILE
mkdir -p 'Docs'
cat > 'Docs/capacity.md' << 'EOF_FILE'
# Capacity estimate: hotel booking app

These are estimates from assumptions, not measurements. P08 measures the real app.

## Assumptions
| Assumption | Value | Reason |
|---|---|---|
| Visitors per day | 1,440 | bugungi bron sahifasi: daqiqasiga taxminan bitta tashrif buyuruvchi |
| Searches per visitor | 20 | mehmonlar bir nechta sanani sinab ko'radi |
| Bookings per day | 20 | 40 ta xona, ko'p yashash muddatlari ikki tun |
| Peak factor | 10 | juma kechqurunlari va bayram chegirmalari |
| Queries per search | 40 | FindFreeRooms har bir xona uchun bir marta so'raydi |

## Results
| Number | Calculation | Result |
|---|---|---|
| Searches, average | 1,440 × 20 = 28,800 a day; 28,800 ÷ 86,400 s | 0.33 per second |
| Searches, peak | 0.33 × 10 | 3.33 per second = 200 a minute (S1) |
| Database queries, peak | 3.33 × 40 rooms | 133 per second |
| Storage | 20 × 365 × 600 bytes | 4.38 MB a year |
| Bandwidth, peak | 3.33 × 2 KB and 0.17 × 2 MB | search 6.67 KB/s, photos 333 KB/s |

## To measure later
- p95 of 1,000 searches for 12–14 Nov, target ≤ 1 s (S1): P08.
- Database queries per search (GET /stats): P08.
EOF_FILE
mkdir -p 'Docs'
cat > 'Docs/openapi.yaml' << 'EOF_FILE'
openapi: 3.1.0
info:
  title: Hotel booking API
  version: 1.0.0
  description: Search free rooms, book a room and cancel a reservation.
servers:
  - url: http://localhost:5080
paths:
  /rooms/availability:
    get:
      operationId: findFreeRooms
      summary: Free rooms for a stay
      parameters:
        - name: checkIn
          in: query
          required: true
          schema: { type: string, format: date }
          example: "2026-11-12"
        - name: checkOut
          in: query
          required: true
          description: The day the guest leaves. That night is not booked.
          schema: { type: string, format: date }
          example: "2026-11-14"
        - name: limit
          in: query
          schema: { type: integer, minimum: 1, maximum: 100, default: 20 }
        - name: after
          in: query
          description: The last room number of the previous page (the value of "next").
          schema: { type: string }
      responses:
        "200":
          description: The free rooms, in text order of the room number (R10 comes before R7).
          content:
            application/json:
              schema: { $ref: "#/components/schemas/Availability" }
              example:
                checkIn: "2026-11-12"
                checkOut: "2026-11-14"
                rooms:
                  - { number: R7, type: Standard }
                  - { number: R8, type: Deluxe }
                next: null
        "400":
          $ref: "#/components/responses/Problem"
          description: InvalidDates when a date is missing, is not a date such as 2026-11-12, or checkOut is not after checkIn; InvalidRequest when limit is not a whole number from 1 to 100.
  /reservations:
    post:
      operationId: reserve
      summary: Book a room for a stay
      requestBody:
        required: true
        content:
          application/json:
            schema: { $ref: "#/components/schemas/ReservationRequest" }
            example: { guestName: Maya, guestEmail: maya@example.com, room: R7, checkIn: "2026-11-12", checkOut: "2026-11-14" }
      responses:
        "201":
          description: Booked. The id names the new reservation.
          content:
            application/json:
              schema: { $ref: "#/components/schemas/Reservation" }
              example: { id: R101, status: Confirmed, notificationFailed: false }
        "400":
          $ref: "#/components/responses/Problem"
          description: InvalidRequest when the body is not JSON (or not sent as application/json) or a field is missing, empty or not text; InvalidDates when a date is not a date such as 2026-11-12 or checkOut is not after checkIn; UnknownRoom when the hotel has no such room.
        "409":
          $ref: "#/components/responses/Problem"
          description: Unavailable when the room is booked for at least one night of the stay.
  /reservations/{id}:
    delete:
      operationId: cancel
      summary: Cancel a confirmed reservation
      parameters:
        - name: id
          in: path
          required: true
          schema: { type: string }
          example: R101
      responses:
        "204":
          description: Cancelled. The nights are free again.
        "404":
          $ref: "#/components/responses/Problem"
          description: NotFound when there is no confirmed reservation with this id.
components:
  schemas:
    Room:
      type: object
      required: [number, type]
      properties:
        number: { type: string, example: R7 }
        type:
          type: string
          description: Catalog data from the rooms table, such as Standard or Deluxe. A new type needs no change to the API.
          example: Standard
    Availability:
      type: object
      required: [checkIn, checkOut, rooms, next]
      properties:
        checkIn: { type: string, format: date }
        checkOut: { type: string, format: date }
        rooms: { type: array, items: { $ref: "#/components/schemas/Room" } }
        next:
          type: [string, "null"]
          description: Pass it as "after" to get the next page; null on the last page.
    ReservationRequest:
      type: object
      required: [guestName, guestEmail, room, checkIn, checkOut]
      properties:
        guestName: { type: string, minLength: 1 }
        guestEmail: { type: string, minLength: 1 }
        room: { type: string, minLength: 1 }
        checkIn: { type: string, format: date, minLength: 1 }
        checkOut: { type: string, format: date, minLength: 1 }
    Reservation:
      type: object
      required: [id, status, notificationFailed]
      properties:
        id: { type: string, example: R101 }
        status: { type: string, enum: [Confirmed] }
        notificationFailed: { type: boolean }
    Problem:
      type: object
      required: [title, status, detail]
      properties:
        title:
          type: string
          enum: [Unavailable, InvalidDates, UnknownRoom, InvalidRequest, NotFound]
          description: The error's name. Clients compare this value; detail is for people.
        status: { type: integer }
        detail: { type: string }
  responses:
    Problem:
      description: What went wrong, as problem details (RFC 9457).
      content:
        application/problem+json:
          schema: { $ref: "#/components/schemas/Problem" }
EOF_FILE
mkdir -p 'Docs/requests'
cat > 'Docs/requests/maya-r7.json' << 'EOF_FILE'
{"guestName":"Maya","guestEmail":"maya@example.com","room":"R7","checkIn":"2026-11-12","checkOut":"2026-11-14"}
EOF_FILE
mkdir -p 'Docs/requests'
cat > 'Docs/requests/omar-r7.json' << 'EOF_FILE'
{"guestName":"Omar","guestEmail":"omar@example.com","room":"R7","checkIn":"2026-11-13","checkOut":"2026-11-15"}
EOF_FILE
mkdir -p 'Docs/requests'
cat > 'Docs/requests/omar-r8.json' << 'EOF_FILE'
{"guestName":"Omar","guestEmail":"omar@example.com","room":"R8","checkIn":"2026-11-15","checkOut":"2026-11-15"}
EOF_FILE
cat > 'requirements.txt' << 'EOF_FILE'
# Everything the Python project needs: import-linter from P06 and the five packages P07 adds.
# Install them all at once:  python -m pip install -r requirements.txt
fastapi==0.162.0
uvicorn==0.54.0
sqlalchemy==2.1.6
psycopg[binary]==3.3.6
httpx==0.28.1
import-linter
EOF_FILE
mkdir -p 'hotel_booking'
cat > 'hotel_booking/api.py' << 'EOF_FILE'
# hotel_booking/api.py
"""The HTTP API: three endpoints that turn HTTP requests into BookingService calls and back.

It lives outside the four modules and uses only their public contracts. main.py decides
which store the endpoints use, through unit_of_work.
"""
from __future__ import annotations

import re
from contextlib import AbstractContextManager
from datetime import date
from pathlib import Path
from typing import Any, Callable

from fastapi import Body, FastAPI
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, Response

from hotel_booking.reservations import BookingResult, BookingService, DateRange, Guest
from hotel_booking.rooms import Room

# One request's work: "with unit_of_work() as service:" gives the endpoint a BookingService,
# and whatever changed is saved when the with-block ends.
UnitOfWork = Callable[[], AbstractContextManager[BookingService]]

FIELDS = ("guestName", "guestEmail", "room", "checkIn", "checkOut")
BODY_DETAIL = "The body must be JSON with guestName, guestEmail, room, checkIn and checkOut."
DATE_DETAIL = "checkIn and checkOut must be dates such as 2026-11-12."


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


def create_app(rooms: list[Room], unit_of_work: UnitOfWork) -> FastAPI:
    # Docs/openapi.yaml is the contract, so FastAPI must not publish one of its own.
    app = FastAPI(openapi_url=None, docs_url=None, redoc_url=None)

    @app.exception_handler(RequestValidationError)
    def not_json(request, error) -> JSONResponse:
        return problem(400, "InvalidRequest", BODY_DETAIL)

    @app.get("/openapi.yaml")
    def contract() -> Response:
        return Response(Path("Docs/openapi.yaml").read_text(encoding="utf-8"), media_type="application/yaml")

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
EOF_FILE
mkdir -p 'hotel_booking/rooms'
cat > 'hotel_booking/rooms/internal.py' << 'EOF_FILE'
# hotel_booking/rooms/internal.py
from __future__ import annotations

from sqlalchemy import Engine, select
from sqlalchemy.orm import DeclarativeBase, Mapped, Session, mapped_column

from hotel_booking.rooms.catalog import Room


class InMemoryRoomCatalog:
    """Keeps the hotel's rooms in a list. Only main.py and the tests create it."""

    def __init__(self, rooms: list[Room]) -> None:
        self._rooms = list(rooms)

    def all(self) -> list[Room]:
        return list(self._rooms)


class RoomsTables(DeclarativeBase):
    """The tables the Rooms module owns."""


class RoomRow(RoomsTables):
    """One row of the rooms table in db/init.sql."""
    __tablename__ = "rooms"
    number: Mapped[str] = mapped_column(primary_key=True)
    type: Mapped[str]


class PostgresRoomCatalog:
    """Reads the hotel's rooms from PostgreSQL. Only main.py creates it."""

    def __init__(self, engine: Engine) -> None:
        self._engine = engine

    def all(self) -> list[Room]:
        with Session(self._engine) as session:
            return [Room(row.number, row.type) for row in session.scalars(select(RoomRow))]
EOF_FILE
mkdir -p 'hotel_booking/reservations'
cat > 'hotel_booking/reservations/internal.py' << 'EOF_FILE'
# hotel_booking/reservations/internal.py
from __future__ import annotations

from datetime import date

from sqlalchemy import exists, func, select
from sqlalchemy.orm import DeclarativeBase, Mapped, Session, mapped_column

from hotel_booking.reservations.domain import DateRange, Guest, Reservation
from hotel_booking.rooms import Room


class InMemoryReservationStore:
    """Keeps reservations in a list. PostgresReservationStore below has the same methods."""

    def __init__(self) -> None:
        self._rows: list[Reservation] = []

    def count(self) -> int:
        return len(self._rows)

    def has_overlap(self, room: Room, stay: DateRange) -> bool:
        return any(row.blocks(room, stay) for row in self._rows)

    def save(self, reservation: Reservation) -> None:
        self._rows.append(reservation)

    def find(self, reservation_id: str) -> Reservation | None:
        return next((row for row in self._rows if row.id == reservation_id), None)

    def count_confirmed(self, room: Room, stay: DateRange) -> int:
        return sum(1 for row in self._rows if row.blocks(room, stay))


class ReservationsTables(DeclarativeBase):
    """The tables the Reservations module owns."""


class ReservationRow(ReservationsTables):
    """One row of the reservations table in db/init.sql."""
    __tablename__ = "reservations"
    id: Mapped[str] = mapped_column(primary_key=True)
    guest_name: Mapped[str]
    guest_email: Mapped[str]
    room: Mapped[str]
    check_in: Mapped[date]
    check_out: Mapped[date]
    status: Mapped[str]


class PostgresReservationStore:
    """Keeps reservations in PostgreSQL. main.py creates one per request (a unit of work): it
    remembers the reservations it hands out, and save_changes writes their changes and commits."""

    def __init__(self, session: Session, rooms: list[Room]) -> None:
        self._session = session
        self._rooms = {room.number: room for room in rooms}
        self._loaded: list[tuple[ReservationRow, Reservation]] = []

    def count(self) -> int:
        return self._session.scalar(select(func.count()).select_from(ReservationRow))

    def has_overlap(self, room: Room, stay: DateRange) -> bool:
        return self._session.scalar(select(exists(self._confirmed(room, stay))))

    def save(self, reservation: Reservation) -> None:
        row = ReservationRow(id=reservation.id, guest_name=reservation.guest.name, guest_email=reservation.guest.email,
                             room=reservation.room.number, check_in=reservation.stay.check_in,
                             check_out=reservation.stay.check_out, status=reservation.status.value)
        self._session.add(row)
        self._session.flush()  # INSERT now: a second R101 is refused here

    def find(self, reservation_id: str) -> Reservation | None:
        row = self._session.get(ReservationRow, reservation_id)
        if row is None:
            return None
        reservation = Reservation(row.id, Guest(row.guest_name, row.guest_email), self._rooms[row.room],
                                  DateRange(row.check_in, row.check_out))
        if row.status == "Cancelled":
            reservation.cancel()
        self._loaded.append((row, reservation))
        return reservation

    def count_confirmed(self, room: Room, stay: DateRange) -> int:
        return self._session.scalar(select(func.count()).select_from(self._confirmed(room, stay).subquery()))

    def save_changes(self) -> None:
        """The end of the request: copy each loaded reservation's status to its row; SQLAlchemy writes what changed."""
        for row, reservation in self._loaded:
            row.status = reservation.status.value
        self._session.commit()

    @staticmethod
    def _confirmed(room: Room, stay: DateRange):
        # Confirmed reservations of this room that share at least one night with the stay.
        return select(ReservationRow.id).where(
            ReservationRow.room == room.number, ReservationRow.status == "Confirmed",
            ReservationRow.check_in < stay.check_out, stay.check_in < ReservationRow.check_out)
EOF_FILE
cat > 'main.py' << 'EOF_FILE'
# main.py
"""P07 - Hotel booking: the P06 app behind an HTTP API, with its reservations in PostgreSQL.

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

from hotel_booking.api import create_app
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
    # The wiring for the web app: PostgreSQL from docker-compose.yml (HOTEL_DB_PORT only if 5432 is taken).
    engine = create_engine(f"postgresql+psycopg://hotel:hotel@localhost:{os.getenv('HOTEL_DB_PORT', '5432')}/hotel")
    rooms = PostgresRoomCatalog(engine).all()
    email = EmailNotificationSender()

    @contextmanager
    def unit_of_work():
        # One request: a fresh store over its own session; save what changed at the end.
        with Session(engine) as session:
            store = PostgresReservationStore(session, rooms)
            yield BookingService(rooms, store, email)
            store.save_changes()

    uvicorn.run(create_app(rooms, unit_of_work), host="localhost", port=5080)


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
"""The four API tests: HTTP in, HTTP out, with the reservations in a list.

Run them with the other tests from the hotel-booking folder:  python -m unittest -v
"""
import unittest
from contextlib import contextmanager

from fastapi.testclient import TestClient

from hotel_booking.api import create_app
from hotel_booking.notifications.internal import EmailNotificationSender
from hotel_booking.reservations import BookingService
from hotel_booking.reservations.internal import InMemoryReservationStore
from hotel_booking.rooms import Room

R7 = Room("R7", "Standard")
R8 = Room("R8", "Deluxe")
SEARCH = "/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
MAYA = {"guestName": "Maya", "guestEmail": "maya@example.com", "room": "R7", "checkIn": "2026-11-12", "checkOut": "2026-11-14"}
OMAR = {"guestName": "Omar", "guestEmail": "omar@example.com", "room": "R7", "checkIn": "2026-11-13", "checkOut": "2026-11-15"}


def new_client() -> TestClient:
    """The web app with the in-memory store; FastAPI's TestClient sends the requests without a network."""
    service = BookingService([R7, R8], InMemoryReservationStore(), EmailNotificationSender())

    @contextmanager
    def unit_of_work():
        yield service  # a list in memory has nothing to save at the end of a request

    return TestClient(create_app([R7, R8], unit_of_work))


class ApiTests(unittest.TestCase):
    def test_search_answers_200_with_the_free_rooms(self):
        response = new_client().get(SEARCH)
        self.assertEqual(200, response.status_code)
        self.assertEqual('{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R7","type":"Standard"},'
                         '{"number":"R8","type":"Deluxe"}],"next":null}', response.text)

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


if __name__ == "__main__":
    unittest.main()
EOF_FILE
mkdir -p 'Docs'
cat > 'Docs/api-check.md' << 'EOF_FILE'
# API check: seven requests against PostgreSQL

Bo'sh ma'lumotlar bazasidan boshlang, keyin ilovani ikkinchi terminalda ishga tushiring:

```text
docker compose down -v
docker compose up -d
```

Har bir so'rovni hotel-booking papkasidan bajaring. curl avval javob tanasini, keyin holat kodini chiqaradi.
Javobingiz aynan kutilgandek bo'lsa, so'rov sarlavhasi oxiriga ✓ yozing.

## 1. Search 12–14 Nov: R7 va R8 bo'sh

```text
curl -s -w "\n%{http_code}\n" "http://localhost:5080/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
```

Expected:

```text
{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R7","type":"Standard"},{"number":"R8","type":"Deluxe"}],"next":null}
200
```

## 2. Maya books R7 for 12–14 Nov

```text
curl -s -w "\n%{http_code}\n" -X POST -H "Content-Type: application/json" --data "@Docs/requests/maya-r7.json" http://localhost:5080/reservations
```

Expected:

```text
{"id":"R101","status":"Confirmed","notificationFailed":false}
201
```

## 3. Omar asks for R7 for 13–15 Nov: 13-sana tuni Mayaniki

```text
curl -s -w "\n%{http_code}\n" -X POST -H "Content-Type: application/json" --data "@Docs/requests/omar-r7.json" http://localhost:5080/reservations
```

Expected:

```text
{"title":"Unavailable","status":409,"detail":"The room is booked for at least one night of this stay."}
409
```

## 4. Omar asks for R8 for 15–15 Nov: bitta ham tun yo'q

```text
curl -s -w "\n%{http_code}\n" -X POST -H "Content-Type: application/json" --data "@Docs/requests/omar-r8.json" http://localhost:5080/reservations
```

Expected:

```text
{"title":"InvalidDates","status":400,"detail":"checkOut must be after checkIn."}
400
```

## 5. Search 12–14 Nov again: faqat R8 bo'sh

```text
curl -s -w "\n%{http_code}\n" "http://localhost:5080/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
```

Expected:

```text
{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R8","type":"Deluxe"}],"next":null}
200
```

## 6. Cancel R101

```text
curl -s -w "\n%{http_code}\n" -X DELETE http://localhost:5080/reservations/R101
```

Expected:

```text
204
```

## 7. Cancel R101 a second time

```text
curl -s -w "\n%{http_code}\n" -X DELETE http://localhost:5080/reservations/R101
```

Expected:

```text
{"title":"NotFound","status":404,"detail":"There is no confirmed reservation R101."}
404
```

## Restart check: bron saqlanib qoladi

## 8. Maya books R7 for 12–14 Nov again

```text
curl -s -w "\n%{http_code}\n" -X POST -H "Content-Type: application/json" --data "@Docs/requests/maya-r7.json" http://localhost:5080/reservations
```

Expected:

```text
{"id":"R102","status":"Confirmed","notificationFailed":false}
201
```

## 9. Stop the app (Ctrl+C in its terminal) and start it again

## 10. After the restart, search 12–14 Nov: R7 hamon band

```text
curl -s -w "\n%{http_code}\n" "http://localhost:5080/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
```

Expected:

```text
{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R8","type":"Deluxe"}],"next":null}
200
```

Qayta ishga tushirgandan keyin ham R7 band: bron ilovaning xotirasida emas, PostgreSQL da saqlanadi.
EOF_FILE
cat >> Docs/design-notes.md << 'EOF_FILE'

# P07 design notes

## API decisions

- Bo'sh xonalar tartibi: xona raqamining matn tartibida keladi (R10 R7 dan oldin), "after" ham matnni solishtiradi.
- Mijoz qaysi kalitni solishtiradi: title ni. detail odamlar uchun gap va u o'zgarishi mumkin.
- Xona turi belgilangan ro'yxat emas: u rooms jadvalidagi katalog ma'lumoti (Standard, Deluxe), shuning uchun yangi tur API ni o'zgartirmaydi.

## API tests

- Search: GET /rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14 → 200 va R7 hamda R8 bilan aniq tana.
- Book: Maya uchun R7 ga 12–14-noyabrga POST → 201 R101; Omar uchun R7 ga 13–15-noyabrga POST → 409 Unavailable.
- Wrong dates: checkOut checkIn ga teng POST → 400 InvalidDates (application/problem+json).
- Cancel: Maya uchun POST, keyin ikki marta DELETE /reservations/R101 → 204, keyin 404 NotFound.
EOF_FILE
if [ ! -d .venv ]; then python3 -m venv .venv; fi
echo "== Paketlar o'rnatiladi (internet kerak)"
.venv/bin/python -m pip install -q -r requirements.txt
find . -name __pycache__ -not -path "./.venv/*" -prune -exec rm -rf {} + 2>/dev/null || true
echo "== Testlar (kutilgan: Ran 12 tests, OK)"
.venv/bin/python -m unittest 2>&1 | tail -3
echo "== Arxitektura tekshiruvi (kutilgan: 3 kept, 0 broken)"
.venv/bin/lint-imports | tail -2
echo "== Namoyish (kutilgan: 9 qator)"
.venv/bin/python main.py --demo | wc -l
echo "== Poyga (kutilgan: Double booking!)"
.venv/bin/python main.py --race | tail -1
find . -name __pycache__ -not -path "./.venv/*" -prune -exec rm -rf {} + 2>/dev/null || true
echo "TAYYOR. Keyingi: Docker Desktop ni ishga tushiring, keyin  bash check_api.sh"
