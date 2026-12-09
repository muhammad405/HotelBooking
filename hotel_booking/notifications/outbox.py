# hotel_booking/notifications/outbox.py
"""P12c Step 2: the note "somebody must be told", written in the booking's own transaction."""
from __future__ import annotations

import json
from dataclasses import dataclass
from datetime import date
from typing import Protocol

from sqlalchemy import text
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from hotel_booking.notifications import Confirmation

CONFIRMED_EVENT = "BookingConfirmed"


@dataclass(frozen=True)
class Note:
    """One row of the outbox: something somebody must be told. The payload is JSON text."""
    id: int
    event: str
    reservation_id: str
    payload: str

    def confirmation(self) -> Confirmation:
        data = json.loads(self.payload)
        return Confirmation(data["reservationId"], data["guestEmail"], data["room"],
                            date.fromisoformat(data["checkIn"]), date.fromisoformat(data["checkOut"]))


class Publisher(Protocol):
    def publish(self, note: Note) -> None: ...


class OutboxNotificationSender:
    """Keeps the NotificationSender promise by writing a row, not by sending anything.

    It writes on the session it is given - the booking's own - so the note and the booking commit
    together or not at all. There is no try/except here on purpose: a note that cannot be written
    must fail the booking, or the booking would commit with nothing remembering that an email is owed.
    """

    def __init__(self, session: Session) -> None:
        self._session = session

    def send_confirmation(self, confirmation: Confirmation) -> None:
        payload = {"reservationId": confirmation.reservation_id, "guestEmail": confirmation.guest_email,
                   "room": confirmation.room_number, "checkIn": confirmation.check_in.isoformat(),
                   "checkOut": confirmation.check_out.isoformat()}
        self._session.execute(
            text("INSERT INTO outbox (event, reservation_id, payload) VALUES (:event, :id, CAST(:payload AS jsonb))"),
            {"event": CONFIRMED_EVENT, "id": confirmation.reservation_id, "payload": json.dumps(payload)})


def describe(error: Exception) -> str:
    """One short phrase for a loop that says once what is wrong, then keeps trying quietly."""
    name = type(error).__name__
    if name in ("ConnectionError", "TimeoutError", "BusyLoadingError") or "redis" in type(error).__module__:
        return "the broker did not answer"
    if isinstance(error, OperationalError):
        return "the hotel database did not answer"
    return f"{name}: {error}"


def reconnect_quietly(broker: object) -> None:
    """After an error: open a fresh connection if the broker can, and say nothing if it cannot yet."""
    reconnect = getattr(broker, "reconnect", None)
    if reconnect is None:
        return
    try:
        reconnect()
    except Exception:
        pass
