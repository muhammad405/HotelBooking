# ADR-005: bronni xavfsiz qayta yuborish mumkin

## Status
Accepted (P11)

## Context
Javob olmagan mijoz o'z broni qilinganmi-yo'qmi bilmaydi. L06 uchta holatni ko'rsatdi, ularni mijoz bir-biridan
ajrata olmaydi: so'rov yo'qolgan, server COMMIT dan oldin qulagan yoki bron commit bo'lgan-u javob yo'qolgan.
Faqat uchinchisida bron qoladi va mijozga mavjud hech narsa qaysi biri bo'lganini aytmaydi. Ko'r-ko'rona qayta
yuborish ikki holatda to'g'ri, bir holatda noto'g'ri: uchinchisida P09 ning exclusion constraint i qayta urinishni
409 bilan rad etadi, chunki xona allaqachon band, o'sha mehmon tomonidan. Unga xona band deyiladi, mehmonxona esa
uni u uchun ushlab turibdi.

## Decision
Mijoz `POST /reservations` bilan `Idempotency-Key` sarlavhasini yuborishi mumkin. Kalit mehmonning bron qilish
niyatini bildiradi, mijoz uni mehmon "Bron qilish" tugmasini bosganda bir marta yaratadi va shu bronning har bir
urinishida o'zgartirmasdan yuboradi.

Server kalitni egallaydi va bronni BITTA tranzaksiyada qiladi. Kalit `idempotency_keys` ning birlamchi kaliti,
shuning uchun takror shu yerda to'qnashadi.

To'qnashuvda server so'rovning saqlangan xeshini solishtiradi:
  - xesh mos keladi   -> 201 bilan allaqachon qilingan bronni qaytaradi
  - xesh farq qiladi  -> 422: kalit boshqa so'rov uchun qayta ishlatilgan

Bir xil kalitli ikkita so'rov aynan bir paytda kelsa, ikkalasi ham bron qila olmaydi: ikkinchisining kalit INSERT i
birinchi tranzaksiyani kutadi, keyin kalit band ekanini topadi va oddiy qayta urinishdek javob beradi.

Takror kalit ostida saqlangan bron id si va muvaffaqiyatli bron holati bilan javob beradi. U birinchi javobni
saqlashdan bayt-bayt qayta o'ynamaydi: agar bron oraliqda bekor qilingan bo'lsa, takror hamon Confirmed deydi,
joriy holatni mijoz GET yoki DELETE orqali bilib oladi.

Mijozlar 100 ms dan boshlab eksponensial backoff bilan, 3200 ms gacha ikki baravar oshirib, to'liq jitter bilan
qayta urinadi va chaqiruvchining deadline ida to'xtaydi (`hotel_booking/api_retry.py`).

## Consequences
Yo'qolgan javobdan keyingi qayta urinishga birinchi urinish qilgan bron bilan javob beriladi, shuning uchun mehmonga
o'z xonasi band deyilmaydi va mijoz birinchi urinishga nima bo'lganini aniqlashi shart emas.

Buning narxi: jadval, har bir bron urinishiga bitta qator va tozalash vazifasi: kalitlar 24 soatdan keyin o'chiriladi
(bu mijoz qayta urinadigan har qanday vaqtdan ancha uzun qilib tanlangan). Juda erta o'chirilgan kalit qayta urinishni
yana yangi bronga aylantiradi.

Kafolat faqat bitta ma'lumotlar bazasi ichidagi ishni qoplaydi. Agar keyingi qadam to'lov provayderini chaqirsa, ikkalasini
qamrab oladigan tranzaksiya yo'q va urinish chaqiruvdan oldin yozilishi, keyin tugagan deb belgilanishi kerak bo'ladi.

U P09 dagi exclusion constraint ni almashtirmaydi. Constraint bitta xonani bir xil tunlarga ikki marta bron qilishni
to'xtatadi; bu esa takrorlangan so'rov birinchisi olgan javobni olishini ta'minlaydi. Ikkalasi ham kerak va hech biri
boshqasining ishini qilmaydi.

## Rejected
Mos bron allaqachon bormi deb tekshirish: tekshiruv hozirgina muvaffaqiyatsiz bo'lgan o'sha tarmoq orqali boradi, va
mehmon haqiqatan ikkita bron xohlashi mumkin bo'lganda "shunday bron" aniq belgilanmagan.

Qayta urinishdan oldin mijozdan so'ratish: so'rashga hech kim yo'q, bu aynan muammoni boshlagan vaziyat.
