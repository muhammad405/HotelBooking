# ADR-008: which of the hotel's jobs are sagas, and which stay inside one database

## Status
Accepted - P12c. Supersedes ADR-007.

## Context
From P12c the guests' money is with a card company: another company's system, which commits every
charge and refund at once and offers exactly two calls, each carrying a request id the hotel makes. It
will never hold a transaction open for the hotel, so ADR-007's two-phase commit cannot include it.
Step 1 also showed a confirmation email lost for good: the app died after the booking committed, and
the queue that owed the email lived only in memory.

## Decision
| Job | Decided | How |
|---|---|---|
| A room is never sold twice | Inside one database | The exclusion constraint. A Pending reservation holds the room too. |
| A booking and its deposit | A saga | Hold (Pending), charge `c-R<n>`, confirm; progress in `saga_runs`. |
| The confirmation email | The outbox | A row in the confirmation's own transaction; relay, broker, email service. |
| A cancel | Inside one database | The status changes; the deposit is not given back (ADR-007's rule, kept). |
| The guest's special request | Version vectors | One counter per machine; a clash is kept, never decided by a clock. |

- The saga is orchestrated by the app. Each step commits on its own system at once, and its state is
  written in the same hotel transaction as the step's own change, compare-and-set first. A request id is
  made once per step and sent unchanged on every retry; the card company answers a request id it has
  seen from its own record.
- When a later step is refused, the transaction that decides "not booked" also lets the room go and frees
  the Idempotency-Key. Only the money waits: the refund `r-R<n>` follows, and the run ends
  `compensated`, or `stuck` when the card company refuses it.
- A run nobody is driving - `stuck`, or left halfway - is listed by one query, the in-tray, which somebody
  reads every day: `SELECT * FROM saga_runs WHERE state NOT IN ('done', 'compensated')`.
- When the app starts, before it takes a request, it drives every unfinished run on from its state.
- The relay publishes a note before it marks it sent; the email service skips a note id it has recorded.
  Every note is recorded once, by its id, although one may be delivered twice. The email itself goes out
  twice only if its record does not commit after it was sent - the service stops, or the database fails,
  in between.

## Consequences
- A booking is visibly half-made while its saga runs: Pending in the database, and held. Every query that
  asks "is this room free?" has to count Pending - the database does not know what it means.
- A guest's statement can show a charge and a refund for a booking that was never confirmed.
- A stuck run needs a person: the money is owed and nothing automatic will pay it (Step 4: R103, Nora).
- Recovery happens only when the app starts, however long it was down; a refund the card company could
  not be reached for waits until then. A real orchestrator would also retry on a timer.
- The outbox and emails tables grow with every booking, and nothing here deletes from them. An emails row
  must outlive every repeat of its note: delete it too early and the duplicate emails come back.
- The broker is a second Redis written to disk on every note: a booking's email can wait for it, the
  booking does not.
- HOTEL_QUEUE_CAPACITY and HOTEL_WORKERS are no longer read: the queue in memory they sized is gone. The
  four notification counters on GET /stats stay 0.
- Contract 1.6.0 changes what clients see: a repeat sent while its booking is still being made answers
  409 BookingInProgress, where P11 waited and answered 201; 402, 409 and 503 leave a Cancelled
  reservation; 409 and 503 can leave a charge and a refund; Cancelled also means never confirmed;
  notificationFailed is always false. Contract 1.7.0 adds the special-request edit, with its 409
  VersionStale and 409 EditClash.
- The decisions table from P12b is no longer written to: nothing coordinates two commits any more.

## Rejected
- Two-phase commit with the card company: it does not speak `PREPARE TRANSACTION`, and would not let
  the hotel hold its locks if it did.
- A choreographed saga, each module reacting to the last one's event: nobody would own the question
  "is this booking finished?", and the hotel's booking is a process with a name and an in-tray.
- Keeping the confirmation in a queue in memory: an email is owed only as long as the process lives.
- Last-write-wins on the special request: a clock would keep one edit and drop the other without a word.
