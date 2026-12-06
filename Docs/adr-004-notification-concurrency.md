# ADR-004: Tasdiqlash emaillarini chegaralangan navbatdan yuborish

- Status: accepted
- Date: 2026-12-05
- Supersedes: nothing. Extends ADR-003 (the booking rule in the database).

## Context

Tasdiqlash emailini bron so'rovi ichida yuborish 4 ms lik bronni to'liq bir soniyaga aylantirdi
(`Docs/queue-trace.md`: 30 ta bron 30.6 soniya oldi). Mehmon bekorga pochta serverini kutadi: xona
reservation commit bo'lgan zahoti allaqachon uniki va email unga 201 javobi aytgan narsani takrorlaydi.

Uni so'rovdan chiqarish uchun uni qayerga qo'yish kerak, birinchi javob esa cheksiz navbat: u sekin so'rovni
cheksiz xotira oqishiga almashtiradi. 30 ta bronlik portlash xotirada 29 ta vazifa qoldirdi; 30 000
ta bo'lsa 30 000 ta qolardi va jarayon bronlarni ham o'zi bilan olib o'lardi.

## Decision

Tasdiqlashlarni fon ishchisi bo'shatadigan **chegaralangan xotiradagi navbatdan** yuborish.

- Navbat 10 ta vazifani sig'diradi va 1 ta ishchi bor (`HOTEL_QUEUE_CAPACITY`, `HOTEL_WORKERS`).
- Navbat to'lganda vazifa **rad etiladi va sanaladi**, kutilmaydi. Bron baribir muvaffaqiyatli: tasdiqlash bron emas.
- `GET /stats` da to'rtta hisoblagich: accepted, rejected, completed va queued; hech narsa havoda bo'lmaganda
  `accepted = completed + queued`.
- Ilovani to'xtatish ishchi to'xtashidan oldin navbatni bo'shatadi.

Konkurentlik modeli: **bitta chegaralangan navbat va ishchi**, chegarasi bor eng sodda narsa. Quyidagi
muqobillarning hammasi o'rinli va hammasi kattaroq.

## Alternatives considered

**Navbatsiz, so'rov ichida yuborish.** Eng sodda va o'lchov allaqachon rad etdi: har bir mehmon pochta serveri uchun
bir soniya kutadi, pochta serveri o'chsa bron ham o'chadi.

**Cheksiz navbat.** Bir qator qisqaroq, lekin "iste'molchi ishlab chiqaruvchidan yetarlicha uzoq sekinroq bo'lsa nima
bo'ladi" degan savolga javobi yo'q. Javob doim bir xil: jarayon o'lguncha xotira o'sadi (o'lchov: 29 ta
vazifa xotirada). Rad etildi: chegarasiz navbatda chegara tasodifan tanlangan mashinaning o'zi bo'ladi.

**Har bir xona uchun aktor.** Har bir xonaga bitta pochta qutisi, xabarlar birma-bir. U bron qoidasini ham bepul
berardi, chunki xonaning bronlari ketma-ketlashadi. Rad etildi: u bron qoidasini ma'lumotlar bazasidan chiqaradi, ADR-003
esa aynan shunga qarshi qaror qildi, va u email yuborishga kerakdan ancha katta o'zgarish.

**Reaktiv pipeline.** Back-pressure protokolga o'rnatilgan va ko'p bosqichda yaxshi birlashadi. Hozircha rad etildi:
bizda bitta bosqich bor, kutubxona va operatorlar bitta email uchun juda katta yuk.

**Fork-join / parallel oqimlar.** Noto'g'ri shakl. Fork-join bitta ishni mustaqil qismlarga bo'lib, hammasini kutadi; email
yuborish bronning qismi emas va uni hech kim kutmaydi.

**Structured concurrency.** So'rov egalik qiladigan ish uchun to'g'ri standart, chunki vazifa uni boshlagan doiradan
uzoqroq yashay olmaydi. Aynan shuning uchun bu yerga to'g'ri kelmaydi: email so'rovdan uzoqroq yashashi kerak.

**Software transactional memory.** Boshqa muammoni hal qiladi: qulfsiz xotiradagi holat o'zgarishlarini birlashtirish.
Bu yerda birlashtiradigan umumiy holat yo'q; yagona umumiy narsa navbat va u allaqachon xavfsiz.

## Consequences

- Bron endi millisekundlarda javob beradi (33 ms o'lchandi) va pochta serveri ishlab turishiga bog'liq emas.
- Portlashda ba'zi mehmonlar xona oladi, email esa yo'q (19 ta rad etildi). Bu endi sanalgan, ko'rinadigan son
  (`notificationsRejected`), jim kechikish emas.
- Hisoblagichlar monitoring. Oddiy ishlashda noldan yuqori `rejected` chegara yoki ishchilar soni noto'g'ri ekanini bildiradi.
- Navbat xotirada. Oddiy to'xtatish uni bo'shatadi; `kill -9` uni yo'qotadi va nima yo'qolgani hech qayerda yozilmaydi.
- Bron va tasdiqlash endi mustaqil muvaffaqiyatli bo'ladi yoki muvaffaqiyatsiz bo'ladi: birinchi oqibatni mumkin qiladigan
  va to'rtinchisini chidasa bo'ladigan qiladigan shu.

## When to revisit

- Yo'qolgan tasdiqlash endi qabul qilib bo'lmaydigan bo'lganda. Bu transactional outbox, uni P17 quradi.
- `notificationsRejected` muntazam noldan yuqori bo'lganda: chegara, ishchilar soni yoki yuboruvchi noto'g'ri, hisoblagich qaysi ekanini aytadi.
- Ikkinchi turdagi fon vazifasi paydo bo'lganda: qo'lda yozilgan ishchilari bor ikkita navbat, haqiqiy vazifa bajaruvchi o'zinikini saqlashdan arzonroq bo'ladigan nuqta.
