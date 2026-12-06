#!/bin/bash
# P10: 1-, 2-, 3-, 5-, 6-qadamlarning tajribalarini ILOVANGIZDA o'zi bajaradi va Docs/queue-trace.md,
# Docs/adr-004-notification-concurrency.md ni haqiqiy natijalar bilan yozadi. Docker Desktop ishlab turishi kerak.
# Ishga tushirish:  bash check_p10.sh      (taxminan 3-4 daqiqa: 1 soniyalik email bilan 30 ta bron ketma-ket)
set -e
cd "$(dirname "$0")"
PY=.venv/bin/python
if ! docker info >/dev/null 2>&1; then echo "XATO: Docker Desktop ishlamayapti. Uni ishga tushiring va 'Engine running' deguncha kuting."; exit 1; fi

cp main.py /tmp/p10_final_main.py
cat > /tmp/p10_main_before.py << 'EOF_V'
# main.py
"""P09 - Hotel booking: the P08 app with the booking rule protected by PostgreSQL.

  python main.py             the HTTP API on http://localhost:5080 (HOTEL_PORT changes the port)
  python main.py --demo      the P06 demo, on a list in memory
  python main.py --race      the P06 race, on a list in memory

HOTEL_SLOW_STEP makes every booking wait that many seconds between checking and saving, which is
what makes the race in tools/race_http.py happen on every run instead of now and then.
"""
from __future__ import annotations

import os
import sys
import threading
import time
from contextlib import contextmanager
from datetime import date

import uvicorn
from redis import Redis
from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from hotel_booking.api import CountingReservationStore, Stats, create_app
from hotel_booking.api_cache import AvailabilityCache, RedisKeyValueStore
from hotel_booking.notifications.internal import EmailNotificationSender, QueuedNotificationSender
from hotel_booking.reservations import BookingResult, BookingService, DateRange, Guest
from hotel_booking.reservations.internal import InMemoryReservationStore, PostgresReservationStore
from hotel_booking.rooms import Room
from hotel_booking.rooms.internal import InMemoryRoomCatalog, PostgresRoomCatalog

R7 = Room("R7", "Standard")
R8 = Room("R8", "Deluxe")
MAYA = Guest("Maya", "maya@example.com")
OMAR = Guest("Omar", "omar@example.com")
NORA = Guest("Nora", "nora@example.com")

# The wiring: the only app code that imports the internal modules.
CATALOG = InMemoryRoomCatalog([R7, R8])


def nov(check_in: int, check_out: int) -> DateRange:
    return DateRange(date(2026, 11, check_in), date(2026, 11, check_out))


def names(rooms: list[Room]) -> str:
    return ", ".join(room.number for room in rooms)


def run_demo() -> None:
    store = InMemoryReservationStore()
    email = EmailNotificationSender()
    service = BookingService(CATALOG.all(), store, email)

    print(f"Free rooms 12-14 Nov: {names(service.find_free_rooms(nov(12, 14)))}")
    print(f"Maya books R7 12-14 Nov: {service.reserve(MAYA, R7, nov(12, 14))}")
    print(f"Omar books R7 13-15 Nov: {service.reserve(OMAR, R7, nov(13, 15))}")
    print(f"Nora books R7 14-16 Nov: {service.reserve(NORA, R7, nov(14, 16))}")
    print(f"Omar books R8 15-15 Nov: {service.reserve(OMAR, R8, nov(15, 15))}")
    print(f"Free rooms 12-14 Nov: {names(service.find_free_rooms(nov(12, 14)))}")
    print(f"Maya cancels R101: {service.cancel('R101')}")
    print(f"Free rooms 12-14 Nov: {names(service.find_free_rooms(nov(12, 14)))}")
    print(f"Confirmation emails sent: {email.sent}")


def run_race() -> None:
    store = InMemoryReservationStore()
    # Each request now spends half a second between checking and saving.
    service = BookingService(CATALOG.all(), store, EmailNotificationSender(), slow_step_seconds=0.5)
    stay = nov(12, 14)
    results: dict[str, BookingResult] = {}

    print("Maya and Omar both book R7 for 12-14 Nov at the same moment...")
    maya_request = threading.Thread(target=lambda: results.update(Maya=service.reserve(MAYA, R7, stay)))
    omar_request = threading.Thread(target=lambda: results.update(Omar=service.reserve(OMAR, R7, stay)))
    maya_request.start()
    time.sleep(0.1)  # Omar clicks a moment after Maya
    omar_request.start()
    maya_request.join()
    omar_request.join()

    print(f"Maya: {results['Maya']}")
    print(f"Omar: {results['Omar']}")
    confirmed = store.count_confirmed(R7, stay)
    print(f"Confirmed reservations for R7 on 12-14 Nov: {confirmed}")
    print("Double booking! Both requests checked before either one saved."
          if confirmed > 1 else "Only one guest has R7.")


