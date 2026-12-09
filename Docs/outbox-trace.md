# Outbox trace

## Step 1

The app was started with HOTEL_EMAIL_SECONDS=10, Maya booked R7 for 12-14 November (R101) and the
app was killed with kill -9 within ten seconds, so nothing ran on the way out.

- /stats before the kill: notificationsAccepted 1, notificationsCompleted 0. After the restart:
  every counter is 0.
- The databases hold R101 as Confirmed, and Maya's balance is 260.00 (240 taken).
- Nothing still knows an email is owed. The email was in P10's queue, a list in the app's memory,
  and it died with the process.

## Step 2: the outbox

- With the broker stopped, Maya's booking still answered 201 (R101). Note 9001 waited in the outbox
  (sent = f, emails 0) and the relay and the email service each said once that the broker did not
  answer. When the broker came back, the note was published, marked sent, and one email was sent.
- With HOTEL_CRASH_BEFORE_MARK=1 the app stopped after publishing note 9002 (Nora, R102) and before
  marking it. After the restart the relay published 9002 again: the stream has it twice (XLEN 3).
  The email service sent one email and skipped the second copy: "Note 9002 again: already handled".
- Publish first, then mark: a crash can repeat a note, never lose it. The email service's table of
  handled notes is what makes the repeat harmless. XPENDING is 0: nothing is left unacknowledged.
