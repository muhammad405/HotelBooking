# Outbox trace

## Step 1

The app was started with HOTEL_EMAIL_SECONDS=10, Maya booked R7 for 12-14 November (R101) and the
app was killed with kill -9 within ten seconds, so nothing ran on the way out.

- /stats before the kill: notificationsAccepted 1, notificationsCompleted 0. After the restart:
  every counter is 0.
- The databases hold R101 as Confirmed, and Maya's balance is 260.00 (240 taken).
- Nothing still knows an email is owed. The email was in P10's queue, a list in the app's memory,
  and it died with the process.
