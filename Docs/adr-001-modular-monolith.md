# ADR-001: Mehmonxona bron qilish ilovasini modulli monolit sifatida boshlash

Status: Accepted, 4 December 2026

## Context
Butun ilovani bitta kichik jamoa quradi va chiqaradi. Mehmonxonada to'rtta biznes
sohasi bor: Rooms, Reservations, Payments va Notifications. Eng muhim ssenariylar:
S2 (ikki marta bron qilish yo'q) va S3 (xabar yuborilmasa ham bron saqlanadi).
Hozircha hech narsani alohida chiqarish yoki alohida masshtablash kerak emas.

## Decision
To'rtta modulli bitta ilova. Har bir modulda ochiq kontrakt va ichki kod bor.
Bron qilish qoidasiga Reservations egalik qiladi. Arxitektura testlari modullarning
bir-birining ichki kodidan foydalanishiga yo'l qo'ymaydi.

## Alternatives considered
Payments va Notifications uchun alohida servislar: mustaqil chiqarish va
masshtablash, lekin tarmoq xatolari, qayta urinishlar, ko'proq joylashtirish va
ko'proq monitoring.

## Consequences
+ Bitta yig'ish, bitta joylashtirish, mahalliy metod chaqiruvlari; S2 bir joyda tekshiriladi.
- Hamma modullar birga chiqariladi.
- Chegaralar faqat arxitektura testlari ishlab turgandagina saqlanadi (P06, va P25 dan boshlab CI da).

## Revisit when
Biror modulga o'zining chiqarish jadvali yoki o'zining masshtablashi kerak bo'lsa,
taxmin bilan emas, o'lchab ko'rib (L07/P13 buni haqiqiy sabablar bilan hal qiladi).
