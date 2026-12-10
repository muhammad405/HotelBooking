# The booking as a saga

## Step 3: hold, charge, confirm

| Booking | What happened | saga_runs | Card company |
|---|---|---|---|
| R101, Maya, R7 | 201 | done, Booked | c-R101 charge 240.00 |
| R102, Ali, R7 | 402: 100 on his card | compensated, DepositDeclined | c-R102 declined 0.00 |

Ali's reservation is Cancelled, written in the same transaction as the decision: the room did not
wait. Maya's balance is 260.00, Ali's is still 100.00.

## Step 4: a later step refused

- Nora booked R8, 17-19 November, with HOTEL_CRASH_AFTER_CHARGE=1. The card company took 240 under
  c-R103 and the app died: curl got no answer, the run stayed at room_reserved, R103 was Pending.
- While the app was down, R103 still held R8: a booking of 18-20 November typed in psql was refused by
  reservations_no_overlap.
- R8 was taken out of service and Nora's card was closed, then the app was started. Its first line:
  "Recovery: R103 was room_reserved, now stuck." The charge was asked again under c-R103 and answered
  from the card company's record: still one charge. R103 was Cancelled; the refund r-R103 was refused
  because the card is closed.
- The in-tray query lists R103 with the note "refund r-R103 refused: the card is closed". Nora is owed
  240 (her balance shows 260.00), and nothing automatic will pay it: a person has to pay it some
  other way, for example by a bank transfer.
