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
