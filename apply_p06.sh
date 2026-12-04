#!/bin/bash
# P06: 3-8-qadamlarni bajaradi. Hotel_booking papkasiga qo'ying va shunday ishga tushiring:  bash apply_p06.sh
set -e
cd "$(dirname "$0")"
if [ ! -d hotel_booking ] || [ ! -f main.py ] || [ ! -d Docs ]; then echo "XATO: skriptni Hotel_booking papkasiga (main.py, Docs va hotel_booking yoniga) qo'ying."; exit 1; fi
echo "== 3-4-qadam: Rooms, Notifications, Reservations, Payments va 5-qadam: main.py, testlar"
mkdir -p "$(dirname 'hotel_booking/__init__.py')"
cat > 'hotel_booking/__init__.py' << 'EOF_FILE'
"""Hotel booking app after P06: one app with four modules (rooms, reservations, payments, notifications).

Each module's __init__.py is its public contract; internal.py holds the code only its own module
and main.py may import. pyproject.toml lists the borders that lint-imports checks.
"""
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/rooms/__init__.py')"
cat > 'hotel_booking/rooms/__init__.py' << 'EOF_FILE'
"""Rooms: which rooms the hotel sells. Public contract: Room and RoomCatalog."""
from hotel_booking.rooms.catalog import Room, RoomCatalog

__all__ = ["Room", "RoomCatalog"]
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/rooms/catalog.py')"
cat > 'hotel_booking/rooms/catalog.py' << 'EOF_FILE'
from __future__ import annotations

from dataclasses import dataclass
from typing import Protocol


@dataclass(frozen=True)
class Room:
    number: str
    type: str


class RoomCatalog(Protocol):
    """Rooms' public contract: which rooms the hotel sells. From P07 they come from a database."""

    def all(self) -> list[Room]: ...
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/rooms/internal.py')"
cat > 'hotel_booking/rooms/internal.py' << 'EOF_FILE'
from __future__ import annotations

from hotel_booking.rooms.catalog import Room


class InMemoryRoomCatalog:
    """Keeps the hotel's rooms in a list. Only main.py creates it."""

    def __init__(self, rooms: list[Room]) -> None:
        self._rooms = list(rooms)

    def all(self) -> list[Room]:
        return list(self._rooms)
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/notifications/__init__.py')"
cat > 'hotel_booking/notifications/__init__.py' << 'EOF_FILE'
"""Notifications: telling guests what happened. Public contract: Confirmation and NotificationSender."""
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
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/notifications/internal.py')"
cat > 'hotel_booking/notifications/internal.py' << 'EOF_FILE'
from __future__ import annotations

from hotel_booking.notifications import Confirmation


class EmailNotificationSender:
    """Simulated: counts the emails it would send and needs no network."""

    def __init__(self) -> None:
        self.sent = 0

    def send_confirmation(self, confirmation: Confirmation) -> None:
        self.sent += 1


class SmsNotificationSender:
    """Simulated, like the email sender."""

    def __init__(self) -> None:
        self.sent = 0

    def send_confirmation(self, confirmation: Confirmation) -> None:
        self.sent += 1
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/reservations/__init__.py')"
cat > 'hotel_booking/reservations/__init__.py' << 'EOF_FILE'
"""Reservations: who has which room for which nights. Owns the booking rule."""
from hotel_booking.reservations.booking import BookingResult, BookingService, ReservationStore
from hotel_booking.reservations.domain import DateRange, Guest, Reservation, ReservationStatus

__all__ = ["BookingResult", "BookingService", "DateRange", "Guest", "Reservation", "ReservationStatus", "ReservationStore"]
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/reservations/domain.py')"
cat > 'hotel_booking/reservations/domain.py' << 'EOF_FILE'
from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from enum import Enum

from hotel_booking.rooms import Room


# The stay: check-in day included, check-out day excluded (half-open).
@dataclass(frozen=True)
class DateRange:
    check_in: date
    check_out: date

    def is_valid(self) -> bool:
        return self.check_out > self.check_in

    # Two stays overlap when they share at least one night.
    def overlaps(self, other: DateRange) -> bool:
        return self.check_in < other.check_out and other.check_in < self.check_out


