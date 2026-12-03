# P03 design notes

## Why design before code

Low-level design decides which classes the app has (for example Room,
Reservation and BookingService), what data each class stores and what
operations it has, and which class calls which. For example, before saving a
reservation, BookingService asks the reservation store whether the room is
already taken on those nights. I draw this as UML diagrams before coding, so a
rule like "one room, one night, at most one guest" is written in one place
instead of being repeated in the website code and the front-desk code.

## Where the methods live

`Cancel()` lives in Reservation, because cancelling only changes the
reservation's own status from Confirmed to Cancelled, and only the reservation
knows and owns its status.

`HasOverlap()` lives in ReservationStore, because only the store can see all
the reservations, so only it can check whether a room is already taken on
those nights.

## Prediction

I expect Nora's request (R7, 14-16 Nov) to be **Accepted R102**. Maya's stay
12-14 covers the nights of the 12th and 13th, Nora arrives on the 14th, so
they share no night. R101 is already Maya's, so the next id is R102.

## The race

Prediction: when Maya and Omar book R7 for 12-14 Nov at the same moment, I
expect R7 to end up with 2 Confirmed reservations, because both requests will
check before either one saves.

Result: the program printed "Confirmed reservations for R7 on 12-14 Nov: 2",
which matches my prediction.

Maya and Omar both asked for R7 for 12-14 Nov at the same moment, and both got
Accepted (R101 and R102), so R7 had 2 Confirmed reservations for the same
nights. This broke the rule "one room, one night, at most one guest".

The cause is in BookingService.reserve(): it first checks the store with
has_overlap() and only later saves with save(). When the second request checks
before the first one has saved, both see the room as free. Each step is correct
on its own, but "check, then save" is not one indivisible step.

A real fix (planned for later practices) must make the check and the save
happen together, so only one request can do them at a time.

# P04 design notes

## Refactoring

Refaktoringda kodning tuzilishi o'zgaradi (klasslar qayerda turishi, nimaga bog'liqligi, nomlari), lekin ilova qiladigan ishlarning hech biri o'zgarmasligi kerak.

Must stay the same:
- 2-qadamdagi 6 ta test har bir o'zgartirishdan keyin ham o'tadi.
- Namoyish P03 dagi o'sha to'qqizta qatorni chiqaradi.
- Poyga namoyishi hamon "Double booking!" ni ko'rsatadi, chunki refaktoring xatolarni tuzatmaydi.
