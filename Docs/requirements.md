# Requirements: hotel booking app, version 1

## R1 · Search
A guest or receptionist can list the rooms that are free for given dates.
Check: empty hotel, 12–14 November → R7, R8.
Proof: Free rooms 12-14 Nov: R7, R8

## R2 · Book
A guest or receptionist can book a free room. The app answers with a reservation id.
Check: Maya books R7 for 12–14 November → Accepted R101.
Proof: Maya books R7 12-14 Nov: Accepted R101

## R3 · No clashes
A room never has two Confirmed reservations for the same night. The check-out date must be after the check-in date.
Check: Omar asks for R7 13–15 → Unavailable. 15–15 → InvalidDates.

More examples:
- Maya has R7 for 12–14. Omar asks R7 13–15 → Unavailable (night of the 13th)
- Maya has R7 for 12–14. Nora asks R7 14–16 → Accepted (no shared night)
- Maya has R7 for 12–14. Omar asks R7 12–14 → Unavailable (nights of the 12th and 13th)
- R8 is booked for 20–22. A guest asks R8 22–24 → Accepted (no shared night)
- R8 is booked for 20–22. A guest asks R8 21–23 → Unavailable (night of the 21st)

Proof: Omar books R7 13-15 Nov: Unavailable

## R4 · Cancel
A reservation can be cancelled. It is kept as Cancelled and no longer occupies the room.
Check: Maya cancels R101 → R7 is free again for 12–14.
Proof: Maya cancels R101: True

## R5 · View
A reservation can be found by its id.
Check: R101 → Maya, R7, 12–14 November, Confirmed.
Proof: View R101: Maya, R7, Confirmed