@dataclass(frozen=True)
class Guest:
    name: str
    email: str


class ReservationStatus(Enum):
    CONFIRMED = "Confirmed"
    CANCELLED = "Cancelled"


class Reservation:
    def __init__(self, reservation_id: str, guest: Guest, room: Room, stay: DateRange) -> None:
        self.id = reservation_id
        self.guest = guest
        self.room = room
        self.stay = stay
        self.status = ReservationStatus.CONFIRMED

    # A reservation blocks a request when it is still Confirmed for the same room and shares a night.
    def blocks(self, room: Room, stay: DateRange) -> bool:
        return self.status == ReservationStatus.CONFIRMED and self.room == room and self.stay.overlaps(stay)

    def cancel(self) -> bool:
        if self.status == ReservationStatus.CANCELLED:
            return False
        self.status = ReservationStatus.CANCELLED
        return True
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/reservations/booking.py')"
cat > 'hotel_booking/reservations/booking.py' << 'EOF_FILE'
from __future__ import annotations

import time
from dataclasses import dataclass
from typing import Protocol

from hotel_booking.notifications import Confirmation, NotificationSender
from hotel_booking.reservations.domain import DateRange, Guest, Reservation
from hotel_booking.rooms import Room


class ReservationStore(Protocol):
    """What BookingService needs from storage. Today a list in memory; from P07 a database."""

    def count(self) -> int: ...
    def has_overlap(self, room: Room, stay: DateRange) -> bool: ...
    def save(self, reservation: Reservation) -> None: ...
    def find(self, reservation_id: str) -> Reservation | None: ...
    def count_confirmed(self, room: Room, stay: DateRange) -> int: ...


@dataclass(frozen=True)
class BookingResult:
    outcome: str
    reservation_id: str | None = None
    notification_failed: bool = False

    def __str__(self) -> str:
        return self.outcome if self.reservation_id is None else f"{self.outcome} {self.reservation_id}"


class BookingService:
    """Owns the booking rule. Uses only the public contracts of Rooms and Notifications."""

    def __init__(self, rooms: list[Room], store: ReservationStore, notifications: NotificationSender,
                 slow_step_seconds: float = 0) -> None:
        self.rooms = rooms
        self.store = store
        self.notifications = notifications
        self.slow_step_seconds = slow_step_seconds

    def find_free_rooms(self, stay: DateRange) -> list[Room]:
        return [room for room in self.rooms if not self.store.has_overlap(room, stay)]

    def reserve(self, guest: Guest, room: Room, stay: DateRange) -> BookingResult:
        if not stay.is_valid():
            return BookingResult("InvalidDates")
        if self.store.has_overlap(room, stay):
            return BookingResult("Unavailable")

        time.sleep(self.slow_step_seconds)  # 0 normally; the race demo makes this step slow

        reservation = Reservation(f"R{101 + self.store.count()}", guest, room, stay)
        self.store.save(reservation)
        try:
            # Notifications gets its own message: the five fields it needs, not the Reservation.
            self.notifications.send_confirmation(
                Confirmation(reservation.id, guest.email, room.number, stay.check_in, stay.check_out))
        except Exception:
            # R6: the booking is already saved, so a failed message must not undo or hide it.
            return BookingResult("Accepted", reservation.id, notification_failed=True)
        return BookingResult("Accepted", reservation.id)

    def cancel(self, reservation_id: str) -> bool:
        reservation = self.store.find(reservation_id)
        return reservation is not None and reservation.cancel()
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/reservations/internal.py')"
cat > 'hotel_booking/reservations/internal.py' << 'EOF_FILE'
from __future__ import annotations

from hotel_booking.reservations.domain import DateRange, Reservation
from hotel_booking.rooms import Room


