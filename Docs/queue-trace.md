# The confirmation email, taken out of the request

## What the email was costing the guest

Email so'rov ichida yuboriladi (HOTEL_EMAIL_SECONDS=1), 30 ta bron ketma-ket:

```
Sending 30 bookings, one after another...

Accepted: 30
Rejected: 0
Slowest booking: 1.05 s
Total: 30.6 s

GET /stats
{"searches":0,"databaseQueries":90,"cacheHits":0,"cacheMisses":0}
```

Har bir mehmon allaqachon o'ziniki bo'lgan xona uchun to'liq bir soniya kutdi. Bronning o'zi bir millisekunddan
kamroq oldi, qolgani so'rov ichida yuborilgan tasdiqlash emaili edi. Atigi taxminan o'ttiz millisekundlik ish
uchun 30.6 soniya ketdi.

## With a queue in front of the sender

O'sha bir soniyalik yuboruvchi, o'sha bron, lekin email endi navbatga qo'yiladi va fon ishchisi yuboradi:

```
POST /reservations -> 201 in 33 ms
GET /stats {"notificationsAccepted":1,"notificationsRejected":0,"notificationsCompleted":0,"notificationsQueued":0}
```

Email hali yuborilmagan: u navbatda, ishchi uni yuboradi. So'rov HTTP orqali 33 ms da qaytdi, bu vaqtning
deyarli hammasi HTTP va ma'lumotlar bazasiga ketadi, emailga emas.

## Why an unbounded queue is not the answer

Sig'im 10000 (amalda cheksiz), o'sha 30 ta bron:

```
Sending 30 bookings, one after another...

Accepted: 30
Rejected: 0
Slowest booking: 48 ms
Total: 0.1 s

GET /stats
{"searches":0,"databaseQueries":90,"cacheHits":0,"cacheMisses":0,"notificationsAccepted":30,"notificationsRejected":0,"notificationsCompleted":0,"notificationsQueued":29}
```

Har bir mehmonga darhol javob berildi, lekin 29 ta email xotirada ishchini kutib turibdi
(u soniyasiga bittadan yuboradi). Hech narsa ularni rad etmadi va o'ttiz mingtasini ham rad etmasdi.

Agar o'ttiz ming bronlik portlash bo'lsa, taxminan o'ttiz ming vazifa xotirada qolardi: navbat xotira tugaguncha
o'sardi va jarayon o'lganda bronlarni ham o'zi bilan olib ketardi. Sekin iste'molchi muammosi yo'qolmaydi, u
yashiriladi: har bir navbatning chegarasi bor, savol faqat uni siz tanlaysizmi yoki operatsion tizim eng yomon
paytda tanlaydimi.

## With a bound, and counted rejections

Sig'im 10, o'sha portlash:

```
Sending 30 bookings, one after another...

Accepted: 30
Rejected: 0
Slowest booking: 33 ms
Total: 0.1 s

GET /stats
{"searches":0,"databaseQueries":90,"cacheHits":0,"cacheMisses":0,"notificationsAccepted":11,"notificationsRejected":19,"notificationsCompleted":0,"notificationsQueued":10}
```

Ishchi yetib olgandan keyin:

```
GET /stats
{"notificationsAccepted":11,"notificationsRejected":19,"notificationsCompleted":11,"notificationsQueued":0}
```

Ikki satrni birga o'qing. Hamma 30 ta bron qabul qilindi (hamma mehmonda xona bor), 19
ta tasdiqlash emaili esa ataylab rad etildi, chunki navbat to'lgan edi. Bron va email endi alohida muvaffaqiyatli
bo'ladi yoki muvaffaqiyatsiz bo'ladi. `accepted + rejected` = 30, `queued` hech qachon sig'imdan oshmaydi,
ishchi yetib olgach `accepted` = `completed` va `queued` = 0.

Oddiy ishlashda `rejected` noldan yuqori bo'lsa, bu chegara, ishchilar soni yoki yuboruvchi noto'g'ri ekanini
bildiradi, `queued` esa qaysi ekanini ko'rsatadi.

## What stopping the app does

Yuklamadan keyin darhol to'xtatamiz (Ctrl+C bilan bir xil signal), navbat bo'shatiladi:

```
Draining the notification queue...
Notification worker stopped. NotificationCounts(accepted=11, rejected=19, completed=11, queued=0)
```

Drain'siz to'xtatishda:

```
accepted=10  completed=3  queued=7
accepted == completed + queued: True
```

Ikkinchisiga diqqat bilan qarang: `accepted == completed + queued` hamon to'g'ri. Hali hech narsa yo'qolmagan: bu
vazifalar navbatda, halol hisoblangan. Ular jarayon chiqqanda va navbat u bilan birga yo'qolganda yo'qoladi, va
o'sha paytda hech bir hisoblagich o'zgarmaydi, hech qanday log yozilmaydi, hech narsa nechta mehmon emailni kutib
qolganini eslab qolmaydi. Drain shuning uchun bor, va shuning uchun u yetarli emas.

## What this design still loses

| Case | What happens |
|---|---|
| Ctrl+C yoki oddiy deploy | Navbat bo'shatiladi. Hech kimga email qarz emas. |
| kill -9, qulagan konteyner, elektr o'chishi | Navbatdagi hamma narsa yo'qoladi, hech bir hisoblagich o'zgarmaydi va hech narsa loglanmaydi. |
| Halol tuzatish | Vazifani bron bilan bir tranzaksiyada ma'lumotlar bazasiga yozish, shunda ikkalasi birga saqlanadi yoki birga yo'qoladi. Bu transactional outbox, uni P17 quradi. |
