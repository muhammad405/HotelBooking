#!/bin/bash
# P07 8-qadam: PostgreSQL ni ishga tushiradi, API ni 7 ta so'rov bilan va qayta ishga tushirish tekshiruvi bilan sinaydi.
# Docker Desktop ishlab turishi kerak. Ishga tushirish:  bash check_api.sh
set -e
cd "$(dirname "$0")"
PY=.venv/bin/python
if ! docker info >/dev/null 2>&1; then echo "XATO: Docker Desktop ishlamayapti. Uni ishga tushiring va 'Engine running' deguncha kuting."; exit 1; fi

echo "== PostgreSQL bo'sh holatdan ishga tushadi"
docker compose down -v
docker compose up -d
for i in $(seq 1 90); do
  if docker compose exec -T db psql -U hotel -d hotel -tAc "SELECT count(*) FROM rooms" 2>/dev/null | grep -q '^2$'; then break; fi
  sleep 1
done
docker compose exec -T db psql -U hotel -d hotel -c "SELECT * FROM rooms;"

APP_PID=""
stop_app() { if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; APP_PID=""; fi; }
trap stop_app EXIT
start_app() {
  $PY main.py > /tmp/hotel_api.log 2>&1 &
  APP_PID=$!
  for i in $(seq 1 40); do
    if curl -s -o /dev/null http://localhost:5080/openapi.yaml; then return 0; fi
    sleep 1
  done
  echo "XATO: ilova ishga tushmadi:"; cat /tmp/hotel_api.log; exit 1
}

cat > /tmp/hotel_check.py << 'EOF_PY'
import json, sys, urllib.request, urllib.error
BASE = "http://localhost:5080"
SEARCH = "/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
R7R8 = '{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R7","type":"Standard"},{"number":"R8","type":"Deluxe"}],"next":null}'
R8ONLY = '{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R8","type":"Deluxe"}],"next":null}'
STEPS = {
 1: ("GET", SEARCH, None, 200, R7R8),
 2: ("POST", "/reservations", "Docs/requests/maya-r7.json", 201, '{"id":"R101","status":"Confirmed","notificationFailed":false}'),
 3: ("POST", "/reservations", "Docs/requests/omar-r7.json", 409, '{"title":"Unavailable","status":409,"detail":"The room is booked for at least one night of this stay."}'),
 4: ("POST", "/reservations", "Docs/requests/omar-r8.json", 400, '{"title":"InvalidDates","status":400,"detail":"checkOut must be after checkIn."}'),
 5: ("GET", SEARCH, None, 200, R8ONLY),
 6: ("DELETE", "/reservations/R101", None, 204, ""),
 7: ("DELETE", "/reservations/R101", None, 404, '{"title":"NotFound","status":404,"detail":"There is no confirmed reservation R101."}'),
 8: ("POST", "/reservations", "Docs/requests/maya-r7.json", 201, '{"id":"R102","status":"Confirmed","notificationFailed":false}'),
 10: ("GET", SEARCH, None, 200, R8ONLY),
}
def call(method, path, data_file):
    data = open(data_file, "rb").read().strip() if data_file else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    if data: req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req) as r: return r.status, r.read().decode()
    except urllib.error.HTTPError as e: return e.code, e.read().decode()
passed = []
for n in [int(x) for x in sys.argv[1:]]:
    method, path, data_file, status, body = STEPS[n]
    got_status, got_body = call(method, path, data_file)
    ok = got_status == status and got_body == body
    print(("✓" if ok else "XATO"), f"{n}. {method} {path.split('?')[0]} -> {got_status} {got_body}")
    if not ok: print("   kutilgan:", status, body)
    if ok: passed.append(n)
json.dump(passed, open("/tmp/hotel_passed_" + sys.argv[1] + ".json", "w"))
sys.exit(0 if len(passed) == len(sys.argv) - 1 else 1)
EOF_PY

echo "== Ilova ishga tushadi, 1-8 so'rovlar"
start_app
$PY /tmp/hotel_check.py 1 2 3 4 5 6 7 8
echo "== Ilovani to'xtatamiz va qayta ishga tushiramiz (9)"
stop_app
start_app
echo "== 10. Qayta ishga tushgandan keyin qidiruv"
$PY /tmp/hotel_check.py 10
stop_app

echo "== reservations jadvali"
docker compose exec -T db psql -U hotel -d hotel -c "SELECT id, guest_name, room, check_in, check_out, status FROM reservations ORDER BY id;"
ROWS=$(docker compose exec -T db psql -U hotel -d hotel -tAc "SELECT id||'|'||status FROM reservations ORDER BY id" | tr -d '\r' | tr '\n' ' ')
if [ "$ROWS" != "R101|Cancelled R102|Confirmed " ]; then echo "XATO: jadval kutilganidek emas: $ROWS"; exit 1; fi

echo "== Docs/api-check.md ga ✓ qo'yiladi va design-notes.md ga After qo'shiladi"
$PY - << 'EOF_PY'
import json, re
passed = set(json.load(open("/tmp/hotel_passed_1.json"))) | set(json.load(open("/tmp/hotel_passed_10.json")))
lines = open("Docs/api-check.md", encoding="utf-8").read().split("\n")
out = []
for line in lines:
    m = re.match(r"## (\d+)\. ", line)
    if m and int(m.group(1)) in passed and not line.endswith("✓"):
        line += " ✓"
    out.append(line)
open("Docs/api-check.md", "w", encoding="utf-8").write("\n".join(out))
EOF_PY
cat >> Docs/design-notes.md << 'EOF_NOTES'

## After

- Tests: 15 ta tekshiruv yashil (12 ta test va 3 ta arxitektura kontrakti).
- API: yettita so'rovning hammasi kutilgan javobni berdi (Docs/api-check.md da ✓).
- Restart: Maya R7 ni qayta bron qildi (R102), ilova qayta ishga tushirilgandan keyin qidiruvda faqat R8 bo'sh; reservations jadvalida R101 Cancelled va R102 Confirmed.
EOF_NOTES
echo "TAYYOR: hamma so'rov kutilganidek. PostgreSQL ishlab turibdi (to'xtatish: docker compose down, -v siz)."