class InMemoryReservationStore:
    """Keeps reservations in a list. P07 adds a PostgreSQL store with the same methods."""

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
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/payments/__init__.py')"
cat > 'hotel_booking/payments/__init__.py' << 'EOF_FILE'
"""Payments: deposits and whether they were paid. Public contract: PaymentStatus and PaymentService."""
from __future__ import annotations

from decimal import Decimal
from enum import Enum
from typing import Protocol


class PaymentStatus(Enum):
    PAID = "Paid"
    DECLINED = "Declined"


class PaymentService(Protocol):
    """Booking does not call it yet: the booking saga uses it in P17."""

    def take_deposit(self, reservation_id: str, amount: Decimal) -> PaymentStatus: ...
EOF_FILE
mkdir -p "$(dirname 'hotel_booking/payments/internal.py')"
cat > 'hotel_booking/payments/internal.py' << 'EOF_FILE'
from __future__ import annotations

from decimal import Decimal

from hotel_booking.payments import PaymentStatus


class SimulatedPaymentService:
    """Simulated: no card and no network. A positive amount is Paid; anything else is Declined."""

    def take_deposit(self, reservation_id: str, amount: Decimal) -> PaymentStatus:
        return PaymentStatus.PAID if amount > 0 else PaymentStatus.DECLINED
EOF_FILE
mkdir -p "$(dirname 'main.py')"
cat > 'main.py' << 'EOF_FILE'
"""P06 - Hotel booking: the P04 app as a modular monolith with four modules.

python main.py          -> the normal demo
python main.py --race   -> two guests book the same room at the same moment
"""
from __future__ import annotations

import sys
import threading
import time
from datetime import date

from hotel_booking.notifications.internal import EmailNotificationSender
from hotel_booking.reservations import BookingResult, BookingService, DateRange, Guest
from hotel_booking.reservations.internal import InMemoryReservationStore
from hotel_booking.rooms import Room
from hotel_booking.rooms.internal import InMemoryRoomCatalog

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


if __name__ == "__main__":
    run_race() if "--race" in sys.argv else run_demo()
EOF_FILE
mkdir -p "$(dirname 'test_booking_service.py')"
cat > 'test_booking_service.py' << 'EOF_FILE'
"""Tests for the booking service after the P06 move into modules.

Run them from the hotel-booking folder:  python -m unittest -v
"""
import unittest
from datetime import date

from hotel_booking.notifications.internal import SmsNotificationSender
from hotel_booking.reservations import BookingService, DateRange, Guest
from hotel_booking.reservations.internal import InMemoryReservationStore
from hotel_booking.rooms import Room

R7 = Room("R7", "Standard")
R8 = Room("R8", "Deluxe")
MAYA = Guest("Maya", "maya@example.com")
OMAR = Guest("Omar", "omar@example.com")
NORA = Guest("Nora", "nora@example.com")


def nov(check_in: int, check_out: int) -> DateRange:
    return DateRange(date(2026, 11, check_in), date(2026, 11, check_out))


class FakeNotificationSender:
    """A stand-in sender for tests: remembers what it would send, or fails on purpose."""

    def __init__(self, fail: bool = False) -> None:
        self.fail = fail
        self.sent: list[str] = []

    def send_confirmation(self, confirmation) -> None:
        if self.fail:
            raise RuntimeError("The mail server is down.")
        self.sent.append(confirmation.reservation_id)


def new_service(failing_sender: bool = False):
    """The only place that builds the service: after the refactoring it takes any sender."""
    store = InMemoryReservationStore()
    sender = FakeNotificationSender(failing_sender)
    return BookingService([R7, R8], store, sender), store, sender


