# test_api.py
"""The API tests: HTTP in, HTTP out, with the reservations in a list and the cache in a dictionary.

Run them with the other tests from the hotel-booking folder:  python -m unittest -v
"""
import threading
import time
import unittest
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal

from fastapi.testclient import TestClient

from hotel_booking.api import CountingReservationStore, Stats, create_app
from hotel_booking.api_reads import ReadAnswer, ReadFrom, ReadYourWrites
from hotel_booking.api_retry import with_backoff
from hotel_booking.api_saga import BookingSaga, HotelWork, InMemorySagaLog
from hotel_booking.api_cache import AvailabilityCache
from hotel_booking.notifications import Confirmation
from hotel_booking.payments.internal import STARTING_BALANCES, InMemoryCardCompany
from hotel_booking.notifications.internal import EmailNotificationSender, QueuedNotificationSender
from hotel_booking.reservations import BookingService, DateRange, Guest, OverlapRejected, Reservation
from hotel_booking.reservations.internal import InMemoryFrontDesk, InMemoryIdempotencyStore, InMemoryReservationStore
from hotel_booking.rooms import Room

R7 = Room("R7", "Standard")
R8 = Room("R8", "Deluxe")
SEARCH = "/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
MAYA = {"guestName": "Maya", "guestEmail": "maya@example.com", "room": "R7", "checkIn": "2026-11-12", "checkOut": "2026-11-14"}
OMAR = {"guestName": "Omar", "guestEmail": "omar@example.com", "room": "R7", "checkIn": "2026-11-13", "checkOut": "2026-11-15"}
BOTH_FREE = ('{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R7","type":"Standard"},'
             '{"number":"R8","type":"Deluxe"}],"next":null}')
ONLY_R8 = '{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R8","type":"Deluxe"}],"next":null}'


class TestClock:
    def __init__(self) -> None:
        self.current = datetime(2026, 11, 12, 9, 0, tzinfo=timezone.utc)

    def __call__(self) -> datetime:
        return self.current

    def advance(self, seconds: float) -> None:
        self.current += timedelta(seconds=seconds)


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


def new_app(slow_step_seconds: float = 0, replica_is_behind: bool = False, clock=None, card=None,
            after_charge=lambda charge_request: None, desk=None):
    """One app with a primary store and a replica store for read-routing tests. P12c: bookings go through
    a saga over lists in memory, with the card company in a dictionary."""
    store = InMemoryReservationStore()
    replica_store = InMemoryReservationStore() if replica_is_behind else store
    keys = InMemoryIdempotencyStore()
    stats = Stats()
    rooms = [R7, R8]
    card = card or InMemoryCardCompany(STARTING_BALANCES)
    desk = desk or InMemoryFrontDesk()
    runs = InMemorySagaLog()
    cache = AvailabilityCache(InMemoryKeyValueStore())

    def service(selected_store) -> BookingService:
        return BookingService(rooms, CountingReservationStore(selected_store, stats), desk, EmailNotificationSender(),
                              slow_step_seconds=slow_step_seconds)

    def unit_of_work(work):
        return work(service(store), keys)

    def hotel(work):
        return work(HotelWork(service(store), keys, runs))

    def read_unit_of_work(read_from, work):
        selected_store = store if read_from is ReadFrom.PRIMARY else replica_store
        answer = work(BookingService(
            rooms, CountingReservationStore(selected_store, stats), desk,
            EmailNotificationSender()
        ), keys)
        return ReadAnswer(answer, read_from)

    app = create_app(
        rooms, unit_of_work, stats, cache,
        BookingSaga(hotel, card, after_charge, rooms_changed=cache.invalidate),
        read_unit_of_work=read_unit_of_work,
        read_your_writes=ReadYourWrites(
            clock or (lambda: datetime.now(timezone.utc)),
            timedelta(seconds=5),
        ),
    )
    return app, store


def new_client() -> TestClient:
    """The web app with the in-memory store and cache; FastAPI's TestClient sends the requests without a network."""
    return TestClient(new_app()[0])

