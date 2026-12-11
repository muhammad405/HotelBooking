# P03 design notes

## Why design before code

Quyi darajadagi loyihalash dasturda qanday klasslar borligini (masalan Room, Reservation va BookingService), har bir klass qanday ma'lumot saqlashini va qanday metodlari borligini hamda qaysi klass qaysi birini chaqirishini hal qiladi. Masalan, bronni saqlashdan oldin BookingService bron omboridan so'raydi: bu tunlarda xona allaqachon bandmi? Men buni kod yozishdan oldin UML diagrammalari sifatida chizaman, shunda "bitta xona, bitta tun, ko'pi bilan bitta mehmon" qoidasi veb-sayt kodida ham, qabulxona kodida ham takrorlanmasdan, bir joyda yoziladi.

## Where the methods live

`Cancel()` Reservation klassida turadi, chunki bekor qilish faqat bronning o'z holatini Confirmed dan Cancelled ga o'zgartiradi, o'z holatini esa faqat bronning o'zi biladi va boshqaradi.

`HasOverlap()` ReservationStore klassida turadi, chunki faqat ombor barcha bronlarni ko'ra oladi, shuning uchun faqat u xona shu tunlarda band yoki band emasligini tekshira oladi.

## Prediction

Nora so'rovi (R7, 14–16-noyabr) uchun Accepted R102 natijasini kutaman. Mayaning 12–14 bronida 12- va 13-sana tunlari band, Nora esa 14-sanada keladi, shuning uchun ularda umumiy tun yo'q. R101 id si Mayada, demak keyingisi R102.

## The race

Taxmin: Maya va Omar R7 ni 12–14-noyabrga bir paytda bron qilganda, R7 da 2 ta Confirmed bron bo'ladi deb o'ylayman, chunki ikkala so'rov ham birortasi saqlashidan oldin tekshiradi.

Natija: dastur "Confirmed reservations for R7 on 12-14 Nov: 2" deb chiqardi, ya'ni taxminim to'g'ri chiqdi.

Nima sodir bo'ldi: ikkala so'rov ham xonani bo'sh deb ko'rdi va ikkalasi ham Accepted oldi, natijada bitta xona va bir xil tunlar uchun ikkita Confirmed bron paydo bo'ldi. Muammo `reserve()` ichidagi `has_overlap()` tekshiruvi bilan `save()` saqlash chaqiruvi orasida paydo bo'ladi.

# P04 design notes

## Refactoring

Refaktoringda kodning tuzilishi o'zgaradi (klasslar qayerda turishi, nimaga bog'liqligi, nomlari), lekin ilova qiladigan ishlarning hech biri o'zgarmasligi kerak.

Must stay the same:
- 2-qadamdagi 6 ta test har bir o'zgartirishdan keyin ham o'tadi.
- Namoyish P03 dagi o'sha to'qqizta qatorni chiqaradi.
- Poyga namoyishi hamon "Double booking!" ni ko'rsatadi, chunki refaktoring xatolarni tuzatmaydi.

## What our code breaks
- BookingService konstruktori aynan ReservationStore ni so'raydi (D: bog'liqliklar inversiyasi).
  P07 da ma'lumotlar bazasidan foydalanish uchun biz BookingService ni tahrirlashimiz kerak bo'lardi.
- BookingService konstruktori aynan EmailSender ni so'raydi (D va O: bog'liqliklar inversiyasi va ochiqlik/yopiqlik).
  Tasdiqlashni SMS orqali ham yuborish uchun biz ishlayotgan BookingService ni tahrirlashimiz kerak bo'lardi, uni yangi kod bilan kengaytirib bo'lmaydi.
- Testda xat yuborilishini muvaffaqiyatsiz qilishning imkoni yo'q (D). Xat yuborilmay qolsa ham bron saqlanishini isbotlay olmaymiz.
- Barcha klasslar bitta hotel_booking.py faylida turadi (S). Kodni topish qiyin va har bir o'zgarish shu bitta faylga tegadi.

## Proof

