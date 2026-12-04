# Capacity estimate: hotel booking app

These are estimates from assumptions, not measurements. P08 measures the real app.

## Assumptions
| Assumption | Value | Reason |
|---|---|---|
| Visitors per day | 1,440 | bugungi bron sahifasi: daqiqasiga taxminan bitta tashrif buyuruvchi |
| Searches per visitor | 20 | mehmonlar bir nechta sanani sinab ko'radi |
| Bookings per day | 20 | 40 ta xona, ko'p yashash muddatlari ikki tun |
| Peak factor | 10 | juma kechqurunlari va bayram chegirmalari |
| Queries per search | 40 | FindFreeRooms har bir xona uchun bir marta so'raydi |

## Results
| Number | Calculation | Result |
|---|---|---|
| Searches, average | 1,440 × 20 = 28,800 a day; 28,800 ÷ 86,400 s | 0.33 per second |
| Searches, peak | 0.33 × 10 | 3.33 per second = 200 a minute (S1) |
| Database queries, peak | 3.33 × 40 rooms | 133 per second |
| Storage | 20 × 365 × 600 bytes | 4.38 MB a year |
| Bandwidth, peak | 3.33 × 2 KB and 0.17 × 2 MB | search 6.67 KB/s, photos 333 KB/s |

## To measure later
- p95 of 1,000 searches for 12–14 Nov, target ≤ 1 s (S1): P08.
- Database queries per search (GET /stats): P08.
