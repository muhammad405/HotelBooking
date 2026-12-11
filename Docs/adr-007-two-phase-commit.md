# ADR-007: a booking and its deposit commit together, with two-phase commit

## Status
Superseded by ADR-008.

## Context
From P12b a booking takes a deposit of 120 EUR a night from the guest's account. The accounts are in
a second PostgreSQL, which commits on its own. Committing the two one after the other can leave half
the job done: in Step 2 booking R901 was left with no payment, and nothing recorded that the two
belonged together.

## Decision
- The app is the coordinator. It runs `PREPARE TRANSACTION 'booking-R<n>'` on the hotel database and
  `'payment-R<n>'` on payments, writes the decision to the decisions table in its own transaction,
  and only then runs `COMMIT PREPARED` on both.
- A declined deposit (402) or an unreachable payments database (503) books nothing. A failed PREPARE
  means abort: what was asked is rolled back and the guest gets 503.
- Once "commit" is written, nothing is undone. A failed COMMIT PREPARED is finished later.
- A request that took no deposit (a cancel, a retried key) commits on the hotel database alone.
- `max_prepared_transactions` is 10 on the hotel database, its replica and payments.
- The deposit is not given back when a guest cancels.

## Consequences
- A booking and its payment end the same way, even through a crash, once the promises are finished.
- Five durable writes instead of two: 0.8 ms more at the median on one MacBook
  (two-phase-cost.md), and more if the databases were far apart.
- The room and the guest's money stay locked for the whole exchange.
- If the app dies between the phases, the locks stay, with no error and no timeout. There is no
  automatic recovery: somebody must watch `pg_prepared_xacts` on both databases and finish each
  promise as the decisions table says (no row means rollback). In Step 5 Omar waited until R105 was
  finished by hand.
- The confirmation email is queued before the commit, so an aborted booking can still send one.
  P12c's outbox addresses this.
- It needs both databases to support PREPARE. A card company's system will not.

## Rejected
- One after the other: leaves the half-finished booking of Step 2.
- One database for both: simplest, but the payments database stands for a separate system.
- A saga: no locks held across systems, but half-finished states are visible and an undo can fail.
