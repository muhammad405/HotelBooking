# test_outbox.py - P12c Step 2: the outbox, the relay and the email service, on lists in memory.
from __future__ import annotations

import json
import unittest

from hotel_booking.notifications.broker import Delivery
from hotel_booking.notifications.email_service import handle
from hotel_booking.notifications.outbox import CONFIRMED_EVENT, Note
from hotel_booking.notifications.relay import relay_one

PAYLOAD = json.dumps({"reservationId": "R101", "guestEmail": "maya@example.com", "room": "R7",
                      "checkIn": "2026-11-12", "checkOut": "2026-11-14"})


class Crash(Exception):
    """The process dying between two lines."""


def crash(note_id: int) -> None:
    raise Crash()


class ListOutbox:
    """One unsent note, 9001, and a log of what was done to it."""

    def __init__(self, events: list[str]) -> None:
        self.events = events
        self.sent: set[int] = set()

    def lock_next_unsent(self) -> Note | None:
        return None if 9001 in self.sent else Note(9001, CONFIRMED_EVENT, "R101", PAYLOAD)

    def mark_sent(self, note_id: int) -> None:
        self.events.append(f"mark {note_id}")
        self.sent.add(note_id)


class ListBroker:
    def __init__(self, events: list[str]) -> None:
        self.events = events
        self.published: list[int] = []

    def publish(self, note: Note) -> None:
        self.events.append(f"publish {note.id}")
        self.published.append(note.id)


class SetEmailLog:
    def __init__(self) -> None:
        self.handled: set[int] = set()

    def record(self, note_id: int, reservation_id: str) -> bool:
        if note_id in self.handled:
            return False
        self.handled.add(note_id)
        return True


class CountingSender:
    def __init__(self) -> None:
        self.sent = 0

    def send_confirmation(self, confirmation) -> None:
        self.sent += 1


class OutboxTests(unittest.TestCase):
    def test_the_relay_publishes_a_note_before_it_marks_it_sent(self) -> None:
        events: list[str] = []
        outbox, broker = ListOutbox(events), ListBroker(events)
        self.assertTrue(relay_one(outbox, broker, lambda note_id: None))
        self.assertFalse(relay_one(outbox, broker, lambda note_id: None), "nothing left to send")
        self.assertEqual(["publish 9001", "mark 9001"], events)

    def test_a_relay_that_dies_before_marking_publishes_the_note_again(self) -> None:
        events: list[str] = []
        outbox, broker = ListOutbox(events), ListBroker(events)
        with self.assertRaises(Crash):
            relay_one(outbox, broker, crash)  # published, then the process dies
        relay_one(outbox, broker, lambda note_id: None)  # the restarted relay finds it unsent
        self.assertEqual([9001, 9001], broker.published, "at least once: the note went out twice")
        self.assertEqual({9001}, outbox.sent)

    def test_a_note_handed_over_twice_sends_one_email(self) -> None:
        emails, sender = SetEmailLog(), CountingSender()
        note = Note(9001, CONFIRMED_EVENT, "R101", PAYLOAD)
        first = handle(Delivery("1796038504950-0", note), emails, sender)
        second = handle(Delivery("1796038505152-0", note), emails, sender)  # same note, a second entry
        self.assertEqual((True, False), (first, second))
        self.assertEqual(1, sender.sent)


if __name__ == "__main__":
    unittest.main()