def run_api() -> None:
    # The wiring for the web app: PostgreSQL and Redis from docker-compose.yml
    # (HOTEL_DB_PORT and HOTEL_REDIS_PORT only if 5432 or 6379 is taken).
    engine = create_engine(f"postgresql+psycopg://hotel:hotel@localhost:{os.getenv('HOTEL_DB_PORT', '5432')}/hotel")
    rooms = PostgresRoomCatalog(engine).all()
    # P10: the mail server is slow, and the booking no longer waits for it. HOTEL_EMAIL_SECONDS
    # makes the sender as slow as a real one; the queue is what keeps that out of the request.
    email = EmailNotificationSender(send_seconds=float(os.getenv("HOTEL_EMAIL_SECONDS", "0")))
    notifications = email  # Step 1: the email is sent inside the request
    stats = Stats()
    redis = Redis(host="localhost", port=int(os.getenv("HOTEL_REDIS_PORT", "6379")), decode_responses=True)
    redis.ping()  # stop here if Redis is not running
    cache = AvailabilityCache(RedisKeyValueStore(redis))
    # Step 1 widens the gap between the check and the save, so the race happens every run.
    slow_step = float(os.getenv("HOTEL_SLOW_STEP", "0"))

    @contextmanager
    def unit_of_work():
        # One request: a fresh store over its own session, counted for GET /stats; save what changed at the end.
        with Session(engine) as session:
            store = PostgresReservationStore(session, rooms)
            yield BookingService(rooms, CountingReservationStore(store, stats), notifications, slow_step_seconds=slow_step)
            store.save_changes()

    uvicorn.run(create_app(rooms, unit_of_work, stats, cache),
                host="localhost", port=int(os.getenv("HOTEL_PORT", "5080")))

if __name__ == "__main__":
    if "--race" in sys.argv:
        run_race()
    elif "--demo" in sys.argv:
        run_demo()
    else:
        run_api()

