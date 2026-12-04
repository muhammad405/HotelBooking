# Quality scenarios

## Stakeholders

| Who | What they care about |
|---|---|
| Guest | Bo'sh xonani tez topadi; bronini hech qachon yo'qotmaydi |
| Receptionist | Bitta xonani hech qachon ikki marta va'da qilmaydi; qabulxonada bekor qila oladi |
| Hotel manager (domain expert) | Qoidalarni biladi; tez orada oldindan to'lovlar va SMS ni xohlaydi |
| Development team | Boshqalarini buzmasdan bitta sohani o'zgartira oladi |
| Email/SMS and payment providers | Sekin ishlashi yoki ishlamay qolishi mumkin bo'lgan tashqi tizimlar |

## S1 · Performance: tez qidiruv

| Part | S1 |
|---|---|
| Source | 200 ta mehmon |
| Stimulus | Ular 12–14-noyabr uchun bo'sh xonalarni qidiradi |
| Environment | Bir daqiqa ichida |
| Artifact | BookingService dagi bo'sh xonalarni qidirish (find_free_rooms) |
| Response | To'g'ri bo'sh xonalar ro'yxati qaytariladi |
| Measure | p95 javob vaqti ≤ 1 soniya |
| Checked in | P08 (kesh), P23 (yuklama testi) |

## S2 · Data integrity: ikki marta bron qilinmaydi

| Part | S2 |
|---|---|
| Source | 100 juft mehmon |
| Stimulus | Har bir juftlik bir paytda bitta xona va bir xil tunlarni bron qiladi |
| Environment | Bir vaqtda, odatiy ish paytida |
| Artifact | BookingService.reserve va bronlar ombori |
| Response | Har bir juftlik uchun faqat bitta bron Confirmed bo'ladi, ikkinchisi rad etiladi |
| Measure | Har bir juftlik uchun aynan 1 ta Confirmed bron; 0 ta ikki marta bron qilish |
| Checked in | P09 |

## S3 · Availability: xabar yuborilmasa ham bron saqlanadi

| Part | S3 |
|---|---|
| Source | Email provayderi |
| Stimulus | U javob berishni to'xtatadi |
| Environment | 10 daqiqa davomida, odatiy bronlar paytida |
| Artifact | BookingService.Reserve va bildirishnoma yuboruvchi |
| Response | Har bir to'g'ri bron baribir Accepted bo'lib saqlanadi; yuborilmagan xabarlar haqida xabar beriladi |
| Measure | 0 ta yo'qolgan bron; har bir yuborilmagan xabar hisobga olinadi |
| Checked in | P04 (R6 testi, bajarilgan) va P10 |

## S4 · Security: begona bron ko'rinmaydi

| Part | S4 |
|---|---|
| Source | Bitta mehmon |
| Stimulus | U boshqa mehmonning bronini o'qishga 100 marta urinadi |
| Environment | Tizimga kirgan holda, odatiy ish paytida |
| Artifact | Bronni ko'rish (id bo'yicha topish) |
| Response | Ilova begona bronni ko'rsatmaydi |
| Measure | Noto'g'ri mehmonga 0 ta bron ko'rsatiladi (100 urinishdan 0 ta) |
| Checked in | P21 |

## S5 · Modifiability: SMS ni oson qo'shish

| Part | S5 |
|---|---|
| Source | Mehmonxona boshqaruvchisi |
| Stimulus | U tasdiqlashlarni SMS orqali ham yuborishni so'raydi |
| Environment | Ishlab chiqish vaqtida |
| Artifact | Bildirishnoma yuboruvchi va BookingService |
| Response | Yangi yuboruvchi klass qo'shiladi, BookingService tahrirlanmaydi |
| Measure | BookingService da 0 ta tahrir; ko'pi bilan 2 ta fayl o'zgaradi |
| Checked in | P04 (SMS yuboruvchi, bajarilgan) |

## S6 · Environmental sustainability: kamroq energiya

| Part | S6 |
|---|---|
| Source | Mehmonlar va administratorlar |
| Stimulus | 1 000 ta qidiruv bajariladi |
| Environment | O'zgarishdan oldin va keyin bir xil sharoitda |
| Artifact | Bo'sh xonalarni qidirish va uning keshi |
| Response | Oldingi qidiruvlar bilan solishtirganda ilova kamroq energiya sarflaydi |
| Measure | 1 000 ta bajarilgan qidiruvga kamida 20% kamroq vatt-soat |
| Checked in | P08, P24 |