- Tests: 6 ta test o'tdi (6 ta yashil), hech bir test tanasi o'zgarmagan.
- Demo: namoyish P03 dagi o'sha to'qqizta qatorni aynan bir xil chiqardi.
- Race: poyga hamon ikki marta bron qildi (Confirmed reservations for R7 on 12-14 Nov: 2, "Double booking!"), chunki refaktoring xatti-harakatni emas, faqat tuzilmani o'zgartiradi. Xatoni P09 tuzatadi.

# P06 design notes

## Before

- Tests: 8 ta test o'tdi (8 ta yashil).
- Demo: namoyish P04 dagi o'sha to'qqizta qatorni chiqardi.
- Race: poyga hamon ikki marta bron qildi ("Double booking!").

## Modules

| Module | Public contract (boshqalar foydalanishi mumkin) | Internal code (faqat modulning o'zi, ulash kodi va testlar) |
|---|---|---|
| Rooms | Room, xonalar katalogi va'dasi | InMemoryRoomCatalog |
| Reservations | BookingService, BookingResult, Reservation, DateRange, Guest, ReservationStatus, ombor va'dasi | InMemoryReservationStore |
| Payments | PaymentStatus, to'lov servisi va'dasi | SimulatedPaymentService |
| Notifications | Confirmation, bildirishnoma yuboruvchi va'dasi | EmailNotificationSender, SmsNotificationSender |

## Architecture rules

- Reservations boshqa modullarning faqat ochiq kontraktlaridan foydalanadi: BookingService Notifications kontraktidan foydalanishi mumkin, email yuboruvchidan esa hech qachon.
- Rooms hech qanday boshqa modulga bog'liq emas: u bronlar, pul yoki xabarlar haqida hech narsa bilmaydi.
- Payments va Notifications Reservations ga bog'liq emas: strelkalar bir tomonga, Reservations dan tashqariga yo'naladi.

## After

- Tests: 8 ta test o'tdi (8 ta yashil), yana 3 ta arxitektura kontrakti saqlandi (jami 11 ta tekshiruv).
- Demo: namoyish P04 dagi o'sha to'qqizta qatorni chiqardi, "Before" bo'limidagi bilan bir xil.
- Race: poyga hamon ikki marta bron qildi ("Double booking!"), "Before" dagi bilan bir xil.

## Broken on purpose

Reservations qoidasi buzildi ("faqat ochiq kontraktlardan foydalanadi"): reservations/booking.py ga Notifications ning ichki EmailNotificationSender ini import qilish qatori qo'shilganda lint-imports "hotel_booking.reservations.booking -> hotel_booking.notifications.internal" deb xabar berdi (Contracts: 2 kept, 1 broken). Qatorni olib tashlagach hamma tekshiruv yana yashil bo'ldi.

## Activity traces

**Omar, R7, 13–15-noyabr** (Mayada R7 12–14 bor): birinchi romb: chiqish kuni joylashish kunidan keyinmi? Ha (15 > 13). Ikkinchi romb: biror Confirmed bron bilan umumiy tun bormi? Ha, 13-sana. So'rov "Unavailable · hech narsa saqlanmaydi" da tugaydi.

**Nora, R7, 14–16-noyabr** (Mayada R7 12–14 bor): birinchi romb: chiqish kuni joylashish kunidan keyinmi? Ha (16 > 14). Ikkinchi romb: biror Confirmed bron bilan umumiy tun bormi? Yo'q, Mayaning tunlari 12- va 13-sana, Noraniki 14- va 15-sana. So'rov davom etadi: bron Confirmed sifatida saqlanadi, tasdiqlash xati yuboriladi va so'rov "Accepted + bron id si" (R102) bilan tugaydi.

**Omar, R8, 15–15-noyabr:** birinchi romb: chiqish kuni joylashish kunidan keyinmi? Yo'q (15 > 15 emas). So'rov "InvalidDates · hech narsa saqlanmaydi" da tugaydi. Ikkinchi romb ko'rilmaydi.

# P07 design notes

## API decisions

- Bo'sh xonalar tartibi: xona raqamining matn tartibida keladi (R10 R7 dan oldin), "after" ham matnni solishtiradi.
- Mijoz qaysi kalitni solishtiradi: title ni. detail odamlar uchun gap va u o'zgarishi mumkin.
- Xona turi belgilangan ro'yxat emas: u rooms jadvalidagi katalog ma'lumoti (Standard, Deluxe), shuning uchun yangi tur API ni o'zgartirmaydi.

## API tests

- Search: GET /rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14 → 200 va R7 hamda R8 bilan aniq tana.
- Book: Maya uchun R7 ga 12–14-noyabrga POST → 201 R101; Omar uchun R7 ga 13–15-noyabrga POST → 409 Unavailable.
- Wrong dates: checkOut checkIn ga teng POST → 400 InvalidDates (application/problem+json).
- Cancel: Maya uchun POST, keyin ikki marta DELETE /reservations/R101 → 204, keyin 404 NotFound.

## After

- Tests: 15 ta tekshiruv yashil (12 ta test va 3 ta arxitektura kontrakti).
- API: yettita so'rovning hammasi kutilgan javobni berdi (Docs/api-check.md da ✓).
- Restart: Maya R7 ni qayta bron qildi (R102), ilova qayta ishga tushirilgandan keyin qidiruvda faqat R8 bo'sh; reservations jadvalida R101 Cancelled va R102 Confirmed.

# P08 design notes

## Cache rule

Bron qilish va bekor qilish hech qachon keshni o'qimaydi: ular doim PostgreSQL ni (haqiqat manbai) o'qiydi. Kesh faqat bo'sh xonalar qidiruvi uchun; muvaffaqiyatli bron yoki bekor qilish uni faqat eskirgan deb belgilaydi (availability:version ni oshiradi).

## After

- Tests: 17 ta tekshiruv yashil (14 ta test va 3 ta arxitektura kontrakti).
- Measurements: keshsiz 1000 ta qidiruv 2,000 ta so'rov (3.9 ms o'rtacha, p95 5.8 ms), kesh bilan 2 ta so'rov (1.3 ms o'rtacha, p95 2.2 ms).
- Stale result: invalidatsiyadan oldin Maya bronidan keyin qidiruv R7 ni hamon bo'sh ko'rsatdi, Omar esa 409 oldi; invalidatsiyadan keyin uchinchi javob faqat R8.

