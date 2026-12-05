# Cache experiment: the free-room search

PostgreSQL is the source of truth. Redis keeps copies of search answers for 30 seconds.

## Measurements

12–14-noyabr uchun 1000 ta qidiruv, ketma-ket, o'lchov vositasi bilan.
Vaqtlar bitta noutbukdan olingan; sizniki boshqacha bo'ladi.

| Run | Searches | Database queries | Cache hits | Average | p95 |
|---|---|---|---|---|---|
| No cache | 1,000 | 2,000 | 0 | 3.9 ms | 5.8 ms |
| Cache-aside, TTL 30 s | 1,000 | 2 | 999 | 1.3 ms | 2.2 ms |

S1 p95 ≤ 1 soniya talab qiladi: keshsiz ishga tushirish (5.8 ms) uchun ha, kesh bilan (2.2 ms) uchun ha. Bu yerda ikkita xona va bitta foydalanuvchi bor.
Kesh 2,000 ta ma'lumotlar bazasi so'rovidan 1,998 tasini olib tashladi. 40 xonada u 40 000 dan 39 960 tasini olib tashlardi.

## Stale result (Step 5, before invalidation)

1. Bo'sh kesh. 12–14-noyabrni qidirish: R7 va R8 (topilmadi: javob 30 soniyaga saqlandi).
2. Maya R7 ni 12–14-noyabrga bron qiladi: 201 R101.
3. 30 soniya ichida yana qidirish: R7 va R8. ESKIRGAN: R7 band.
4. Omar R7 ni 13–15-noyabrga so'raydi: 409 Unavailable. Bron qilish keshni emas, PostgreSQL ni o'qiydi, shuning uchun bron qoidasi saqlanadi.

## After invalidation (Step 6)

Muvaffaqiyatli POST va DELETE availability:version ni oshiradi. O'sha to'rtta so'rov:

1. Bo'sh kesh. Qidirish: R7 va R8.
2. Maya R7 ni bron qiladi: 201 R101 (versiya oshdi).
3. Yana qidirish: faqat R8 (yangi kalit keshda topilmadi, PostgreSQL dan so'radi).
4. Omar R7 ni 13–15-noyabrga so'raydi: 409 Unavailable.

## Hot key and the next bottleneck (Step 7)

- Yangi yil: hamma 31-dekabr – 2-yanvarni qidiradi, shuning uchun deyarli har bir qidiruvga bitta kalit javob beradi (o'lchov: 999 ta topilish, 2 ta ma'lumotlar bazasi so'rovi, o'rtacha 2.8 ms, p95 5.0 ms).
- Qidiruvdan keyingi kalitlar: availability:v0:2026-12-31:2027-01-02.
- Bitta bron versiyani oshirgandan va yana qidirgandan keyin: availability:v0:2026-12-31:2027-01-02, availability:v1:2026-12-31:2027-01-02, availability:version. Eski kalit 30 soniya tugaganda o'zi yo'qoladi.
- Har bir bron versiyani oshiradi, shuning uchun band chegirmada har bir bron o'sha nusxani tashlab yuboradi va keyingi qidiruv PostgreSQL dan so'raydi.
- Qidiruvlar endi PostgreSQL ga emas, Redis ga yuk bo'ladi. PostgreSQL ga POST /reservations qoladi: har bir bronga 3 ta savol, ular aniq bo'lishi kerak. Keyingi tor joy shu: P09.
