# The interleaving that double-books R7

## What I ran

`tools/race_http.py` bitta xona (R7) uchun, 2026-11-12 dan 2026-11-14 gacha, aynan bir paytda ikkita
`POST /reservations` yuboradi: biri Maya, biri Omar uchun. Ilova `HOTEL_SLOW_STEP=1` bilan ishga tushirilgan.

```
Two bookings for R7, 2026-11-12 to 2026-11-14, sent at the same moment.

Maya -> 201 Created   {"id":"R101","status":"Confirmed","notificationFailed":false}
Omar -> 201 Created   {"id":"R102","status":"Confirmed","notificationFailed":false}

Confirmed reservations for R7 on 12-14 Nov: 2
DOUBLE BOOKED: the room has two confirmed reservations for the same nights.
```

Ma'lumotlar bazasida:

```
id  | room |  check_in  | check_out  |  status   
------+------+------------+------------+-----------
 R101 | R7   | 2026-11-12 | 2026-11-14 | Confirmed
 R102 | R7   | 2026-11-12 | 2026-11-14 | Confirmed
(2 rows)
```

## The interleaving, statement by statement

| # | Maya's request | Omar's request | What the database holds |
|---|---|---|---|
| 1 | `BEGIN` | | no confirmed reservation for R7 |
| 2 | `SELECT count(*)` -> 0 | | unchanged |
| 3 | | `BEGIN` | unchanged |
| 4 | | `SELECT count(*)` -> 0 | unchanged: Maya has inserted nothing yet |
| 5 | `INSERT R101` | | R101 exists, uncommitted and invisible to Omar |
| 6 | | `INSERT R102` | both rows exist, each invisible to the other |
| 7 | `COMMIT` | | R101 is now visible to everyone |
| 8 | | `COMMIT` | R101 and R102 are both Confirmed for the same nights |

Ikkala so'rov ham "kesishma yo'q" deb o'qidi va o'qiganda ikkalasi ham haqiqatni aytgan edi. 2- va 5-qadamlar
orasidagi bo'shliq butun xatoning o'zi: tekshirish va saqlash ikkita alohida buyruq, va ular orasiga boshqa
tranzaksiya sig'adi.

## Which anomaly this is

Write skew. Har bir tranzaksiya qatorlar to'plamini o'qiydi (shu muddatga kesishuvchi Confirmed bronlar),
uning bo'shligini ko'radi va keyin **boshqa qator qo'shadi**. Yo'qotilgan yangilanish (lost update) yo'q,
chunki hech biri boshqasining qatorini ustidan yozmadi.

Repeatable Read buni to'xtatmaydi: u o'qilgan qator o'zgarmasligini kafolatlaydi, bu yerda esa hech bir
tranzaksiya o'qigan qator o'zgarmadi.

## The invariant this breaks

> A room never has two Confirmed reservations covering the same night.

## Why locking the reservation rows cannot fix it

Bronlarda `SELECT ... FOR UPDATE` yordam bermaydi, chunki 2-qadamda **qulflash uchun kesishuvchi bron yo'q**:
`FOR UPDATE` so'rov qaytargan qatorlarni qulflaydi, bu so'rov esa hech narsa qaytarmaydi. Hali mavjud bo'lmagan
qatorni qulflab bo'lmaydi. Shuning uchun 5-qadamda har doim mavjud bo'ladigan qo'riqchi qator qulflanadi.

## The four repairs, and what each one cost

| Repair | Did it stop the double booking? | What it cost, measured |
|---|---|---|
| In-process lock | With one instance, yes. With two, no. | Hech narsa, va hech narsaga arzimaydi: ikkita jarayon bo'lishi bilan qoida yana buziladi. Bitta nusxada `--race` "Only one guest has R7." dedi; ikki nusxada (5080 va 5081) bazada 2 ta Confirmed bron paydo bo'ldi. |
| `SELECT ... FOR UPDATE` on a guard row | Yes | Omar hech qachon ololmaydigan xona uchun **0.91 soniya** `FOR UPDATE` da kutdi. Bir xona uchun har bir bron oldidagisining ortida navbat kutadi, o'sha tranzaksiya davom etguncha. |
| Optimistic version checking | Yes | **Hech kim kutmadi.** Ikkala sessiya ham `version = 0` ni qulfsiz o'qidi; yutqazganning `UPDATE ... WHERE version = 0` buyrug'i 0 qatorga mos keldi, shuning uchun u rollback qildi va ishni ikkinchi marta bajardi. To'qnashuvlar kam bo'lganda arzon, ko'p bo'lganda isrof. |
| Exclusion constraint | Yes | Faqat bitta jadval ichiga sig'adigan qoidani qoplaydi; xato cheklov buzilishi sifatida keladi va ilova uni o'qiladigan 409 ga aylantirishi kerak; va allaqachon buzilgan qatorlar tozalanmaguncha yoqib bo'lmadi. |

