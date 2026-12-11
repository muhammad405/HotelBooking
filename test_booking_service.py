"""Tests for the booking service after the P06 move into modules.

Run them from the hotel-booking folder:  python -m unittest -v
"""
import unittest
from datetime import date

from hotel_booking.notifications.internal import SmsNotificationSender
from hotel_booking.reservations import BookingService, Comparison, DateRange, Guest, advance, compare
from hotel_booking.reservations.internal import InMemoryFrontDesk, InMemoryReservationStore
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
    return BookingService([R7, R8], store, InMemoryFrontDesk(), sender), store, sender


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

    def test_a_confirmation_that_cannot_be_written_fails_the_booking(self):
        # P12c: the note is part of the booking now (a row in its own transaction), so a note that
        # cannot be written must fail the booking instead of being swallowed.
        service, _, _ = new_service(failing_sender=True)
        with self.assertRaises(RuntimeError):
            service.reserve(MAYA, R7, nov(12, 14))

    def test_sms_confirmations_need_no_change_to_booking_service(self):
        sms = SmsNotificationSender()
        service = BookingService([R7, R8], InMemoryReservationStore(), InMemoryFrontDesk(), sms)
        service.reserve(MAYA, R7, nov(12, 14))
        self.assertEqual(1, sms.sent)


class VersionTests(unittest.TestCase):
    def test_an_edit_that_saw_exactly_what_is_stored_is_the_same(self) -> None:
        self.assertEqual(Comparison.SAME, compare({"A": 2, "B": 1}, {"A": 2, "B": 1}))

    def test_an_edit_that_missed_a_stored_change_is_older(self) -> None:
        self.assertEqual(Comparison.OLDER, compare({"A": 1, "B": 1}, {"A": 2, "B": 1}))

    def test_an_edit_that_saw_everything_and_more_is_newer_and_moves_this_machine_on(self) -> None:
        self.assertEqual(Comparison.NEWER, compare({"A": 1, "B": 1}, {"A": 1}))
        self.assertEqual({"A": 2, "B": 1}, advance({"A": 1, "B": 1}, {"A": 1}))

    def test_two_edits_that_never_saw_each_other_clash(self) -> None:
        # The tablet's {"B": 1} has no A at all: a machine missing from one side counts as 0 there.
        self.assertEqual(Comparison.CLASH, compare({"B": 1}, {"A": 1}))


if __name__ == "__main__":
    unittest.main()
