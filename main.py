# main.py
"""P11 - Hotel booking: the P10 app with a booking that can be retried safely (Idempotency-Key).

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
from datetime import date
from typing import Callable

import uvicorn
from fastapi.responses import Response
from redis import Redis
from redis.backoff import NoBackoff
from redis.retry import Retry
from sqlalchemy import create_engine
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from hotel_booking.api import CountingReservationStore, Stats, create_app, problem
from hotel_booking.api_commit import Outcome, PostgresDecisionLog, PostgresParticipant, TwoPhaseCommit
from hotel_booking.api_reads import ReadAnswer, ReadFrom
from hotel_booking.api_cache import AvailabilityCache, RedisKeyValueStore
from hotel_booking.notifications import NotificationCounts
from hotel_booking.notifications.broker import RedisStreamBroker
from hotel_booking.notifications.email_service import EmailService
from hotel_booking.notifications.internal import EmailNotificationSender
from hotel_booking.notifications.outbox import OutboxNotificationSender
from hotel_booking.notifications.relay import OutboxRelay
from hotel_booking.payments.internal import STARTING_BALANCES, InMemoryPaymentService, PostgresPaymentService
from hotel_booking.reservations import BookingResult, BookingService, DateRange, Guest, IdempotencyStore
from hotel_booking.reservations.internal import InMemoryReservationStore, PostgresIdempotencyStore, PostgresReservationStore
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
    service = BookingService(CATALOG.all(), store, InMemoryPaymentService(STARTING_BALANCES), email)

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
    service = BookingService(CATALOG.all(), store, InMemoryPaymentService(STARTING_BALANCES),
                             EmailNotificationSender(), slow_step_seconds=0.5)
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
    replica_engine = create_engine(
        f"postgresql+psycopg://hotel:hotel@localhost:{os.getenv('HOTEL_REPLICA_PORT', '5433')}/hotel"
    )
    rooms = PostgresRoomCatalog(engine).all()
    # P10: the mail server is slow. HOTEL_EMAIL_SECONDS makes the sender as slow as a real one.
    # P12c: it is no longer behind a queue in memory: the email service below calls it, one note at a time.
    email = EmailNotificationSender(send_seconds=float(os.getenv("HOTEL_EMAIL_SECONDS", "0")))
    stats = Stats()
    redis = Redis(host="localhost", port=int(os.getenv("HOTEL_REDIS_PORT", "6379")), decode_responses=True)
    redis.ping()  # stop here if Redis is not running
    cache = AvailabilityCache(RedisKeyValueStore(redis))
    # Step 1 widens the gap between the check and the save, so the race happens every run.
    slow_step = float(os.getenv("HOTEL_SLOW_STEP", "0"))

    # P12b: the payments database, a second PostgreSQL that commits on its own. A stopped one must
    # answer at once, so a booking is refused in two seconds rather than hanging. pool_pre_ping
    # checks a pooled connection before using it, so a payments database that was stopped and started
    # again - as Step 3 does - is simply connected to afresh.
    payments_url = f"postgresql+psycopg://hotel:hotel@localhost:{os.getenv('HOTEL_PAYMENTS_PORT', '5434')}/payments"
    payments = create_engine(payments_url, pool_pre_ping=True, connect_args={"connect_timeout": 2})
    # P12b: the coordinator's own small pools, one per database. COMMIT PREPARED and the decision
    # never wait for a connection a request is holding, and nothing connects until it is needed.
    hotel_commits = create_engine(engine.url, pool_size=2, max_overflow=0, pool_pre_ping=True)
    payments_commits = create_engine(payments_url, pool_size=2, max_overflow=0, pool_pre_ping=True,
                                     connect_args={"connect_timeout": 2})

    def between_phases(transaction: str) -> None:
        # Step 5: die after the decision is written and before anybody is told, the way a crash does.
        if os.getenv("HOTEL_CRASH_BETWEEN_PHASES") == "1":
            print(f"HOTEL_CRASH_BETWEEN_PHASES: booking-{transaction} and payment-{transaction} are prepared "
                  "and the decision is written; stopping before either database is told.", flush=True)
            os._exit(1)

    coordinator = TwoPhaseCommit(PostgresDecisionLog(hotel_commits), between_phases)

    # P12c Step 2: the relay and the email service, each on its own connections - one to the hotel
    # database, one to the broker - so neither ever waits for a connection a request is holding.
    def new_broker() -> RedisStreamBroker:
        # No retries inside the Redis client, and two-second timeouts: a broker that is down shows up
        # in the relay's and the email service's own loops, which say so once and try every second.
        port = int(os.getenv("HOTEL_BROKER_PORT", "6380"))
        return RedisStreamBroker(lambda: Redis(host="localhost", port=port, decode_responses=True,
                                               retry=Retry(NoBackoff(), 0), socket_connect_timeout=2,
                                               socket_timeout=2))

    def before_mark(note_id: int) -> None:
        # Step 2: the relay dies after the broker has the note and before the outbox says so.
        if os.getenv("HOTEL_CRASH_BEFORE_MARK") == "1":
            print(f"HOTEL_CRASH_BEFORE_MARK: note {note_id} is published and not marked sent - stopping now.",
                  flush=True)
            os._exit(1)

    relay = OutboxRelay(create_engine(engine.url, pool_size=1, max_overflow=0, pool_pre_ping=True),
                        new_broker(), before_mark)
    emails = EmailService(create_engine(engine.url, pool_size=1, max_overflow=0, pool_pre_ping=True),
                          new_broker(), email)

    def unit_of_work(work: Callable[[BookingService, IdempotencyStore], Response]) -> Response:
        # One request: a fresh store over its own session, counted for GET /stats; save what changed
        # at the end. P11 makes it one transaction, shared by the reservations and the idempotency
        # keys, and commits only when the request succeeded - so a refused booking leaves no key
        # behind, and a crash midway leaves neither the key nor the booking.
        # P12b adds a second transaction, in the payments database, opened only when a deposit is
        # taken - so a cancel or a read never needs the payments database.
        # If work raises, closing the sessions rolls both transactions back.
        with Session(engine) as session, Session(payments) as payments_session:
            transaction = session.begin()
            store = PostgresReservationStore(session, rooms)
            keys = PostgresIdempotencyStore(session)
            deposits = PostgresPaymentService(payments_session)
            answer = work(BookingService(rooms, CountingReservationStore(store, stats), deposits,
                                         OutboxNotificationSender(session),
                                         slow_step_seconds=slow_step), keys)
            store.save_changes()
            if not 200 <= answer.status_code < 300:
                transaction.rollback()  # and the payments transaction, if any, when its session closes
                return answer
            if deposits.taken_for is None:
                # A cancel, or a retry answered from its key: only the hotel database changed.
                transaction.commit()
                return answer
            # P12b: two databases changed. They commit together, or neither does.
            outcome = coordinator.commit(deposits.taken_for, [
                PostgresParticipant("booking", session, hotel_commits),
                PostgresParticipant("payment", payments_session, payments_commits),
            ])
            if outcome == Outcome.ABORTED:
                return problem(503, "NotBooked",
                               "The two databases could not both promise to commit, so nothing was booked.")
            return answer

    def run_read(engine_to_use, work):
        with Session(engine_to_use) as session:
            store = PostgresReservationStore(session, rooms)
            keys = PostgresIdempotencyStore(session)
            # A read never takes a deposit, so it does not need the payments database.
            service = BookingService(
                rooms, CountingReservationStore(store, stats), InMemoryPaymentService({}), OutboxNotificationSender(session)
            )
            return work(service, keys)

    def read_unit_of_work(read_from, work):
        if read_from is ReadFrom.PRIMARY:
            return ReadAnswer(run_read(engine, work), ReadFrom.PRIMARY)
        try:
            return ReadAnswer(run_read(replica_engine, work), ReadFrom.REPLICA)
        except OperationalError:
            # Replica is unavailable: answer the read from the primary instead.
            return ReadAnswer(run_read(engine, work), ReadFrom.PRIMARY)

    # Step 4 of P09 starts a second instance with HOTEL_PORT=5081, against the same database.
    # P12c: the four notification counters on /stats stay 0 - the queue in memory they counted is gone.
    relay.start()
    emails.start()
    try:
        uvicorn.run(create_app(rooms, unit_of_work, stats, cache, lambda: NotificationCounts(0, 0, 0, 0),
                               read_unit_of_work),
                    host="localhost", port=int(os.getenv("HOTEL_PORT", "5080")))
    finally:
        relay.stop()
        emails.stop()


if __name__ == "__main__":
    if "--race" in sys.argv:
        run_race()
    elif "--demo" in sys.argv:
        run_demo()
    else:
        run_api()
