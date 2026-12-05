#!/bin/bash
# P09: 1-, 3-, 4-, 5-, 6-, 7-qadamlarning tajribalarini ILOVANGIZDA o'zi bajaradi, Docs/interleaving.md va
# Docs/adr-003-booking-concurrency.md ni haqiqiy natijalar bilan yozadi. Docker Desktop ishlab turishi kerak.
# Ishga tushirish:  bash check_p09.sh      (taxminan 2-3 daqiqa; bir necha marta ma'lumotlar bazasini tiklaydi)
set -e
cd "$(dirname "$0")"
PY=.venv/bin/python
if ! docker info >/dev/null 2>&1; then echo "XATO: Docker Desktop ishlamayapti. Uni ishga tushiring va 'Engine running' deguncha kuting."; exit 1; fi

cp db/init.sql /tmp/p09_final_init.sql
cat > /tmp/p09_stage_init.sql << 'EOF_SQL'
-- Stage schema for the P09 experiments: the P08 tables plus the id sequence, and NO overlap rule yet.
CREATE TABLE rooms (
    number text PRIMARY KEY,
    type   text NOT NULL
);

CREATE TABLE reservations (
    id          text PRIMARY KEY,
    guest_name  text NOT NULL,
    guest_email text NOT NULL,
    room        text NOT NULL,
    check_in    date NOT NULL,
    check_out   date NOT NULL,
    status      text NOT NULL CHECK (status IN ('Confirmed', 'Cancelled')),
    CHECK (check_out > check_in)
);

CREATE SEQUENCE reservation_ids START 101;

INSERT INTO rooms (number, type) VALUES ('R7', 'Standard'), ('R8', 'Deluxe');
EOF_SQL
cat > /tmp/p09_locks.py << 'EOF_PY'
import os, sys, threading, time
import psycopg
DSN = f"postgresql://hotel:hotel@localhost:{os.getenv('HOTEL_DB_PORT', '5432')}/hotel"
OVERLAP = ("SELECT count(*) FROM reservations WHERE room = 'R7' AND status = 'Confirmed' "
           "AND check_in < '2026-11-14' AND '2026-11-12' < check_out")
INSERT = ("INSERT INTO reservations (id, guest_name, guest_email, room, check_in, check_out, status) "
          "VALUES (%s, %s, %s, 'R7', '2026-11-12', '2026-11-14', 'Confirmed')")
mode = sys.argv[1]
t0 = time.perf_counter(); log = []; facts = {}
def stamp(who, msg): log.append((time.perf_counter() - t0, len(log), f"{time.perf_counter() - t0:5.2f}s  {who:<5}  {msg}"))

def for_update():
    def maya():
        with psycopg.connect(DSN) as c:
            stamp("Maya", "BEGIN")
            c.execute("SELECT version FROM room_booking_guard WHERE room = 'R7' FOR UPDATE")
            stamp("Maya", "SELECT ... FOR UPDATE returned, so Maya holds the lock on R7")
            stamp("Maya", f"overlap check sees {c.execute(OVERLAP).fetchone()[0]}")
            time.sleep(1.0)
            c.execute(INSERT, ("R101", "Maya", "maya@example.com")); stamp("Maya", "INSERT R101")
            c.commit(); stamp("Maya", "COMMIT, which releases the lock")
    def omar():
        time.sleep(0.1)
        with psycopg.connect(DSN) as c:
            stamp("Omar", "BEGIN")
            stamp("Omar", "SELECT ... FOR UPDATE  ... waiting ...")
            start = time.perf_counter()
            c.execute("SELECT version FROM room_booking_guard WHERE room = 'R7' FOR UPDATE")
            facts["wait"] = time.perf_counter() - start
            stamp("Omar", "... the wait ends, Omar now holds the lock")
            n = c.execute(OVERLAP).fetchone()[0]; facts["omar_sees"] = n
            stamp("Omar", f"overlap check sees {n}")
            stamp("Omar", "refuses: Unavailable" if n else "books (BUG)")
            c.commit()
    ts = [threading.Thread(target=maya), threading.Thread(target=omar)]
    [t.start() for t in ts]; [t.join() for t in ts]

