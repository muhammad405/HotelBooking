# Hotel contexts

## Words

| Word | Meaning here | Name in our code |
|---|---|---|
| Stay | Joylashishdan chiqishgacha, yarim ochiq: 12–14-noyabr = 12- va 13-sana tunlari | DateRange |
| Reservation | Mehmon + xona + yashash muddati + holat, id bilan, masalan R101 | Reservation |
| Confirmed | Xona shu mehmonga shu tunlar uchun va'da qilingan | ReservationStatus.CONFIRMED |
| Guest | Xonani bron qiladigan yoki unda yashaydigan odam (ismi va emaili bor) | Guest |
| Room | Mehmonxonadagi bitta xona, masalan R7 | Room (number, type) |
| Room type | Xonaning turi: Standard (R7) yoki Deluxe (R8) | Room.type |
| Nightly price | Xonaning bir tunlik narxi; Deluxe odatda qimmatroq | not in code yet |
| Out of service | Xona ta'mir uchun vaqtincha ishlamaydi, masalan R8 kelasi hafta | not in code yet |
| Cancelled | Bron bekor qilingan, u endi xonani band qilmaydi (lekin saqlanib turadi) | ReservationStatus.CANCELLED |
| Book | Mehmon uchun bo'sh xonani bron qilish va id qaytarish | BookingService.reserve(guest, room, stay) |
| Cancel | Mavjud bronni uning id si bo'yicha bekor qilish | BookingService.cancel(reservation_id) |
| Free rooms | Berilgan tunlarda hech kimga va'da qilinmagan xonalar | BookingService.find_free_rooms(stay) |
| Deposit | Bronlashda olinadigan oldindan to'lov: yashash narxining 30% | not in code yet |
| Paid | Oldindan to'lov muvaffaqiyatli olingan | not in code yet |
| Declined | To'lov rad etilgan, masalan karta qabul qilinmadi | not in code yet |
| Confirmation message | Bron qabul qilingandan keyin mehmonga yuboriladigan xabar | NotificationSender.send_confirmation(reservation) |
| Sent | Tasdiqlash xabari mehmonga muvaffaqiyatli jo'natilgan | not in code yet |
| Failed | Tasdiqlash xabarini jo'natib bo'lmadi (masalan, pochta serveri ishlamadi) | not in code yet |

## Rooms

Job: mehmonxona qaysi xonalarni sotishini biladi.

| Word | Meaning here |
|---|---|
| Room | Mehmonxonadagi bitta xona, masalan R7 |
| Room type | Xonaning turi: Standard (R7) yoki Deluxe (R8) |
| Nightly price | Xonaning bir tunlik narxi; Deluxe odatda qimmatroq |
| Out of service | Xona ta'mir uchun vaqtincha ishlamaydi, masalan R8 kelasi hafta |

Rules this context owns:
- Ishlamayotgan xona mehmonlarga taklif qilinmaydi.
- Bir kecha narxi xona turiga bog'liq (Deluxe Standard dan qimmatroq).

Needs from other contexts: nothing.
Tells other contexts: nothing (u faqat Reservations ning savoliga javob beradi: qanday xonalar bor).

## Reservations

Job: mehmon qaysidir tunlarga xona oladimi-yo'qmi, hal qiladi va har bir bronni saqlaydi.

| Word | Meaning here |
|---|---|
| Stay | Joylashishdan chiqishgacha, yarim ochiq: 12–14-noyabr = 12- va 13-sana tunlari |
| Reservation | Mehmon + xona raqami + yashash muddati + holat, id bilan, masalan R101 |
| Confirmed | Xona shu mehmonga shu tunlar uchun va'da qilingan |
| Cancelled | Va'da qaytarib olingan; tunlar yana bo'sh |
| Guest | Xonani bron qiladigan yoki unda yashaydigan odam (ismi va emaili bor) |
| Book | Mehmon uchun bo'sh xonani bron qilish va id qaytarish |
| Cancel | Mavjud bronni uning id si bo'yicha bekor qilish |
| Free rooms | Berilgan tunlarda hech kimga va'da qilinmagan xonalar |

Rules this context owns:
- Bitta xonada umumiy tunga ega ikkita Confirmed bron hech qachon bo'lmaydi.
- Chiqish kuni joylashish kunidan keyin bo'lishi kerak.
- Bronni bekor qilish uning tunlarini yangi bronlar uchun bo'shatadi.

Needs from other contexts: xonalar ro'yxati (Rooms); oldindan to'lov olish (Payments, P17 dan boshlab).
Tells other contexts: ReservationConfirmed (Notifications).

## Payments

Job: oldindan to'lovlarni qabul qiladi va ular to'langanmi-yo'qmi, qayd etadi.

| Word | Meaning here |
|---|---|
| Deposit | Bronlashda olinadigan oldindan to'lov: yashash narxining 30% |
| Paid | Oldindan to'lov muvaffaqiyatli olingan |
| Declined | To'lov rad etilgan, masalan karta qabul qilinmadi |

Rules this context owns:
- Oldindan to'lov yashash muddati narxining 30% ini tashkil qiladi.
- Faqat Paid holatidagi oldindan to'lovni qaytarish mumkin.

