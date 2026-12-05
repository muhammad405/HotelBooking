# ADR-003: Bron qoidasini ma'lumotlar bazasida himoya qilish

- Status: accepted
- Date: 2026-12-05
- Supersedes: nothing. Extends ADR-001 (the modular monolith) and ADR-002 (the cache).

## Context

Bron qoidasi: bitta xonada bir xil tunni qoplaydigan ikkita Confirmed bron hech qachon bo'lmaydi.
Hozirgacha bu qoida faqat `BookingService.reserve` ichida yashadi: u kesishmani tekshiradi, keyin
saqlaydi. Bir vaqtda bitta so'rov bo'lsa, qoida saqlanadi. Aynan bir paytda ikkita so'rov kelsa,
saqlanmaydi: ikkalasi "kesishma yo'q" deb o'qiydi, ikkalasi INSERT qiladi, ikkalasi COMMIT qiladi va
xona ikki marta bron qilinadi. `tools/race_http.py` buni har safar takrorlaydi, `Docs/interleaving.md`
da esa har bir buyruq bo'yicha izi bor.

Anomaliya write skew, shuning uchun Repeatable Read uni to'xtatmaydi, bronlarning o'zida
`SELECT ... FOR UPDATE` ham to'xtatmaydi: tekshirish paytida qulflash uchun kesishuvchi qator yo'q.

## Decision

Qoidani PostgreSQL da exclusion constraint bilan majburlash:

```sql
CREATE EXTENSION IF NOT EXISTS btree_gist;

ALTER TABLE reservations
    ADD CONSTRAINT reservations_no_overlap
    EXCLUDE USING gist (
        room WITH =,
        daterange(check_in, check_out, '[)') WITH &&
    ) WHERE (status = 'Confirmed');
```

`BookingService.reserve` dagi mavjud oldindan tekshiruv (pre-check) qoladi. U oddiy holatga o'qiladigan
`409 Unavailable` bilan javob beradi; qoidani haqiqiy qiladigan esa cheklov. Cheklov ishga tushganda
Reservations moduli buzilishni o'sha `409` ga aylantiradi, shuning uchun mehmon hech qachon
ma'lumotlar bazasi xatosini ko'rmaydi.

## Alternatives considered

**Jarayon ichidagi qulf (in-process lock).** Tekshirish-keyin-saqlash atrofida mutex. Bitta nusxada to'g'ri,
ikkita nusxada befoyda: ikkinchi jarayonning o'z mutexi bor va ular bir-birini kutmaydi. Biz aynan shu
tajribani 4-qadamda o'tkazdik va ikki marta bron qilish qaytganini ko'rdik. Rad etildi:
`Docs/capacity.md` nusxa qo'shish mumkinligini allaqachon hisobga oladi.

**Qo'riqchi qatorda `SELECT ... FOR UPDATE`.** `room_booking_guard` jadvalida har bir xona uchun bitta qator,
har bir bronning boshida qulflanadi. To'g'ri, va qoida cheklov uchun juda murakkab bo'lganda shu usulga
murojaat qilinadi. Bu yerda rad etildi: u bir xona uchun har bir bronni ketma-ketlashtiradi, qulfni
commit gacha ushlab turadi va har bir xona uchun (keyin qo'shiladigan xonalar uchun ham) qo'riqchi qator
abadiy bo'lishi kerak. O'lchov: Omar hech qachon ololmaydigan xona uchun 0.91 soniya kutdi.

**Optimistik versiya tekshiruvi.** `version` ustunli o'sha qo'riqchi qator, `WHERE` da eski versiya bilan
yangilanadi; moslik yo'q degani boshqa kishi oldinroq bron qilgan, demak qayta urinish kerak. To'g'ri,
va to'qnashuvlar kam bo'lganda qulfdan yaxshi. Bu yerda rad etildi: har bir yozish yo'lida ko'proq kod
kerak va qoida baribir uni eslab qolgan kod tomonidangina majburlanadi. O'lchov: hech kim kutmadi, lekin
yutqazgan so'rov ishini ikki marta bajardi.

**Serializable izolyatsiya.** To'g'ri va sxemani umuman o'zgartirmaydi. Hozircha rad etildi: ilovadagi
har bir tranzaksiya serializatsiya xatolarini qayta ishlashi va qayta urinishi kerak bo'lardi, bu bitta
qoida uchun juda katta o'zgarish. Agar ikkinchi write-skew qoidasi topilsa, qayta ko'rib chiqishga arziydi.

## Consequences

- Qoida endi reservation yozadigan har qanday kod yo'lida, shu jumladan `psql` sessiyasida va kelajakdagi
  endpoint yoki fon vazifasida ham to'g'ri.
- Bron endi cheklov buzilishi bilan muvaffaqiyatsiz bo'lishi mumkin; ilova uni ushlab `409` ga aylantirishi
  kerak. Bu moslashtirish test bilan qoplangan.
- Cheklov faqat `reservations` jadvali ichida yashaydigan qoidani qoplaydi. Jadvallarni kesib o'tadigan
  qoida rad etilgan muqobillardan birini talab qiladi.
- Bronni yozish endi GiST indeksini ham yangilaydi, shuning uchun yozish biroz qimmatroq. `Docs/capacity.md`
  dagi yuklamada (soniyasiga 3,33 qidiruv, bron bir necha soniyada bitta) bu muhim emas.
- `db/init.sql` ham, ishlab turgan ma'lumotlar bazasi ham o'zgartirilishi kerak, chunki `init.sql` faqat
  ma'lumotlar bazasi yaratilganda ishlaydi.
- Biror xonada allaqachon ikkita kesishuvchi Confirmed bron bo'lsa, cheklovni qo'shib bo'lmaydi. Uni yoqish
  qoidani allaqachon buzgan qatorlarni topish va tuzatishni talab qiladi: `ALTER TABLE` ishlashi uchun
  R102 ni bekor qilishimiz kerak bo'ldi. Jonli ma'lumotlarga har qanday kelajakdagi cheklov ham shu
  qadamni talab qiladi.

## When to revisit

- Cheklovni bitta jadvalga sig'dirib bo'lmaydigan ikkinchi qoidani himoya qilish kerak bo'lganda.
- Bronlar GiST indeksi yozuvlari o'lchovda ko'rinadigan darajada tez-tez bo'lib qolganda.
- Ilova reservation yozishni bir nechta servisdan boshlaganda: shunda cheklov optimizatsiya emas, qoidani
  ushlab turadigan yagona narsaga aylanadi.
