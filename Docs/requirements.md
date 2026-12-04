# Requirements: hotel booking app, version 1

## R1 · Search
Mehmon yoki administrator berilgan sanalarda bo'sh bo'lgan xonalar ro'yxatini ko'ra oladi.
Check: bo'sh mehmonxona, 12–14-noyabr → R7, R8.
Proof: Free rooms 12-14 Nov: R7, R8

## R2 · Book
Mehmon yoki administrator bo'sh xonani bron qila oladi. Ilova bron id si bilan javob beradi.
Check: Maya R7 ni 12–14-noyabrga bron qiladi → Accepted R101.
Proof: Maya books R7 12-14 Nov: Accepted R101

## R3 · No clashes
Bitta xonada bitta tunga hech qachon ikkita Confirmed bron bo'lmaydi. Chiqish kuni joylashish kunidan keyin bo'lishi kerak.
Check: Omar R7 ni 13–15 ga so'raydi → Unavailable. 15–15 → InvalidDates.

More examples:
- Maya R7 ni 12–14 ga bron qilgan. Omar R7 ni 13–15 ga so'raydi → Unavailable (13-sana tuni)
- Maya R7 ni 12–14 ga bron qilgan. Nora R7 ni 14–16 ga so'raydi → Accepted (umumiy tun yo'q)
- Maya R7 ni 12–14 ga bron qilgan. Omar R7 ni 12–14 ga so'raydi → Unavailable (12- va 13-sana tunlari)
- R8 20–22 ga bron qilingan. Nora R8 ni 18–20 ga so'raydi → Accepted (umumiy tun yo'q: Nora 20-sanada chiqib ketadi)
- R8 20–22 ga bron qilingan. Omar R8 ni 19–21 ga so'raydi → Unavailable (20-sana tuni)

Proof: Omar books R7 13-15 Nov: Unavailable

## R4 · Cancel
Bronni bekor qilish mumkin. U Cancelled sifatida saqlanadi va endi xonani band qilmaydi.
Check: Maya R101 ni bekor qiladi → R7 12–14 uchun yana bo'sh.
Proof: Maya cancels R101: True

## R5 · View
Bronni uning id si orqali topish mumkin.
Check: R101 → Maya, R7, 12–14-noyabr, Confirmed.
Proof: View R101: Maya, R7, Confirmed

## R6 · Failed message
Agar tasdiqlash xabarini yuborib bo'lmasa, bron saqlangan va Accepted holatida qoladi, xabar yuborilmagani esa bildiriladi.
Check: pochta serveri ishlamayotganda Maya R7 ni 12–14-noyabrga bron qiladi → Accepted R101, bron saqlanadi va xabar yuborilmagani bildiriladi.