class BookingServiceTests(unittest.TestCase):
    def test_maya_gets_r7_when_it_is_free(self):
        service, _, _ = new_service()
        self.assertEqual("Accepted R101", str(service.reserve(MAYA, R7, nov(12, 14))))

    def test_omar_is_refused_when_a_night_is_shared(self):
        service, store, _ = new_service()
        service.reserve(MAYA, R7, nov(12, 14))
        self.assertEqual("Unavailable", str(service.reserve(OMAR, R7, nov(13, 15))))
        self.assertEqual(1, store.count())

    def test_nora_can_arrive_on_the_day_maya_leaves(self):
        service, _, _ = new_service()
        service.reserve(MAYA, R7, nov(12, 14))
        self.assertEqual("Accepted R102", str(service.reserve(NORA, R7, nov(14, 16))))

    def test_check_out_must_be_after_check_in(self):
        service, store, _ = new_service()
        self.assertEqual("InvalidDates", str(service.reserve(OMAR, R8, nov(15, 15))))
        self.assertEqual(0, store.count())

    def test_cancelling_frees_the_room_again(self):
        service, _, _ = new_service()
        service.reserve(MAYA, R7, nov(12, 14))
        self.assertTrue(service.cancel("R101"))
        self.assertIn(R7, service.find_free_rooms(nov(12, 14)))

    def test_one_confirmation_per_accepted_booking(self):
        service, _, sender = new_service()
        service.reserve(MAYA, R7, nov(12, 14))
        service.reserve(OMAR, R7, nov(13, 15))
        service.reserve(NORA, R7, nov(14, 16))
        self.assertEqual(["R101", "R102"], sender.sent)

    def test_a_failed_confirmation_keeps_the_booking(self):
        service, store, _ = new_service(failing_sender=True)
        result = service.reserve(MAYA, R7, nov(12, 14))
        self.assertEqual("Accepted R101", str(result))
        self.assertTrue(result.notification_failed)
        self.assertEqual(1, store.count())

    def test_sms_confirmations_need_no_change_to_booking_service(self):
        sms = SmsNotificationSender()
        service = BookingService([R7, R8], InMemoryReservationStore(), sms)
        service.reserve(MAYA, R7, nov(12, 14))
        self.assertEqual(1, sms.sent)


if __name__ == "__main__":
    unittest.main()
EOF_FILE
mkdir -p "$(dirname 'pyproject.toml')"
cat > 'pyproject.toml' << 'EOF_FILE'
# The three borders between the modules. Run:  lint-imports
[tool.importlinter]
root_package = "hotel_booking"

[[tool.importlinter.contracts]]
name = "Reservations uses only the public contracts of other modules"
type = "forbidden"
source_modules = ["hotel_booking.reservations"]
forbidden_modules = ["hotel_booking.rooms.internal", "hotel_booking.payments.internal", "hotel_booking.notifications.internal"]

[[tool.importlinter.contracts]]
name = "Rooms does not depend on any other module"
type = "forbidden"
source_modules = ["hotel_booking.rooms"]
forbidden_modules = ["hotel_booking.reservations", "hotel_booking.payments", "hotel_booking.notifications"]

[[tool.importlinter.contracts]]
name = "Payments and Notifications do not depend on Reservations"
type = "forbidden"
source_modules = ["hotel_booking.payments", "hotel_booking.notifications"]
forbidden_modules = ["hotel_booking.reservations"]
EOF_FILE
rm -f hotel_booking/booking.py hotel_booking/domain.py hotel_booking/stores.py
find . -name __pycache__ -not -path "./.venv/*" -prune -exec rm -rf {} + 2>/dev/null || true
python3 -m unittest 2>&1 | tail -3
echo "== 5-qadam: namoyish"
python3 main.py | wc -l
echo "== 6-qadam: arxitektura testlari (import-linter)"
if [ ! -d .venv ]; then python3 -m venv .venv; fi
.venv/bin/python -m pip install -q import-linter
.venv/bin/lint-imports | tail -6
echo "== 7-qadam: chegarani ataylab buzamiz"
cp hotel_booking/reservations/booking.py /tmp/booking_backup.py
python3 - << 'EOF'
p = "hotel_booking/reservations/booking.py"
lines = open(p, encoding="utf-8").read().split("\n")
i = next(n for n, l in enumerate(lines) if l.startswith("from hotel_booking.notifications import"))
lines.insert(i + 1, "from hotel_booking.notifications.internal import EmailNotificationSender  # step 7: undo after the check fails")
open(p, "w", encoding="utf-8").write("\n".join(lines))
EOF
set +e
.venv/bin/lint-imports | tail -9
BROKEN=$?
set -e
cp /tmp/booking_backup.py hotel_booking/reservations/booking.py
echo "== 7-qadam: bekor qildik, qayta tekshiramiz"
.venv/bin/lint-imports | tail -3
echo "== 8-qadam: hamma tekshiruv, poyga, ADR va design-notes"
python3 -m unittest 2>&1 | tail -3
python3 main.py --race | tail -2
cat > Docs/adr-001-modular-monolith.md << 'EOF_FILE'
# ADR-001: Mehmonxona bron qilish ilovasini modulli monolit sifatida boshlash