class ApiTests(unittest.TestCase):
    def test_a_booking_can_be_read_back(self):
        client = new_client()
        booked = client.post("/reservations", json=MAYA)
        self.assertEqual(201, booked.status_code)

        response = client.get("/reservations/R101")
        self.assertEqual(200, response.status_code)
        self.assertEqual("primary", response.headers["Hotel-Read-From"])
        self.assertEqual({
            "id": "R101",
            "status": "Confirmed",
            "guestName": "Maya",
            "guestEmail": "maya@example.com",
            "room": "R7",
            "checkIn": "2026-11-12",
            "checkOut": "2026-11-14",
            "specialRequest": None,
            "version": {},
        }, response.json())

        missing = client.get("/reservations/R999")
        self.assertEqual(404, missing.status_code)
        self.assertEqual("NotFound", missing.json()["title"])
        self.assertEqual("primary", missing.headers["Hotel-Read-From"])

    def test_a_guest_sees_her_own_booking_while_the_replica_is_behind(self):
        app, _ = new_app(replica_is_behind=True)
        client = TestClient(app)

        booked = client.post("/reservations", json=MAYA)
        self.assertEqual(201, booked.status_code)

        read = client.get("/reservations/R101")
        self.assertEqual(200, read.status_code)
        self.assertEqual("primary", read.headers["Hotel-Read-From"])

    def test_someone_who_has_not_written_reads_the_replica(self):
        app, _ = new_app(replica_is_behind=True)
        client = TestClient(app)

        booked = client.post("/reservations", json=MAYA)
        self.assertEqual(201, booked.status_code)
        cookie = booked.headers["set-cookie"].split(";", 1)[0]

        client.cookies.clear()
        read = client.get("/reservations/R101", headers={"Cookie": cookie})
        self.assertEqual(200, read.status_code)
        self.assertEqual("primary", read.headers["Hotel-Read-From"])

        # A different client, without the write cookie, still sees the stale replica.
        stranger = TestClient(app)
        stranger_read = stranger.get("/reservations/R101")
        self.assertEqual(404, stranger_read.status_code)
        self.assertEqual("replica", stranger_read.headers["Hotel-Read-From"])

    def test_her_reads_go_back_to_the_replica_when_the_window_ends(self):
        clock = TestClock()
        app, _ = new_app(replica_is_behind=True, clock=clock)
        client = TestClient(app)

        booked = client.post("/reservations", json=MAYA)
        self.assertEqual(201, booked.status_code)
        cookie = booked.headers["set-cookie"].split(";", 1)[0]
        client.cookies.clear()

        clock.advance(4.9)
        recent = client.get("/reservations/R101", headers={"Cookie": cookie})
        self.assertEqual(200, recent.status_code)
        self.assertEqual("primary", recent.headers["Hotel-Read-From"])

        clock.advance(0.2)
        expired_window = client.get("/reservations/R101", headers={"Cookie": cookie})
        self.assertEqual(404, expired_window.status_code)
        self.assertEqual("replica", expired_window.headers["Hotel-Read-From"])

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


class SafeRetryTests(unittest.TestCase):
    """P11: a booking that is sent twice is made once, and a retry loop knows when to stop."""

    @staticmethod
    def _book(client: TestClient, key: str, body: dict):
        """A POST carrying an Idempotency-Key header, as a retry would send it."""
        return client.post("/reservations", json=body, headers={"Idempotency-Key": key})

    def test_the_same_key_twice_makes_one_booking_and_returns_the_same_id(self) -> None:
        app, store = new_app()
        client = TestClient(app)

        first = self._book(client, "k-7f3a", MAYA)
        retry = self._book(client, "k-7f3a", MAYA)

        self.assertEqual(201, first.status_code)
        self.assertEqual(201, retry.status_code)
        self.assertEqual(first.content, retry.content)
        self.assertEqual(1, store.count(), "the retry did not book again")

    def test_a_key_reused_for_a_different_request_is_refused_with_422(self) -> None:
        client = TestClient(new_app()[0])
        self._book(client, "k-7f3a", MAYA)

        other = self._book(client, "k-7f3a", {**MAYA, "room": "R8"})

        self.assertEqual(422, other.status_code)
        self.assertEqual("IdempotencyKeyReused", other.json()["title"])

    def test_two_different_keys_make_two_bookings(self) -> None:
        app, store = new_app()
        client = TestClient(app)

        first = self._book(client, "k-1", MAYA)
        second = self._book(client, "k-2", {**MAYA, "room": "R8"})

        self.assertEqual([201, 201], [first.status_code, second.status_code])
        self.assertNotEqual(first.json()["id"], second.json()["id"])
        self.assertEqual(2, store.count())

    def test_the_retry_helper_stops_at_its_deadline(self) -> None:
        attempts = 0
        slept = 0
        clock = 0
        attempt_ms = 0  # how long one attempt takes to fail

        def operation() -> str:
            nonlocal attempts, clock
            attempts += 1
            clock += attempt_ms
            raise RuntimeError("the server never answered")

        def sleep(ms: int) -> None:
            nonlocal slept, clock
            slept += ms
            clock += ms

        # Always fails, so only the deadline can end this. The waits are fixed at the ceiling and
        # the sleeping is counted rather than done, so the test is fast and its result is exact.
        # The clock is fake too: sleeping moves it on, and the attempts here take no time.
        with self.assertRaises(RuntimeError) as failure:
            with_backoff(operation, deadline_ms=1000, wait=lambda ceiling: ceiling, sleep=sleep,
                         now=lambda: clock)

        self.assertEqual("the server never answered", str(failure.exception))
        self.assertEqual(4, attempts, "waits of 100, 200, 400 fit in 1000 ms; the 800 after the fourth does not")
        self.assertEqual(700, slept, "100 + 200 + 400, and then it stopped")

        # Now each attempt takes 300 ms to fail: the deadline counts the attempts as well as the waits.
        attempts, slept, clock, attempt_ms = 0, 0, 0, 300
        with self.assertRaises(RuntimeError):
            with_backoff(operation, deadline_ms=1000, wait=lambda ceiling: ceiling, sleep=sleep,
                         now=lambda: clock)

        self.assertEqual(3, attempts, "ends at 300, 700, 1200; at 1200 the 400 ms wait would pass 1000 ms")
        self.assertEqual(300, slept, "100 + 200, and then it stopped")