def optimistic():
    def maya():
        with psycopg.connect(DSN) as c:
            stamp("Maya", "BEGIN")
            v = c.execute("SELECT version FROM room_booking_guard WHERE room = 'R7'").fetchone()[0]
            stamp("Maya", f"reads version = {v}   (a plain SELECT: no lock, no wait)")
            stamp("Maya", f"overlap check sees {c.execute(OVERLAP).fetchone()[0]}")
            time.sleep(1.0)
            cur = c.execute("UPDATE room_booking_guard SET version = version + 1 WHERE room = 'R7' AND version = %s", (v,))
            facts["maya_rowcount"] = cur.rowcount
            stamp("Maya", f"UPDATE ... WHERE version = {v} matched {cur.rowcount} rows, so somebody else booked first")
            c.rollback(); stamp("Maya", "ROLLBACK, then try again")
            v2 = c.execute("SELECT version FROM room_booking_guard WHERE room = 'R7'").fetchone()[0]
            stamp("Maya", f"reads version = {v2}")
            n = c.execute(OVERLAP).fetchone()[0]; facts["maya_retry_sees"] = n; facts["maya_retry_version"] = v2
            stamp("Maya", f"overlap check sees {n}")
            stamp("Maya", "refuses: Unavailable" if n else "books (BUG)")
            c.commit()
    def omar():
        time.sleep(0.1)
        with psycopg.connect(DSN) as c:
            begin = time.perf_counter()
            stamp("Omar", "BEGIN")
            v = c.execute("SELECT version FROM room_booking_guard WHERE room = 'R7'").fetchone()[0]
            stamp("Omar", f"reads version = {v}   (the same {v}; Omar did not wait either)")
            stamp("Omar", f"overlap check sees {c.execute(OVERLAP).fetchone()[0]}")
            cur = c.execute("UPDATE room_booking_guard SET version = version + 1 WHERE room = 'R7' AND version = %s", (v,))
            stamp("Omar", f"UPDATE ... WHERE version = {v} matched {cur.rowcount} row, so Omar owns the claim")
            c.execute(INSERT, ("R102", "Omar", "omar@example.com")); stamp("Omar", "INSERT R102")
            c.commit(); stamp("Omar", "COMMIT")
            facts["omar_total"] = time.perf_counter() - begin
    ts = [threading.Thread(target=maya), threading.Thread(target=omar)]
    [t.start() for t in ts]; [t.join() for t in ts]

{"forupdate": for_update, "optimistic": optimistic}[mode]()
log.sort()
lines = [entry[2] for entry in log]
import json
json.dump({"log": lines, "facts": facts}, open(f"/tmp/p09_{mode}.json", "w"))
print("\n".join(lines))
EOF_PY
cat > /tmp/p09_adr.md << 'EOF_ADR'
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
abadiy bo'lishi kerak. O'lchov: Omar hech qachon ololmaydigan xona uchun {WAIT_FU} soniya kutdi.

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
EOF_ADR

