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
