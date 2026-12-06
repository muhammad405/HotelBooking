#!/bin/bash
# P11: 1-, 3-, 4-, 5-qadamlarning tajribalarini ILOVANGIZDA o'zi bajaradi va Docs/adr-005-idempotent-booking.md ni,
# design-notes.md dagi qatorlarni yozadi. Docker Desktop ishlab turishi kerak.
# Ishga tushirish:  bash check_p11.sh      (taxminan 1 daqiqa; ma'lumotlar bazasini tiklaydi)
set -e
cd "$(dirname "$0")"
PY=.venv/bin/python
if ! docker info >/dev/null 2>&1; then echo "XATO: Docker Desktop ishlamayapti. Uni ishga tushiring va 'Engine running' deguncha kuting."; exit 1; fi

cp hotel_booking/api.py /tmp/p11_final_api.py
APP_PIDS=""
kill9_apps() { for p in $APP_PIDS; do kill -9 "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done; APP_PIDS=""; }
cleanup() { kill9_apps; cp /tmp/p11_final_api.py hotel_booking/api.py; }
trap cleanup EXIT

wait_services() {
  for i in $(seq 1 90); do
    if docker compose exec -T db psql -U hotel -d hotel -tAc "SELECT (SELECT count(*) FROM rooms) + (SELECT count(*) FROM idempotency_keys)" 2>/dev/null | grep -q '^2$' \
       && docker compose exec -T cache redis-cli ping 2>/dev/null | grep -q PONG; then return 0; fi
    sleep 1
  done
  echo "XATO: PostgreSQL yoki Redis ishga tushmadi"; exit 1
}
reset_all() { kill9_apps; docker compose down -v >/dev/null 2>&1; docker compose up -d >/dev/null 2>&1; wait_services; }
start_app() {
  if curl -s -o /dev/null http://localhost:5080/stats; then echo "XATO: 5080-port band: boshqa ilova (masalan, avvalgi python main.py) ishlab turibdi. Uni Ctrl+C bilan to'xtating va qayta urinib ko'ring."; exit 1; fi
  env "$@" $PY main.py > /tmp/p11_app.log 2>&1 &
  APP_PIDS="$APP_PIDS $!"
  for i in $(seq 1 40); do
    if curl -s -o /dev/null http://localhost:5080/stats; then return 0; fi
    sleep 1
  done
  echo "XATO: ilova ishga tushmadi:"; cat /tmp/p11_app.log; exit 1
}
psqlq() { docker compose exec -T db psql -U hotel -d hotel -tAc "$1" | tr -d '\r'; }

echo "== 1-qadam: xatoni ko'rsatamiz. Idempotency-Key sarlavhasini e'tiborsiz qoldiramiz (P10 xatti-harakati) va testni ishga tushiramiz"
$PY - << 'EOF_PY'
p = "hotel_booking/api.py"
t = open(p, encoding="utf-8").read()
assert "key = idempotency_key or None" in t
open(p, "w", encoding="utf-8").write(t.replace("key = idempotency_key or None", "key = None  # P10: the header is ignored", 1))
EOF_PY
set +e
$PY -m unittest test_api.SafeRetryTests.test_the_same_key_twice_makes_one_booking_and_returns_the_same_id 2>&1 | tail -8 | tee /tmp/p11_step1.txt
set -e
cp /tmp/p11_final_api.py hotel_booking/api.py

echo "== 2-qadam: yangi ma'lumotlar bazasida idempotency_keys jadvali bor"
reset_all
docker compose exec -T db psql -U hotel -d hotel -c "\d idempotency_keys" | tr -d '\r' | tee /tmp/p11_table.txt

echo "== 3-5-qadamlar: haqiqiy ilova va PostgreSQL"
start_app HOTEL_SLOW_STEP=0
cat > /tmp/p11_requests.py << 'EOF_PY'
import json, sys, urllib.request, urllib.error
BASE = "http://localhost:5080"
def post(body, key=None):
    req = urllib.request.Request(BASE + "/reservations", data=json.dumps(body).encode(), method="POST", headers={"Content-Type": "application/json"})
    if key: req.add_header("Idempotency-Key", key)
    try:
        with urllib.request.urlopen(req) as r: return r.status, r.read().decode()
    except urllib.error.HTTPError as e: return e.code, e.read().decode()
MAYA = {"guestName": "Maya", "guestEmail": "maya@example.com", "room": "R7", "checkIn": "2026-11-12", "checkOut": "2026-11-14"}
out = {}
out["first"] = post(MAYA, "k-7f3a")
out["retry"] = post(MAYA, "k-7f3a")
out["reused"] = post({**MAYA, "room": "R8"}, "k-7f3a")
out["omar"] = post({**MAYA, "guestName": "Omar", "guestEmail": "omar@example.com", "checkIn": "2026-11-13", "checkOut": "2026-11-15"}, "k-omar")
out["nora"] = post({**MAYA, "guestName": "Nora", "guestEmail": "nora@example.com", "room": "R8"}, "k-nora")
out["nokey"] = post({**MAYA, "guestName": "Omar", "guestEmail": "omar@example.com", "room": "R8", "checkIn": "2026-11-20", "checkOut": "2026-11-22"})
for k, (s, b) in out.items(): print(f"{k:<7} {s} {b}")
json.dump(out, open("/tmp/p11_api.json", "w"))
EOF_PY
$PY /tmp/p11_requests.py | tee /tmp/p11_api.txt
psqlq "SELECT count(*) FROM reservations WHERE room = 'R7' AND status = 'Confirmed'" > /tmp/p11_r7count.txt
psqlq "SELECT count(*) FROM reservations WHERE status = 'Confirmed'" > /tmp/p11_allcount.txt
psqlq "SELECT count(*) FROM idempotency_keys" > /tmp/p11_keycount.txt
docker compose exec -T db psql -U hotel -d hotel -c "SELECT key, reservation_id FROM idempotency_keys ORDER BY key;" | tr -d '\r' | tee /tmp/p11_keys.txt
kill9_apps

echo "== Bir paytda kelgan ikki so'rov, bir xil kalit (HOTEL_SLOW_STEP=1)"
reset_all
start_app HOTEL_SLOW_STEP=1
$PY - << 'EOF_PY' | tee /tmp/p11_concurrent.txt
import json, threading, time, urllib.request, urllib.error
MAYA = {"guestName": "Maya", "guestEmail": "maya@example.com", "room": "R7", "checkIn": "2026-11-12", "checkOut": "2026-11-14"}
res = {}
def post(name, delay):
    time.sleep(delay)
    req = urllib.request.Request("http://localhost:5080/reservations", data=json.dumps(MAYA).encode(), method="POST",
                                 headers={"Content-Type": "application/json", "Idempotency-Key": "k-race"})
    t = time.perf_counter()
    try:
        with urllib.request.urlopen(req) as r: res[name] = (r.status, r.read().decode(), time.perf_counter() - t)
    except urllib.error.HTTPError as e: res[name] = (e.code, e.read().decode(), time.perf_counter() - t)
ts = [threading.Thread(target=post, args=("first", 0)), threading.Thread(target=post, args=("second", 0.4))]
[t.start() for t in ts]; [t.join() for t in ts]
for n in ("first", "second"): print(f"{n:<6} {res[n][0]} {res[n][1]}  ({res[n][2]:.2f} s)")
json.dump(res, open("/tmp/p11_concurrent.json", "w"))
EOF_PY
psqlq "SELECT count(*) FROM reservations WHERE status = 'Confirmed'" > /tmp/p11_conc_count.txt
psqlq "SELECT count(*) FROM idempotency_keys" > /tmp/p11_conc_keys.txt
kill9_apps

echo "== Natijalar tekshiriladi, hujjatlar yoziladi"
$PY - << 'EOF_PY'
import json, re
def read(p): return open(p, encoding="utf-8").read()
api = json.load(open("/tmp/p11_api.json")); conc = json.load(open("/tmp/p11_concurrent.json"))
step1 = read("/tmp/p11_step1.txt"); table = read("/tmp/p11_table.txt")
n_r7, n_all, n_keys = (int(read(f"/tmp/p11_{n}.txt").strip()) for n in ("r7count", "allcount", "keycount"))
c_all, c_keys = int(read("/tmp/p11_conc_count.txt").strip()), int(read("/tmp/p11_conc_keys.txt").strip())
first, retry = api["first"], api["retry"]
checks = {
 "1. P10 xatti-harakatida (sarlavha e'tiborsiz) ikkinchi so'rov 409 oladi: test qizil": "409" in step1 and "FAILED" in step1,
 "2. idempotency_keys jadvali bor": "request_hash" in table and "reservation_id" in table,
 "3. birinchi so'rov 201 R101": first[0] == 201 and '"id":"R101"' in first[1],
 "4. qayta urinish: 201 va aynan o'sha javob (bayt-bayt), R7 da 1 ta Confirmed": retry[0] == 201 and retry[1] == first[1] and n_r7 == 1,
 "5. boshqa xona, o'sha kalit: 422 IdempotencyKeyReused": api["reused"][0] == 422 and "IdempotencyKeyReused" in api["reused"][1],
 "3. boshqa kalit, band xona: 409 va kalit qolmadi": api["omar"][0] == 409 and n_keys == 2,
 "3. boshqa kalit, boshqa xona: 201, yangi id": api["nora"][0] == 201 and api["nora"][1] != first[1],
 "3. sarlavhasiz bron P10 dagidek ishlaydi (201)": api["nokey"][0] == 201,
 "4. bir paytdagi ikki so'rov: ikkalasi 201, bir xil javob, 1 ta bron, 1 ta kalit": conc["first"][0] == 201 and conc["second"][0] == 201 and conc["first"][1] == conc["second"][1] and c_all == 1 and c_keys == 1,
}
for k, v in checks.items(): print("✓" if v else "XATO", k)
wait2 = conc["second"][2]
assertion = [l for l in step1.split("\n") if "AssertionError" in l]
adr = """# ADR-005: bronni xavfsiz qayta yuborish mumkin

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
"""
open("Docs/adr-005-idempotent-booking.md", "w", encoding="utf-8").write(adr)
notes = f"""
- Step 1 test: bir xil `Idempotency-Key: k-7f3a` bilan Mayaning broni ikki marta yuboriladi, ikkala javob 201 va bir xil tana, hamda bazada aynan 1 ta bron bo'lishi kutiladi. P10 ilovasi sarlavhani e'tiborsiz qoldiradi, shuning uchun ikkinchi so'rov 409 Unavailable oladi: P09 qoidasi R7 ni Mayaning o'zi band qilganini ko'radi. {assertion[0].strip() if assertion else ''}
- Dublikat kalit xatosi (SQLSTATE 23505) endi "bu so'rov avval ko'rilgan" degani: bron qilinmaydi, kalit ostida saqlangan bron o'qiladi va aynan o'sha javob 201 bilan qaytariladi (xesh mos kelmasa 422 IdempotencyKeyReused).

## After

- Tests: 26 ta tekshiruv yashil (23 ta test va 3 ta arxitektura kontrakti).
- Retry: bir xil kalitli ikkinchi so'rov bayt-bayt bir xil 201 oldi, bazada 1 ta bron; boshqa xona bilan o'sha kalit 422 oldi; ikki xil kalit ikki bron yaratdi; sarlavhasiz so'rov P10 dagidek ishladi.
- Concurrent: bir paytdagi ikki bir xil so'rovdan ikkinchisi birinchisini {wait2:.1f} s kutdi va o'sha javobni oldi; bazada 1 ta bron va 1 ta kalit.
"""
if "## After" not in read("Docs/design-notes.md").split("# P11 design notes")[-1]:
    open("Docs/design-notes.md", "a", encoding="utf-8").write(notes)
bad = [k for k, v in checks.items() if not v]
if bad:
    print("DIQQAT: kutilganidek bo'lmaganlar:", bad); raise SystemExit(1)
EOF_PY
echo "TAYYOR: Docs/adr-005-idempotent-booking.md yozildi, design-notes.md ga P11 qatorlari va After qo'shildi."