O'rtadagi ikkita usul bir savolga pessimistik va optimistik javob: biri yutqazganni **kutdiradi**, ikkinchisi
yutqazganni **qayta bajartiradi**. Hech biri noto'g'ri emas. Qaysi biri yaxshiroq ekani ikki mehmon aynan bir
paytda bir xonani qanchalik tez-tez xohlashiga bog'liq.

### 5-qadam: FOR UPDATE, vaqt bo'yicha

```
 0.01s  Maya   BEGIN
 0.01s  Maya   SELECT ... FOR UPDATE returned, so Maya holds the lock on R7
 0.01s  Maya   overlap check sees 0
 0.12s  Omar   BEGIN
 0.12s  Omar   SELECT ... FOR UPDATE  ... waiting ...
 1.02s  Maya   INSERT R101
 1.02s  Maya   COMMIT, which releases the lock
 1.02s  Omar   ... the wait ends, Omar now holds the lock
 1.03s  Omar   overlap check sees 1
 1.03s  Omar   refuses: Unavailable

Omar waited 0.91 seconds for a room he was never going to get.
```

### 6-qadam: versiya tekshiruvi, vaqt bo'yicha

```
 0.01s  Maya   BEGIN
 0.01s  Maya   reads version = 0   (a plain SELECT: no lock, no wait)
 0.01s  Maya   overlap check sees 0
 0.11s  Omar   BEGIN
 0.12s  Omar   reads version = 0   (the same 0; Omar did not wait either)
 0.12s  Omar   overlap check sees 0
 0.12s  Omar   UPDATE ... WHERE version = 0 matched 1 row, so Omar owns the claim
 0.12s  Omar   INSERT R102
 0.12s  Omar   COMMIT
 1.02s  Maya   UPDATE ... WHERE version = 0 matched 0 rows, so somebody else booked first
 1.02s  Maya   ROLLBACK, then try again
 1.02s  Maya   reads version = 1
 1.02s  Maya   overlap check sees 1
 1.02s  Maya   refuses: Unavailable

Nobody waited for a lock. The request that lost did its work twice instead.
```

Qayta urinish hamma narsani qaytadan o'qishi kerak, shu jumladan kesishuv tekshiruvini: qaror endigina eskirgani
isbotlangan ma'lumotga asoslangan edi. Qayta urinish tsikli doim chegaraga ega bo'lishi kerak, aks holda band
daqiqa uzilishga aylanadi.

## What it took to turn the constraint on

Cheklovni oddiygina qo'shib bo'lmadi. Jadvalda 1-qadam yaratgan ikkita Confirmed bron bor edi va PostgreSQL
mavjud qatorlar buzadigan cheklovni yaratishni rad etadi:

```
ERROR:  could not create exclusion constraint "reservations_no_overlap"
DETAIL:  Key (room, daterange(check_in, check_out, '[)'::text))=(R7, [2026-11-12,2026-11-14)) conflicts with key (room, daterange(check_in, check_out, '[)'::text))=(R7, [2026-11-12,2026-11-14)).
```

Shuning uchun avval ikki bronning birini bekor qilishga to'g'ri keldi. Bu mashqning o'ziga xosligi emas: haqiqiy
ma'lumotlar bazasiga cheklov qo'shish doim shunday. Siz endi majburlamoqchi bo'lgan qoida majburlanmagan davr
mobaynida buzilib turgan va buzilgan qatorlar hamon shu yerda. Ularni topish va nima qilishni hal qilish ishning
bir qismi; haqiqiy mehmonxonada kimdir ikki mehmondan biriga qo'ng'iroq qilishi kerak bo'lardi.

## The repaired race and the direct INSERT

Ikki nusxada, cheklov bilan:

```
Two bookings for R7, 2026-11-12 to 2026-11-14, sent at the same moment.
Maya -> http://localhost:5080   Omar -> http://localhost:5081

Maya -> 201 Created   {"id":"R101","status":"Confirmed","notificationFailed":false}
Omar -> 409 Conflict  {"title":"Unavailable","status":409,"detail":"The room is booked for at least one night of this stay."}

Confirmed reservations for R7 on 12-14 Nov: 1
CORRECT: one booking was accepted and one was refused.
```

`psql` da to'g'ridan-to'g'ri INSERT (ilovasiz):

```
ERROR:  conflicting key value violates exclusion constraint "reservations_no_overlap"
DETAIL:  Key (room, daterange(check_in, check_out, '[)'::text))=(R7, [2026-11-13,2026-11-15)) conflicts with existing key (room, daterange(check_in, check_out, '[)'::text))=(R7, [2026-11-12,2026-11-14)).
```

## What I kept

Exclusion constraint, uning oldida oldindan tekshiruv bilan. Cheklov to'rttadan faqat bittasi, uni hech bir kod
yo'li unutib qoldira olmaydi: yangi endpoint, fon vazifasi, migratsiya skripti yoki `psql` ga INSERT yozayotgan
odam, hammasi unga urilib to'xtaydi. Oldindan tekshiruv qoladi, shunda oddiy holat ma'lumotlar bazasi xatosini
mehmonga tushuntirmasdan, toza `409 Unavailable` bilan javob beradi.