Status: Accepted, 4 December 2026

## Context
Butun ilovani bitta kichik jamoa quradi va chiqaradi. Mehmonxonada to'rtta biznes
sohasi bor: Rooms, Reservations, Payments va Notifications. Eng muhim ssenariylar:
S2 (ikki marta bron qilish yo'q) va S3 (xabar yuborilmasa ham bron saqlanadi).
Hozircha hech narsani alohida chiqarish yoki alohida masshtablash kerak emas.

## Decision
To'rtta modulli bitta ilova. Har bir modulda ochiq kontrakt va ichki kod bor.
Bron qilish qoidasiga Reservations egalik qiladi. Arxitektura testlari modullarning
bir-birining ichki kodidan foydalanishiga yo'l qo'ymaydi.

## Alternatives considered
Payments va Notifications uchun alohida servislar: mustaqil chiqarish va
masshtablash, lekin tarmoq xatolari, qayta urinishlar, ko'proq joylashtirish va
ko'proq monitoring.

## Consequences
+ Bitta yig'ish, bitta joylashtirish, mahalliy metod chaqiruvlari; S2 bir joyda tekshiriladi.
- Hamma modullar birga chiqariladi.
- Chegaralar faqat arxitektura testlari ishlab turgandagina saqlanadi (P06, va P25 dan boshlab CI da).

## Revisit when
Biror modulga o'zining chiqarish jadvali yoki o'zining masshtablashi kerak bo'lsa,
taxmin bilan emas, o'lchab ko'rib (L07/P13 buni haqiqiy sabablar bilan hal qiladi).
EOF_FILE
cat >> Docs/design-notes.md << 'EOF_FILE'

## Architecture rules

- Reservations boshqa modullarning faqat ochiq kontraktlaridan foydalanadi: BookingService Notifications kontraktidan foydalanishi mumkin, email yuboruvchidan esa hech qachon.
- Rooms hech qanday boshqa modulga bog'liq emas: u bronlar, pul yoki xabarlar haqida hech narsa bilmaydi.
- Payments va Notifications Reservations ga bog'liq emas: strelkalar bir tomonga, Reservations dan tashqariga yo'naladi.

## After

- Tests: 8 ta test o'tdi (8 ta yashil), yana 3 ta arxitektura kontrakti saqlandi (jami 11 ta tekshiruv).
- Demo: namoyish P04 dagi o'sha to'qqizta qatorni chiqardi, "Before" bo'limidagi bilan bir xil.
- Race: poyga hamon ikki marta bron qildi ("Double booking!"), "Before" dagi bilan bir xil.

## Broken on purpose

Reservations qoidasi buzildi ("faqat ochiq kontraktlardan foydalanadi"): reservations/booking.py ga Notifications ning ichki EmailNotificationSender ini import qilish qatori qo'shilganda lint-imports "hotel_booking.reservations.booking -> hotel_booking.notifications.internal" deb xabar berdi (Contracts: 2 kept, 1 broken). Qatorni olib tashlagach hamma tekshiruv yana yashil bo'ldi.
EOF_FILE
find . -name __pycache__ -not -path "./.venv/*" -prune -exec rm -rf {} + 2>/dev/null || true
echo "TAYYOR: Docs/design-notes.md ga Architecture rules, Broken on purpose, After bo'limlari qo'shildi."