Needs from other contexts: nothing (Reservations unga bron id si va summani yuboradi).
Tells other contexts: nothing (u faqat Paid yoki Declined deb javob beradi).

## Notifications

Job: mehmonlarga nima sodir bo'lganini email yoki SMS orqali xabar qiladi.

| Word | Meaning here |
|---|---|
| Confirmation message | Bron qabul qilingandan keyin mehmonga yuboriladigan xabar |
| Sent | Tasdiqlash xabari mehmonga muvaffaqiyatli jo'natilgan |
| Failed | Tasdiqlash xabarini jo'natib bo'lmadi (masalan, pochta serveri ishlamadi) |

Rules this context owns:
- Yuborilmagan xabar Failed sifatida qayd etiladi va bronni hech qachon o'zgartirmaydi.

Needs from other contexts: nothing (u faqat ReservationConfirmed hodisasini qabul qiladi).
Tells other contexts: nothing.

## Same word, different meaning

| Word | Rooms | Reservations | Payments | Notifications |
|---|---|---|---|---|
| Status | In service / out of service | Confirmed / Cancelled | Paid / Declined | Sent / Failed |
| Room | R8: Deluxe, bir kecha narxi, ishlamayapti | Brondagi R8 raqamining o'zi | Ishlatilmaydi | Xabardagi matn: "Room R8" |
| Cancel | Xonani sotuvdan olish | Bronni qaytarib olish | Oldindan to'lovni qaytarish | Ishlatilmaydi |

Agar Notifications bron holatini Failed ga o'zgartira olsa, yuborilmagan bitta SMS Confirmed ni Failed bilan almashtirib qo'yardi va Maya R7 xonasini yo'qotardi, ya'ni R6 qoidasi (xabar yuborilmasa ham bron saqlanadi) buzilardi.

## Rule owners

| Card | Rule | Owner | Why this owner |
|---|---|---|---|
| 1 | Bitta xonada umumiy tunga ega ikkita Confirmed bron hech qachon bo'lmaydi. | Reservations | U xonaning barcha bronlarini saqlaydi, shuning uchun hammasini birga tekshira oladi. |
| 2 | Chiqish kuni joylashish kunidan keyin bo'lishi kerak. | Reservations | Yashash muddati (Stay) bronning o'z ma'lumoti, uni faqat Reservations saqlaydi. |
| 3 | Bronni bekor qilish uning tunlarini yangi bronlar uchun bo'shatadi. | Reservations | Bekor qilish bronning holatini o'zgartiradi, holatni esa Reservations saqlaydi. |
| 4 | Ishlamayotgan xona mehmonlarga taklif qilinmaydi. | Rooms | Xona ishlayotgani yoki ishlamayotganini faqat Rooms biladi. |
| 5 | Bir kecha narxi xona turiga bog'liq (Deluxe Standard dan qimmatroq). | Rooms | Xonaning turi va narxi Rooms da saqlanadi. |
| 6 | Oldindan to'lov yashash muddati narxining 30% ini tashkil qiladi. | Payments | Pul qoidalari Payments ga tegishli; u Rooms dan bir kecha narxini so'raydi. |
| 7 | Faqat Paid holatidagi oldindan to'lovni qaytarish mumkin. | Payments | To'lovning holati (Paid yoki Declined) faqat Payments da saqlanadi. |
| 8 | Yuborilmagan xabar Failed sifatida qayd etiladi va bronni hech qachon o'zgartirmaydi. | Notifications | Xabarning holati (Sent yoki Failed) Notifications da, bron esa unga tegishli emas. |

## Between contexts

### Reservations → Rooms: which rooms exist? (question)

Sent when: Reservations bo'sh xonalarni qidirayotganda yoki bron qilishdan oldin xona mavjudligini tekshirayotganda.

What Reservations sends: savol, qo'shimcha maydonlarsiz: qanday xonalar bor?

The answer and its fields:
- roomNumber: R7
- roomType: Standard

(R8 uchun: roomNumber R8, roomType Deluxe.)

Never crosses: Rooms ning narxlari va "ishlamayapti" belgisi Reservations ning bronlari ro'yxatiga o'tmaydi; Rooms hech qachon bronlarni o'qimaydi.

### Reservations → Payments: take a deposit (question, from P17)

Sent when: bron qabul qilinayotganda, P17 dan boshlab.

What Reservations sends:
- reservationId: R101
- amount: yashash narxining 30% (masalan, 2 tun uchun hisoblangan summa)

The answer and its fields:
- reservationId: R101
- result: Paid yoki Declined

Never crosses: Reservations ning bronlar ro'yxati. Payments hech qachon bronni o'qimaydi yoki o'zgartirmaydi.

### Reservations → Notifications: ReservationConfirmed (event)

Sent when: bron Confirmed sifatida saqlanganda.

Fields:
- reservationId: R101
- guestEmail: maya@example.com
- roomNumber: R7
- checkIn: 2026-11-12
- checkOut: 2026-11-14

Reservations javobni kutmaydi. Yuborilmagan xabar R101 ni hech qachon o'zgartirmaydi (R6 qoidasi).

Never crosses: Reservations ning bronlar ro'yxati. Notifications uni hech qachon o'qimaydi.
