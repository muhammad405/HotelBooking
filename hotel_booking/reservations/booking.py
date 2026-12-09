from __future__ import annotations

import time
from dataclasses import dataclass
from decimal import Decimal
from typing import Protocol

from hotel_booking.notifications import Confirmation, NotificationSender
from hotel_booking.payments import PaymentService, PaymentStatus
from hotel_booking.reservations.domain import DateRange, Guest, Reservation
from hotel_booking.rooms import Room


# P12b: what a booking takes from the guest's account, per night, in euros. The deposit is not given
# back when a guest cancels: that is the hotel's rule (Docs/adr-007-two-phase-commit.md).
DEPOSIT_PER_NIGHT = Decimal(120)


class OverlapRejected(Exception):
    """A store refused to save a reservation because the room already has a confirmed one for these nights."""


class ReservationStore(Protocol):
    """What BookingService needs from storage. Today a list in memory or PostgreSQL."""

    def count(self) -> int: ...
    def has_overlap(self, room: Room, stay: DateRange) -> bool: ...
    def next_reservation_id(self) -> str: ...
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
    """Owns the booking rule. Uses only the public contracts of Rooms, Payments and Notifications."""

    def __init__(self, rooms: list[Room], store: ReservationStore, payments: PaymentService,
                 notifications: NotificationSender,
                 slow_step_seconds: float = 0) -> None:
        self.rooms = rooms
        self.store = store
        self.payments = payments
        self.notifications = notifications
        self.slow_step_seconds = slow_step_seconds

    def find_free_rooms(self, stay: DateRange) -> list[Room]:
        return [room for room in self.rooms if not self.store.has_overlap(room, stay)]

    def reserve(self, guest: Guest, room: Room, stay: DateRange) -> BookingResult:
        if not stay.is_valid():
            return BookingResult("InvalidDates")
        if self.store.has_overlap(room, stay):
            return BookingResult("Unavailable")

        time.sleep(self.slow_step_seconds)  # 0 normally; the race tool makes this step slow

        reservation = Reservation(self.store.next_reservation_id(), guest, room, stay)
        # P12b: the deposit comes before the save, so a guest who cannot pay leaves nothing behind.
        # In PostgreSQL the two writes are in two databases, and main.py commits both or neither.
        paid = self.payments.take_deposit(reservation.id, guest.email, DEPOSIT_PER_NIGHT * stay.nights())
        if paid == PaymentStatus.DECLINED:
            return BookingResult("DepositDeclined")
        if paid == PaymentStatus.UNAVAILABLE:
            return BookingResult("PaymentsUnavailable")
        try:
            self.store.save(reservation)
        except OverlapRejected:
            # Another request saved an overlapping reservation after our check and before our save.
            # The check was honest when it ran; it had simply stopped being true. The guest gets the
            # same answer either way.
            return BookingResult("Unavailable")
        # Notifications gets its own message: the five fields it needs, not the Reservation.
        # P12c: no try/except here any more. The sender writes a note in this booking's own
        # transaction, so a note that cannot be written must fail the booking: swallowing the error
        # would commit a booking that nothing remembers owes the guest an email. (P10's rule, "a
        # failed message must not undo the booking", was right for a queue in memory.)
        self.notifications.send_confirmation(
            Confirmation(reservation.id, guest.email, room.number, stay.check_in, stay.check_out))
        return BookingResult("Accepted", reservation.id)

    def find_reservation(self, reservation_id: str) -> Reservation | None:
        """Find a reservation by its public ID."""
        return self.store.find(reservation_id)

    def cancel(self, reservation_id: str) -> bool:
        reservation = self.store.find(reservation_id)
        return reservation is not None and reservation.cancel()