# P09 design notes

## After

- Tests: 19 ta tekshiruv yashil (16 ta test va 3 ta arxitektura kontrakti).
- Race: tuzatishdan oldin bir paytdagi ikkita bron R7 ni ikki marta band qildi (bazada 2 ta Confirmed); cheklovdan keyin bitta nusxada ham, ikki nusxada ham bittasi 201, bittasi 409, bazada 1 ta Confirmed.
- Direct INSERT: psql ga to'g'ridan-to'g'ri INSERT `reservations_no_overlap` cheklovi bilan rad etildi.

# P10 design notes

## Concurrency model choice

- Actor: har bir xonaga pochta qutisi bron qoidasini ham ketma-ketlashtirardi va uni ma'lumotlar bazasidan chiqarardi, ADR-003 esa aynan shunga qarshi qaror qilgan.
- Reactive pipeline: bizda faqat bitta bosqich bor, ko'p bosqichli back-pressure bizga kerak emas.
- Fork-join: email bronning qismi emas va uni hech kim kutmaydi, shuning uchun bo'lib-kutadigan shakl noto'g'ri.
- Structured concurrency: u so'rov egalik qiladigan ish uchun, email esa so'rovdan uzoqroq yashashi kerak.
- Software transactional memory: birlashtiradigan umumiy xotira holati yo'q, yagona umumiy narsa (navbat) allaqachon xavfsiz.
- Tanlangan: chegaralangan xotiradagi navbat va bitta ishchi, chunki bu fire-and-forget bitta bosqich uchun chegarasi bor eng sodda narsa.
- Hali qila olmaydigani: jarayon o'lsa (kill -9) navbatdagi vazifalar yo'qoladi va hech narsa buni yozmaydi; buni P17 dagi transactional outbox tuzatadi.

## After