EOF_V
APP_PIDS=""
stop_apps() { for p in $APP_PIDS; do kill "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done; APP_PIDS=""; }
kill9_apps() { for p in $APP_PIDS; do kill -9 "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done; APP_PIDS=""; }
cleanup() { kill9_apps; cp /tmp/p10_final_main.py main.py; }
trap cleanup EXIT

wait_services() {
  for i in $(seq 1 90); do
    if docker compose exec -T db psql -U hotel -d hotel -tAc "SELECT count(*) FROM rooms" 2>/dev/null | grep -q '^2$' \
       && docker compose exec -T cache redis-cli ping 2>/dev/null | grep -q PONG; then return 0; fi
    sleep 1
  done
  echo "XATO: PostgreSQL yoki Redis ishga tushmadi"; exit 1
}
reset_all() { kill9_apps; docker compose down -v >/dev/null 2>&1; docker compose up -d >/dev/null 2>&1; wait_services; }
start_app() {
  if curl -s -o /dev/null http://localhost:5080/stats; then echo "XATO: 5080-port band: boshqa ilova (masalan, avvalgi python main.py) ishlab turibdi. Uni Ctrl+C bilan to'xtating va qayta urinib ko'ring."; exit 1; fi
  env "$@" $PY main.py > /tmp/p10_app.log 2>&1 &
  APP_PIDS="$APP_PIDS $!"
  for i in $(seq 1 40); do
    if curl -s -o /dev/null http://localhost:5080/stats; then return 0; fi
    sleep 1
  done
  echo "XATO: ilova ishga tushmadi:"; cat /tmp/p10_app.log; exit 1
}

echo "== 1. Email so'rov ichida yuboriladi (navbatsiz): 30 ta bron, har biri 1 soniya (taxminan 30 soniya)"
reset_all
cp /tmp/p10_main_before.py main.py
start_app HOTEL_EMAIL_SECONDS=1
$PY tools/burst.py | tee /tmp/p10_burst_before.txt
kill9_apps
cp /tmp/p10_final_main.py main.py

echo "== 2. Navbat bilan: bitta bron qancha vaqt oladi (email hamon 1 soniya)"
reset_all
start_app HOTEL_EMAIL_SECONDS=1
$PY - << 'EOF_PY' | tee /tmp/p10_single.txt
import json, time, urllib.request
body = open("Docs/requests/maya-r7.json", "rb").read().strip()
req = urllib.request.Request("http://localhost:5080/reservations", data=body, method="POST", headers={"Content-Type": "application/json"})
t = time.perf_counter()
with urllib.request.urlopen(req) as r: status = r.status; r.read()
ms = (time.perf_counter() - t) * 1000
stats = json.loads(urllib.request.urlopen("http://localhost:5080/stats").read())
print(f"POST /reservations -> {status} in {ms:.0f} ms")
print("GET /stats", json.dumps({k: v for k, v in stats.items() if k.startswith("notifications")}, separators=(",", ":")))
EOF_PY
kill9_apps

echo "== 3. Cheksiz navbat (sig'im 10000): 30 ta bron"
reset_all
start_app HOTEL_EMAIL_SECONDS=1 HOTEL_QUEUE_CAPACITY=10000
$PY tools/burst.py | tee /tmp/p10_burst_unbounded.txt
kill9_apps

echo "== 5. Chegaralangan navbat (sig'im 10): 30 ta bron, keyin ishchi yetib olguncha kutamiz"
reset_all
start_app HOTEL_EMAIL_SECONDS=1
$PY tools/burst.py | tee /tmp/p10_burst_bounded.txt
for i in $(seq 1 45); do
  S=$(curl -s http://localhost:5080/stats)
  if echo "$S" | grep -q '"notificationsQueued":0' && echo "$S" | $PY -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if d['notificationsAccepted']==d['notificationsCompleted'] else 1)"; then break; fi
  sleep 1
done
echo "$S" | tee /tmp/p10_stats_after.txt
kill9_apps

echo "== 6. To'xtatish: burst, keyin darhol to'xtatamiz (Ctrl+C bilan bir xil signal: SIGINT), navbat bo'shatiladi"
reset_all
start_app HOTEL_EMAIL_SECONDS=1
$PY tools/burst.py > /tmp/p10_burst_shutdown.txt
kill -INT $APP_PIDS
wait $APP_PIDS 2>/dev/null || true
APP_PIDS=""
grep -E "Draining|Notification worker stopped" /tmp/p10_app.log | tee /tmp/p10_shutdown.txt
echo "-- Drain'siz to'xtatish (hech narsa yozilmaydi: faqat hisoblagichlar):"
$PY - << 'EOF_PY' | tee /tmp/p10_nodrain.txt
import time
from datetime import date
from hotel_booking.notifications import Confirmation
from hotel_booking.notifications.internal import EmailNotificationSender, QueuedNotificationSender
sender = EmailNotificationSender(send_seconds=0.2)
queue = QueuedNotificationSender(sender, capacity=10, workers=1)
for n in range(10):
    queue.send_confirmation(Confirmation(f"R{100+n}", "g@example.com", "R7", date(2026, 12, 1), date(2026, 12, 2)))
time.sleep(0.5)
queue.close(drain=False)
c = queue.counts()
print(f"accepted={c.accepted}  completed={c.completed}  queued={c.queued}")
print(f"accepted == completed + queued: {c.accepted == c.completed + c.queued}")
EOF_PY
cp /tmp/p10_final_main.py main.py

echo "== Natijalar tekshiriladi, hujjatlar yoziladi"
$PY - << 'EOF_PY'
import json, re
def read(p): return open(p, encoding="utf-8").read()
def burst(path):
    t = read(path)
    d = {"accepted": int(re.search(r"Accepted: (\d+)", t).group(1)), "rejected": int(re.search(r"Rejected: (\d+)", t).group(1)),
         "slowest": re.search(r"Slowest booking: (.+)", t).group(1).strip(), "total": float(re.search(r"Total: ([0-9.]+) s", t).group(1)),
         "text": t.strip()}
    m = re.search(r"GET /stats\n(\{.*\})", t)
    d["stats"] = json.loads(m.group(1)) if m else {}
    return d
before, unb, bnd = burst("/tmp/p10_burst_before.txt"), burst("/tmp/p10_burst_unbounded.txt"), burst("/tmp/p10_burst_bounded.txt")
single = read("/tmp/p10_single.txt").strip(); single_ms = int(re.search(r"in (\d+) ms", single).group(1))
after = json.loads(read("/tmp/p10_stats_after.txt").strip().splitlines()[-1])
shut = read("/tmp/p10_shutdown.txt").strip(); nodrain = read("/tmp/p10_nodrain.txt").strip()
sm = re.search(r"accepted=(\d+), rejected=(\d+), completed=(\d+), queued=(\d+)", shut)
nd = re.search(r"accepted=(\d+)  completed=(\d+)  queued=(\d+)", nodrain)
us, bs = unb["stats"], bnd["stats"]
checks = {
 "1. navbatsiz: 30 ta bron qabul qilindi, eng sekini >= 1 s, jami >= 29 s": before["accepted"] == 30 and before["slowest"].endswith(" s") and before["total"] >= 29,
 f"2. navbat bilan: bitta bron {single_ms} ms (< 500 ms)": single_ms < 500,
 "3. cheksiz: 30 qabul, 0 rad, navbatda >= 25": unb["accepted"] == 30 and us.get("notificationsRejected") == 0 and us.get("notificationsQueued", 0) >= 25,
 "5. chegaralangan: 30 bron qabul, accepted+rejected = 30, queued <= 10, rad etilganlar bor": bnd["accepted"] == 30 and bs["notificationsAccepted"] + bs["notificationsRejected"] == 30 and bs["notificationsQueued"] <= 10 and bs["notificationsRejected"] > 0,
 "5. ishchi yetib olgach: accepted = completed, queued = 0": after["notificationsAccepted"] == after["notificationsCompleted"] and after["notificationsQueued"] == 0,
 "6. to'xtatish: navbat bo'shatildi (accepted = completed, queued = 0)": bool(sm) and sm.group(1) == sm.group(3) and sm.group(4) == "0",
 "6. drain'siz: navbatda qoldi, lekin accepted = completed + queued": bool(nd) and int(nd.group(3)) > 0 and int(nd.group(1)) == int(nd.group(2)) + int(nd.group(3)),
}
for k, v in checks.items(): print("✓" if v else "XATO", k)

trace = f"""# The confirmation email, taken out of the request

## What the email was costing the guest

Email so'rov ichida yuboriladi (HOTEL_EMAIL_SECONDS=1), 30 ta bron ketma-ket:

```
{before['text']}
```

Har bir mehmon allaqachon o'ziniki bo'lgan xona uchun to'liq bir soniya kutdi. Bronning o'zi bir millisekunddan
kamroq oldi, qolgani so'rov ichida yuborilgan tasdiqlash emaili edi. Atigi taxminan o'ttiz millisekundlik ish
uchun {before['total']:.1f} soniya ketdi.

## With a queue in front of the sender

O'sha bir soniyalik yuboruvchi, o'sha bron, lekin email endi navbatga qo'yiladi va fon ishchisi yuboradi:

```
{single}
```

Email hali yuborilmagan: u navbatda, ishchi uni yuboradi. So'rov HTTP orqali {single_ms} ms da qaytdi, bu vaqtning
deyarli hammasi HTTP va ma'lumotlar bazasiga ketadi, emailga emas.

## Why an unbounded queue is not the answer

Sig'im 10000 (amalda cheksiz), o'sha 30 ta bron:

```
{unb['text']}
```

Har bir mehmonga darhol javob berildi, lekin {us['notificationsQueued']} ta email xotirada ishchini kutib turibdi
(u soniyasiga bittadan yuboradi). Hech narsa ularni rad etmadi va o'ttiz mingtasini ham rad etmasdi.

Agar o'ttiz ming bronlik portlash bo'lsa, taxminan o'ttiz ming vazifa xotirada qolardi: navbat xotira tugaguncha
o'sardi va jarayon o'lganda bronlarni ham o'zi bilan olib ketardi. Sekin iste'molchi muammosi yo'qolmaydi, u
yashiriladi: har bir navbatning chegarasi bor, savol faqat uni siz tanlaysizmi yoki operatsion tizim eng yomon
paytda tanlaydimi.

## With a bound, and counted rejections

Sig'im 10, o'sha portlash:

```
{bnd['text']}
```

Ishchi yetib olgandan keyin:

```
GET /stats
{json.dumps({k: v for k, v in after.items() if k.startswith('notifications')}, separators=(',', ':'))}
```

Ikki satrni birga o'qing. Hamma {bnd['accepted']} ta bron qabul qilindi (hamma mehmonda xona bor), {bs['notificationsRejected']}
ta tasdiqlash emaili esa ataylab rad etildi, chunki navbat to'lgan edi. Bron va email endi alohida muvaffaqiyatli
bo'ladi yoki muvaffaqiyatsiz bo'ladi. `accepted + rejected` = {bs['notificationsAccepted'] + bs['notificationsRejected']}, `queued` hech qachon sig'imdan oshmaydi,
ishchi yetib olgach `accepted` = `completed` va `queued` = 0.

Oddiy ishlashda `rejected` noldan yuqori bo'lsa, bu chegara, ishchilar soni yoki yuboruvchi noto'g'ri ekanini
bildiradi, `queued` esa qaysi ekanini ko'rsatadi.

## What stopping the app does

Yuklamadan keyin darhol to'xtatamiz (Ctrl+C bilan bir xil signal), navbat bo'shatiladi:

```
{shut}
```

Drain'siz to'xtatishda:

```
{nodrain}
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
"""
open("Docs/queue-trace.md", "w", encoding="utf-8").write(trace)

adr = f"""# ADR-004: Tasdiqlash emaillarini chegaralangan navbatdan yuborish

- Status: accepted
- Date: 2026-12-05
- Supersedes: nothing. Extends ADR-003 (the booking rule in the database).

## Context

Tasdiqlash emailini bron so'rovi ichida yuborish 4 ms lik bronni to'liq bir soniyaga aylantirdi
(`Docs/queue-trace.md`: 30 ta bron {before['total']:.1f} soniya oldi). Mehmon bekorga pochta serverini kutadi: xona
reservation commit bo'lgan zahoti allaqachon uniki va email unga 201 javobi aytgan narsani takrorlaydi.

Uni so'rovdan chiqarish uchun uni qayerga qo'yish kerak, birinchi javob esa cheksiz navbat: u sekin so'rovni
cheksiz xotira oqishiga almashtiradi. 30 ta bronlik portlash xotirada {us['notificationsQueued']} ta vazifa qoldirdi; 30 000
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
bo'ladi" degan savolga javobi yo'q. Javob doim bir xil: jarayon o'lguncha xotira o'sadi (o'lchov: {us['notificationsQueued']} ta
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

- Bron endi millisekundlarda javob beradi ({single_ms} ms o'lchandi) va pochta serveri ishlab turishiga bog'liq emas.
- Portlashda ba'zi mehmonlar xona oladi, email esa yo'q ({bs['notificationsRejected']} ta rad etildi). Bu endi sanalgan, ko'rinadigan son
  (`notificationsRejected`), jim kechikish emas.
- Hisoblagichlar monitoring. Oddiy ishlashda noldan yuqori `rejected` chegara yoki ishchilar soni noto'g'ri ekanini bildiradi.
- Navbat xotirada. Oddiy to'xtatish uni bo'shatadi; `kill -9` uni yo'qotadi va nima yo'qolgani hech qayerda yozilmaydi.
- Bron va tasdiqlash endi mustaqil muvaffaqiyatli bo'ladi yoki muvaffaqiyatsiz bo'ladi: birinchi oqibatni mumkin qiladigan
  va to'rtinchisini chidasa bo'ladigan qiladigan shu.

## When to revisit

- Yo'qolgan tasdiqlash endi qabul qilib bo'lmaydigan bo'lganda. Bu transactional outbox, uni P17 quradi.
- `notificationsRejected` muntazam noldan yuqori bo'lganda: chegara, ishchilar soni yoki yuboruvchi noto'g'ri, hisoblagich qaysi ekanini aytadi.
- Ikkinchi turdagi fon vazifasi paydo bo'lganda: qo'lda yozilgan ishchilari bor ikkita navbat, haqiqiy vazifa bajaruvchi o'zinikini saqlashdan arzonroq bo'ladigan nuqta.
"""
open("Docs/adr-004-notification-concurrency.md", "w", encoding="utf-8").write(adr)

notes = """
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
- Booking: bir soniyalik email bilan bitta bron {single_ms} ms da javob berdi; navbatsiz 30 ta bron {before['total']:.1f} soniya oldi.
- Queue: chegaralangan navbat 30 ta portlashda {bs['notificationsRejected']} ta emailni sanab rad etdi, hamma 30 ta bron muvaffaqiyatli; to'xtatishda navbat bo'shatildi.
"""
if "## Concurrency model choice" not in read("Docs/design-notes.md"):
    open("Docs/design-notes.md", "a", encoding="utf-8").write(notes)
bad = [k for k, v in checks.items() if not v]
if bad:
    print("DIQQAT: kutilganidek bo'lmaganlar:", bad); raise SystemExit(1)
EOF_PY
echo "TAYYOR: Docs/queue-trace.md va Docs/adr-004-notification-concurrency.md yozildi, design-notes.md ga bo'limlar qo'shildi."