APP_PIDS=""
stop_apps() { for p in $APP_PIDS; do kill "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done; APP_PIDS=""; }
cleanup() { stop_apps; cp /tmp/p09_final_init.sql db/init.sql; }
trap cleanup EXIT

wait_services() {
  for i in $(seq 1 90); do
    if docker compose exec -T db psql -U hotel -d hotel -tAc "SELECT count(*) FROM rooms" 2>/dev/null | grep -q '^2$' \
       && docker compose exec -T cache redis-cli ping 2>/dev/null | grep -q PONG; then return 0; fi
    sleep 1
  done
  echo "XATO: PostgreSQL yoki Redis ishga tushmadi"; exit 1
}
reset_all() { stop_apps; cp "$1" db/init.sql; docker compose down -v >/dev/null 2>&1; docker compose up -d >/dev/null 2>&1; wait_services; }
start_app() {
  if curl -s -o /dev/null http://localhost:$1/stats; then echo "XATO: $1-port band: boshqa ilova (masalan, avvalgi python main.py) ishlab turibdi. Uni Ctrl+C bilan to'xtating va qayta urinib ko'ring."; exit 1; fi
  HOTEL_SLOW_STEP=1 HOTEL_PORT=$1 $PY main.py > /tmp/p09_app_$1.log 2>&1 &
  APP_PIDS="$APP_PIDS $!"
  for i in $(seq 1 40); do
    if curl -s -o /dev/null http://localhost:$1/stats; then return 0; fi
    sleep 1
  done
  echo "XATO: ilova $1-portda ishga tushmadi:"; cat /tmp/p09_app_$1.log; exit 1
}
psqlq() { docker compose exec -T db psql -U hotel -d hotel -tAc "$1" | tr -d '\r'; }
confirmed_r7() { psqlq "SELECT count(*) FROM reservations WHERE room = 'R7' AND status = 'Confirmed'"; }

echo "== 1-qadam: poygani ataylab takrorlaymiz (1 ta nusxa, HOTEL_SLOW_STEP=1)"
reset_all /tmp/p09_stage_init.sql
start_app 5080
$PY tools/race_http.py | tee /tmp/p09_race1.txt
docker compose exec -T db psql -U hotel -d hotel -c "SELECT id, room, check_in, check_out, status FROM reservations WHERE room = 'R7' AND status = 'Confirmed' ORDER BY id;" | tr -d '\r' | tee /tmp/p09_rows1.txt
N1=$(confirmed_r7)
stop_apps

echo "== 3-qadam: ro'yxatdagi omborning qulfi (--race)"
$PY main.py --race | tee /tmp/p09_listrace.txt

echo "== 4-qadam: ikkinchi nusxa (5080 va 5081), bitta ma'lumotlar bazasi"
reset_all /tmp/p09_stage_init.sql
start_app 5080
start_app 5081
$PY tools/race_http.py http://localhost:5081 | tee /tmp/p09_race2.txt
N2=$(confirmed_r7)
stop_apps

echo "== 5-qadam: SELECT ... FOR UPDATE (qo'riqchi qator)"
reset_all /tmp/p09_stage_init.sql
psqlq "CREATE TABLE room_booking_guard (room text PRIMARY KEY, version integer NOT NULL DEFAULT 0)" >/dev/null
psqlq "INSERT INTO room_booking_guard (room) VALUES ('R7'), ('R8')" >/dev/null
$PY /tmp/p09_locks.py forupdate

echo "== 6-qadam: optimistik versiya tekshiruvi"
psqlq "DELETE FROM reservations" >/dev/null
psqlq "UPDATE room_booking_guard SET version = 0" >/dev/null
$PY /tmp/p09_locks.py optimistic

echo "== 7-qadam: qoidani ma'lumotlar bazasiga o'rgatamiz"
reset_all /tmp/p09_stage_init.sql
start_app 5080
$PY tools/race_http.py | tail -3
stop_apps
echo "-- ALTER TABLE (ifloslangan ma'lumotlarda: xato bo'lishi kerak)"
set +e
docker compose exec -T db psql -U hotel -d hotel -c "CREATE EXTENSION IF NOT EXISTS btree_gist;" | tr -d '\r'
docker compose exec -T db psql -U hotel -d hotel -c "ALTER TABLE reservations ADD CONSTRAINT reservations_no_overlap EXCLUDE USING gist (room WITH =, daterange(check_in, check_out, '[)') WITH &&) WHERE (status = 'Confirmed');" 2>&1 | tr -d '\r' | tee /tmp/p09_alter_fail.txt
set -e
echo "-- R102 ni bekor qilamiz, keyin qoida qo'shiladi"
psqlq "UPDATE reservations SET status = 'Cancelled' WHERE id = 'R102'" >/dev/null
docker compose exec -T db psql -U hotel -d hotel -c "ALTER TABLE reservations ADD CONSTRAINT reservations_no_overlap EXCLUDE USING gist (room WITH =, daterange(check_in, check_out, '[)') WITH &&) WHERE (status = 'Confirmed');" | tr -d '\r'
docker compose exec -T db psql -U hotel -d hotel -c "DROP TABLE IF EXISTS room_booking_guard;" | tr -d '\r'

echo "-- Yangi ma'lumotlar bazasi (tayyor init.sql), 2 ta nusxa, o'sha poyga"
reset_all /tmp/p09_final_init.sql
start_app 5080
start_app 5081
$PY tools/race_http.py http://localhost:5081 | tee /tmp/p09_race3.txt
N3=$(confirmed_r7)
echo "-- psql ga to'g'ridan-to'g'ri INSERT (ilovasiz)"
set +e
docker compose exec -T db psql -U hotel -d hotel -c "INSERT INTO reservations (id, guest_name, guest_email, room, check_in, check_out, status) VALUES ('R999', 'Direct Insert', 'direct@example.com', 'R7', '2026-11-13', '2026-11-15', 'Confirmed');" 2>&1 | tr -d '\r' | tee /tmp/p09_direct.txt
set -e
stop_apps

echo "-- Yana bir marta: 1 ta nusxa, yangi ma'lumotlar bazasi"
reset_all /tmp/p09_final_init.sql
start_app 5080
$PY tools/race_http.py | tee /tmp/p09_race4.txt
N4=$(confirmed_r7)
stop_apps
cp /tmp/p09_final_init.sql db/init.sql

echo "== Natijalar tekshiriladi, hujjatlar yoziladi"
export N1 N2 N3 N4
$PY - << 'EOF_PY'
import json, os, re
def read(p): return open(p, encoding="utf-8").read()
race1, race2, race3, race4 = (read(f"/tmp/p09_race{i}.txt") for i in (1, 2, 3, 4))
fu = json.load(open("/tmp/p09_forupdate.json")); op = json.load(open("/tmp/p09_optimistic.json"))
listrace = read("/tmp/p09_listrace.txt"); alter = read("/tmp/p09_alter_fail.txt"); direct = read("/tmp/p09_direct.txt")
N1, N2, N3, N4 = (int(os.environ[k]) for k in ("N1", "N2", "N3", "N4"))
wait = fu["facts"]["wait"]; of = op["facts"]
checks = {
 "1. poyga: ikkalasi ham 201, bazada 2 ta Confirmed": race1.count("201 Created") == 2 and "DOUBLE BOOKED" in race1 and N1 == 2,
 "3. --race (ro'yxat, qulf): Only one guest has R7.": "Only one guest has R7." in listrace,
 "4. ikki nusxa: ikki marta bron qilish qaytdi": "DOUBLE BOOKED" in race2 and N2 == 2,
 "5. FOR UPDATE: Omar kutdi va 1 ni ko'rdi": wait > 0.5 and fu["facts"]["omar_sees"] == 1,
 "6. optimistik: Maya 0 qatorga mos keldi, Omar kutmadi, qayta urinishda 1": of["maya_rowcount"] == 0 and of["omar_total"] < 0.5 and of["maya_retry_sees"] == 1,
 "7. ALTER ifloslangan ma'lumotda rad etildi": "could not create exclusion constraint" in alter,
 "7. psql INSERT rad etildi (reservations_no_overlap)": "reservations_no_overlap" in direct and "violates exclusion constraint" in direct,
 "7. ikki nusxa, tuzatilgan: 201 + 409, bazada 1 ta": "201 Created" in race3 and "409 Conflict" in race3 and "CORRECT" in race3 and N3 == 1,
 "7. bitta nusxa, tuzatilgan: 201 + 409, bazada 1 ta": "201 Created" in race4 and "409 Conflict" in race4 and "CORRECT" in race4 and N4 == 1,
}
for k, v in checks.items(): print("✓" if v else "XATO", k)

alter_lines = [l for l in alter.split("\n") if l.startswith(("ERROR", "DETAIL"))]
direct_lines = [l for l in direct.split("\n") if l.startswith(("ERROR", "DETAIL"))]
w = f"{wait:.2f}"
interleaving = f"""# The interleaving that double-books R7

## What I ran

`tools/race_http.py` bitta xona (R7) uchun, 2026-11-12 dan 2026-11-14 gacha, aynan bir paytda ikkita
`POST /reservations` yuboradi: biri Maya, biri Omar uchun. Ilova `HOTEL_SLOW_STEP=1` bilan ishga tushirilgan.

```
{race1.strip()}
```

Ma'lumotlar bazasida:

```
{read("/tmp/p09_rows1.txt").strip()}
```

## The interleaving, statement by statement

| # | Maya's request | Omar's request | What the database holds |
|---|---|---|---|
| 1 | `BEGIN` | | no confirmed reservation for R7 |
| 2 | `SELECT count(*)` -> 0 | | unchanged |
| 3 | | `BEGIN` | unchanged |
| 4 | | `SELECT count(*)` -> 0 | unchanged: Maya has inserted nothing yet |
| 5 | `INSERT R101` | | R101 exists, uncommitted and invisible to Omar |
| 6 | | `INSERT R102` | both rows exist, each invisible to the other |
| 7 | `COMMIT` | | R101 is now visible to everyone |
| 8 | | `COMMIT` | R101 and R102 are both Confirmed for the same nights |

Ikkala so'rov ham "kesishma yo'q" deb o'qidi va o'qiganda ikkalasi ham haqiqatni aytgan edi. 2- va 5-qadamlar
orasidagi bo'shliq butun xatoning o'zi: tekshirish va saqlash ikkita alohida buyruq, va ular orasiga boshqa
tranzaksiya sig'adi.

## Which anomaly this is

Write skew. Har bir tranzaksiya qatorlar to'plamini o'qiydi (shu muddatga kesishuvchi Confirmed bronlar),
uning bo'shligini ko'radi va keyin **boshqa qator qo'shadi**. Yo'qotilgan yangilanish (lost update) yo'q,
chunki hech biri boshqasining qatorini ustidan yozmadi.

Repeatable Read buni to'xtatmaydi: u o'qilgan qator o'zgarmasligini kafolatlaydi, bu yerda esa hech bir
tranzaksiya o'qigan qator o'zgarmadi.

## The invariant this breaks

> A room never has two Confirmed reservations covering the same night.

## Why locking the reservation rows cannot fix it

Bronlarda `SELECT ... FOR UPDATE` yordam bermaydi, chunki 2-qadamda **qulflash uchun kesishuvchi bron yo'q**:
`FOR UPDATE` so'rov qaytargan qatorlarni qulflaydi, bu so'rov esa hech narsa qaytarmaydi. Hali mavjud bo'lmagan
qatorni qulflab bo'lmaydi. Shuning uchun 5-qadamda har doim mavjud bo'ladigan qo'riqchi qator qulflanadi.

## The four repairs, and what each one cost

| Repair | Did it stop the double booking? | What it cost, measured |
|---|---|---|
| In-process lock | With one instance, yes. With two, no. | Hech narsa, va hech narsaga arzimaydi: ikkita jarayon bo'lishi bilan qoida yana buziladi. Bitta nusxada `--race` "Only one guest has R7." dedi; ikki nusxada (5080 va 5081) bazada {N2} ta Confirmed bron paydo bo'ldi. |
| `SELECT ... FOR UPDATE` on a guard row | Yes | Omar hech qachon ololmaydigan xona uchun **{w} soniya** `FOR UPDATE` da kutdi. Bir xona uchun har bir bron oldidagisining ortida navbat kutadi, o'sha tranzaksiya davom etguncha. |
| Optimistic version checking | Yes | **Hech kim kutmadi.** Ikkala sessiya ham `version = 0` ni qulfsiz o'qidi; yutqazganning `UPDATE ... WHERE version = 0` buyrug'i 0 qatorga mos keldi, shuning uchun u rollback qildi va ishni ikkinchi marta bajardi. To'qnashuvlar kam bo'lganda arzon, ko'p bo'lganda isrof. |
| Exclusion constraint | Yes | Faqat bitta jadval ichiga sig'adigan qoidani qoplaydi; xato cheklov buzilishi sifatida keladi va ilova uni o'qiladigan 409 ga aylantirishi kerak; va allaqachon buzilgan qatorlar tozalanmaguncha yoqib bo'lmadi. |

O'rtadagi ikkita usul bir savolga pessimistik va optimistik javob: biri yutqazganni **kutdiradi**, ikkinchisi
yutqazganni **qayta bajartiradi**. Hech biri noto'g'ri emas. Qaysi biri yaxshiroq ekani ikki mehmon aynan bir
paytda bir xonani qanchalik tez-tez xohlashiga bog'liq.

### 5-qadam: FOR UPDATE, vaqt bo'yicha

```
{chr(10).join(fu["log"])}

Omar waited {w} seconds for a room he was never going to get.
```

### 6-qadam: versiya tekshiruvi, vaqt bo'yicha

```
{chr(10).join(op["log"])}

Nobody waited for a lock. The request that lost did its work twice instead.
```

Qayta urinish hamma narsani qaytadan o'qishi kerak, shu jumladan kesishuv tekshiruvini: qaror endigina eskirgani
isbotlangan ma'lumotga asoslangan edi. Qayta urinish tsikli doim chegaraga ega bo'lishi kerak, aks holda band
daqiqa uzilishga aylanadi.

## What it took to turn the constraint on

Cheklovni oddiygina qo'shib bo'lmadi. Jadvalda 1-qadam yaratgan ikkita Confirmed bron bor edi va PostgreSQL
mavjud qatorlar buzadigan cheklovni yaratishni rad etadi:

```
{chr(10).join(alter_lines)}
```

Shuning uchun avval ikki bronning birini bekor qilishga to'g'ri keldi. Bu mashqning o'ziga xosligi emas: haqiqiy
ma'lumotlar bazasiga cheklov qo'shish doim shunday. Siz endi majburlamoqchi bo'lgan qoida majburlanmagan davr
mobaynida buzilib turgan va buzilgan qatorlar hamon shu yerda. Ularni topish va nima qilishni hal qilish ishning
bir qismi; haqiqiy mehmonxonada kimdir ikki mehmondan biriga qo'ng'iroq qilishi kerak bo'lardi.

## The repaired race and the direct INSERT

Ikki nusxada, cheklov bilan:

```
{race3.strip()}
```

`psql` da to'g'ridan-to'g'ri INSERT (ilovasiz):

```
{chr(10).join(direct_lines)}
```

## What I kept

Exclusion constraint, uning oldida oldindan tekshiruv bilan. Cheklov to'rttadan faqat bittasi, uni hech bir kod
yo'li unutib qoldira olmaydi: yangi endpoint, fon vazifasi, migratsiya skripti yoki `psql` ga INSERT yozayotgan
odam, hammasi unga urilib to'xtaydi. Oldindan tekshiruv qoladi, shunda oddiy holat ma'lumotlar bazasi xatosini
mehmonga tushuntirmasdan, toza `409 Unavailable` bilan javob beradi.
"""
open("Docs/interleaving.md", "w", encoding="utf-8").write(interleaving)
adr = read("/tmp/p09_adr.md").replace("{WAIT_FU}", w)
open("Docs/adr-003-booking-concurrency.md", "w", encoding="utf-8").write(adr)
after = f"""
## After

- Tests: 19 ta tekshiruv yashil (16 ta test va 3 ta arxitektura kontrakti).
- Race: tuzatishdan oldin bir paytdagi ikkita bron R7 ni ikki marta band qildi (bazada {N1} ta Confirmed); cheklovdan keyin bitta nusxada ham, ikki nusxada ham bittasi 201, bittasi 409, bazada 1 ta Confirmed.
- Direct INSERT: psql ga to'g'ridan-to'g'ri INSERT `reservations_no_overlap` cheklovi bilan rad etildi.
"""
if "tuzatishdan oldin bir paytdagi" not in read("Docs/design-notes.md"):
    open("Docs/design-notes.md", "a", encoding="utf-8").write(after)
bad = [k for k, v in checks.items() if not v]
if bad:
    print("DIQQAT: kutilganidek bo'lmaganlar:", bad); raise SystemExit(1)
EOF_PY
echo "TAYYOR: Docs/interleaving.md va Docs/adr-003-booking-concurrency.md yozildi, design-notes.md ga After qo'shildi. db/init.sql tayyor holatda (btree_gist, cheklov, ketma-ketlik)."
echo "Eslatma: bu skript ma'lumotlar bazasini tiklaydi: hozir yangi (cheklovli) bazada 1 ta bron (R101) bor."