- Tests: 22 ta tekshiruv yashil (19 ta test va 3 ta arxitektura kontrakti).
- Booking: bir soniyalik email bilan bitta bron 33 ms da javob berdi; navbatsiz 30 ta bron 30.6 soniya oldi.
- Queue: chegaralangan navbat 30 ta portlashda 19 ta emailni sanab rad etdi, hamma 30 ta bron muvaffaqiyatli; to'xtatishda navbat bo'shatildi.

# P11 design notes

- Step 1 test: bir xil `Idempotency-Key: k-7f3a` bilan Mayaning broni ikki marta yuboriladi, ikkala javob 201 va bir xil tana, hamda bazada aynan 1 ta bron bo'lishi kutiladi. P10 ilovasi sarlavhani e'tiborsiz qoldiradi, shuning uchun ikkinchi so'rov 409 Unavailable oladi: P09 qoidasi R7 ni Mayaning o'zi band qilganini ko'radi. AssertionError: 201 != 409
- Dublikat kalit xatosi (SQLSTATE 23505) endi "bu so'rov avval ko'rilgan" degani: bron qilinmaydi, kalit ostida saqlangan bron o'qiladi va aynan o'sha javob 201 bilan qaytariladi (xesh mos kelmasa 422 IdempotencyKeyReused).

## After

- Tests: 26 ta tekshiruv yashil (23 ta test va 3 ta arxitektura kontrakti).
- Retry: bir xil kalitli ikkinchi so'rov bayt-bayt bir xil 201 oldi, bazada 1 ta bron; boshqa xona bilan o'sha kalit 422 oldi; ikki xil kalit ikki bron yaratdi; sarlavhasiz so'rov P10 dagidek ishladi.
- Concurrent: bir paytdagi ikki bir xil so'rovdan ikkinchisi birinchisini 0.7 s kutdi va o'sha javobni oldi; bazada 1 ta bron va 1 ta kalit.

# P12 design notes

## Asynchronous replication and stale reads

Reads are routed to the PostgreSQL replica, while writes remain on the primary database. The GET /reservations/{id} endpoint returns the database source in the Hotel-Read-From response header.

## Stale-read demonstration

Omar's reservation R102 (room R8, 2026-11-15 to 2026-11-16) was successfully created on the primary and returned 201 Created.

While WAL replay was paused on the replica, GET /reservations/R102 returned 404 NotFound with Hotel-Read-From: replica. The booking existed on the primary but had not yet been replayed on the replica.

After WAL replay resumed, the same GET request returned 200 OK with the reservation details and Hotel-Read-From: replica.

This demonstrates a stale read caused by asynchronous replication. The 404 did not mean the booking was missing from the primary; it meant the replica was temporarily behind.

## Step 3 test status

The read-back test passed. The test that expects a guest to see their own booking while the replica is behind still fails with 404. This is intentional at this stage and will be addressed by the Read Your Writes behavior in Step 4.

# P12 Step 4 design notes

## Read Your Writes

After a successful booking (201) or cancellation (204), the API sets the
`hotel-wrote-at` cookie. Its value is the write timestamp in Unix milliseconds.
The cookie uses Path=/, HttpOnly, SameSite=Lax, and a Max-Age controlled by
`HOTEL_READ_YOUR_WRITES_SECONDS` (default 5 seconds).

For the lifetime of that window, requests carrying a valid cookie are routed
to the primary database. Other reads use the asynchronous replica. If the
replica is unavailable, reads fall back to the primary. Booking and cancellation
transactions always use the primary.

The availability search checks Redis first. A cache hit is returned directly
without a `Hotel-Read-From` header. On a cache miss, the database read is routed
according to the Read Your Writes decision and the response identifies its
source with `Hotel-Read-From: primary` or `Hotel-Read-From: replica`.

The cookie is only set after a successful write. Failed booking or cancellation
requests do not create a Read Your Writes cookie.

## Step 4 test status

All 27 unit and API tests pass, including a guest reading their own booking
while the replica is behind, another guest receiving a replica read, and the
five-second routing window expiring.

# P12c design notes
If the hotel kept its own money, I would move "a booking and its deposit" inside one database: one transaction, no Pending state, no stuck run and no refund to chase.
