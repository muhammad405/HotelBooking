# ADR-002: Bo'sh xonalar qidiruvini Redis da keshlash

Status: Accepted, 4 December 2026

## Context
Har bir qidiruv PostgreSQL dan har bir xona uchun bir martadan so'raydi: ikki xonada 1000 ta
qidiruvga 2000 ta so'rov, 40 xonada esa taxminiy cho'qqida soniyasiga 133 ta (Docs/capacity.md).
Qidiruv javobi faqat kimdir bron qilganda yoki bekor qilganda o'zgaradi. Bron qoidasi (S2)
hech qachon eski nusxaga bog'liq bo'lmasligi kerak.

## Decision
Faqat GET /rooms/availability uchun Redis da cache-aside. Kalit
availability:v{version}:{checkIn}:{checkOut}, qiymat bo'sh xona raqamlari, TTL 30 soniya.
Har bir muvaffaqiyatli bron yoki bekor qilish availability:version ni oshiradi.
POST va DELETE hech qachon keshni o'qimaydi: haqiqat manbai PostgreSQL.

## Alternatives considered
- Keshsiz: doim yangi va eng sodda, lekin har bir qidiruv har bir xona uchun bitta so'rovga tushadi.
- Faqat TTL: sodda, lekin qidiruv 30 soniyagacha band xonani ko'rsatishi mumkin.
- Faqat invalidatsiya: har bir o'zgarishdan keyin yangi, lekin bitta o'tkazib yuborilgan
  invalidatsiya noto'g'ri nusxani Redis qayta ishga tushguncha saqlab qoladi.

## Consequences
+ Bir xil yashash muddati uchun 1000 ta qidiruv 2000 ta o'rniga 2 ta ma'lumotlar bazasi
  so'roviga tushadi (Docs/cache-experiment.md).
+ Agar invalidatsiya bir marta o'tkazib yuborilsa, nusxa ko'pi bilan 30 soniya noto'g'ri bo'ladi.
- Har bir bron barcha keshlangan qidiruvlarni bo'shatadi: band chegirmalarda topilish ulushi tushadi.
- Redis yana bitta dastur. U ishlamay turganda qidiruvlar javob olmaydi, bron yoki bekor qilish esa
  saqlanadi, lekin xato bilan javob beradi, chunki versiyani oshirib bo'lmaydi.
  Hozircha PostgreSQL ga qaytish (fallback) yo'q.
- Bir paytdagi ikkita topilmaslik ikkalasi ham PostgreSQL dan so'raydi.

## Revisit when
Ilovani qidiruvlar emas, bronlar cheklay boshlasa (P09) yoki yuklama ostida o'lchangan topilish
ulushi (P23) Docs/cache-experiment.md dagidan ancha past bo'lsa.
