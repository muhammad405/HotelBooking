# The booking as a saga

## Step 3: hold, charge, confirm

| Booking | What happened | saga_runs | Card company |
|---|---|---|---|
| R101, Maya, R7 | 201 | done, Booked | c-R101 charge 240.00 |
| R102, Ali, R7 | 402: 100 on his card | compensated, DepositDeclined | c-R102 declined 0.00 |

Ali's reservation is Cancelled, written in the same transaction as the decision: the room did not
wait. Maya's balance is 260.00, Ali's is still 100.00.