class DepositTests(unittest.TestCase):
    """P12b/P12c: a booking takes 120 EUR a night from the guest's card, or is not made."""
    def test_a_booking_takes_the_deposit(self) -> None:
        card = InMemoryCardCompany(STARTING_BALANCES)
        client = TestClient(new_app(card=card)[0])
        booked = client.post("/reservations", json=MAYA)  # R7, 12-14 November: two nights
        self.assertEqual(201, booked.status_code)
        self.assertEqual({"c-R101": ("charge", Decimal(240))}, card.charges)
        self.assertEqual(Decimal(260), card.balances["maya@example.com"], "500 - 240")

    def test_a_declined_deposit_books_nothing(self) -> None:
        card = InMemoryCardCompany(STARTING_BALANCES)
        app, store = new_app(card=card)
        client = TestClient(app)
        # Ali has 100 EUR on his card; two nights cost 240.
        refused = client.post("/reservations", json=dict(MAYA, guestName="Ali", guestEmail="ali@example.com"))
        self.assertEqual(402, refused.status_code)
        self.assertEqual("DepositDeclined", refused.json()["title"])
        self.assertEqual("Cancelled", store.find("R101").status.value, "the held room was let go")
        self.assertEqual(Decimal(100), card.balances["ali@example.com"], "and no money was taken")
        self.assertEqual(200, client.get("/reservations/R101").status_code)
        self.assertEqual(201, client.post("/reservations", json=dict(MAYA, guestName="Maya")).status_code,
                         "the room is free for the next guest")


class CrashForTest(Exception):
    """Stands in for the app dying after the card company took the money."""


class SagaAnswerTests(unittest.TestCase):
    def test_a_repeat_while_the_booking_is_unfinished_is_told_to_wait(self) -> None:
        def crash(charge_request: str) -> None:
            raise CrashForTest(charge_request)

        client = TestClient(new_app(after_charge=crash)[0])
        with self.assertRaises(CrashForTest):
            client.post("/reservations", json=MAYA, headers={"Idempotency-Key": "k-7f3a"})
        repeat = client.post("/reservations", json=MAYA, headers={"Idempotency-Key": "k-7f3a"})
        self.assertEqual(409, repeat.status_code)
        self.assertEqual("BookingInProgress", repeat.json()["title"])
        self.assertEqual("1", repeat.headers["Retry-After"])


def edit_request(client: TestClient, text: str | None, based_on: dict[str, int]):
    return client.put("/reservations/R101/special-request", json={"specialRequest": text, "basedOn": based_on})


class SpecialRequestTests(unittest.TestCase):
    """P12c Step 5: one counter per machine, compared on every edit."""

    def test_an_edit_based_on_the_stored_version_is_accepted_and_counted(self) -> None:
        client = new_client()
        client.post("/reservations", json=MAYA)
        accepted = edit_request(client, "late checkout", {})
        self.assertEqual(200, accepted.status_code)
        self.assertEqual({"id": "R101", "specialRequest": "late checkout", "version": {"A": 1}}, accepted.json())

    def test_an_edit_based_on_an_older_version_is_refused(self) -> None:
        client = new_client()
        client.post("/reservations", json=MAYA)
        edit_request(client, "late checkout", {})
        stale = edit_request(client, "early check-in", {})  # read before the late checkout was saved
        self.assertEqual(409, stale.status_code)
        self.assertEqual("VersionStale", stale.json()["title"])

    def test_two_edits_that_never_saw_each_other_are_both_kept(self) -> None:
        app, store = new_app()
        client = TestClient(app)
        client.post("/reservations", json=MAYA)
        edit_request(client, "late checkout", {})  # machine A: now {"A": 1}
        clash = edit_request(client, "extra bed", {"B": 1})  # the tablet, machine B, offline
        self.assertEqual(409, clash.status_code)
        self.assertEqual("EditClash", clash.json()["title"])
        self.assertEqual([("R101", "late checkout", {"A": 1}, "extra bed", {"B": 1})], store.clashes)
        self.assertEqual("late checkout", client.get("/reservations/R101").json()["specialRequest"])


if __name__ == "__main__":
    unittest.main()
