# Two databases, one booking

## One after the other (Step 2)

Omar books R8 for the night of 24 December: booking R901 and a deposit of 120 EUR.

| Moment | Hotel database | Payments database |
|--------|----------------|-------------------|
| Work started | R901 written, not committed | 120 taken from Omar, payment written, not committed |
| The app dies before committing the payment | not affected | rolled back: no payment, Omar still has 500.00 |
| The hotel database commits | R901 Confirmed | no payment |

A booking with no payment. Nothing records that the two belonged together, so nothing will ever
finish the second half. The only repair is by hand - `DELETE FROM reservations WHERE id = 'R901'` -
and only if somebody notices.

## Promises first (Step 2)

The same booking, R902, with `PREPARE TRANSACTION` instead of `COMMIT`.

| Moment | Hotel database | Payments database |
|--------|----------------|-------------------|
| Both prepared | booking-R902: nobody can see it | payment-R902: Omar still shows 500.00 |
| Both psql sessions closed | still prepared | still prepared |
| Decision written | decisions: R902 commit | - |
| COMMIT PREPARED on both | R902 Confirmed | 120.00 taken, Omar has 380.00 |

The promises outlived the sessions that made them. Whoever comes back - you, or a restarted
coordinator - can finish the job, because each side is still holding its half.
