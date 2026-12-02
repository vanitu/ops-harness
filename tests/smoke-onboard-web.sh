#!/usr/bin/env bash
# дымовой прогон веб-формы на одноразовом инстансе.
# Ручной прогон, в selftest не входит (там свои сценарии на временных инстансах):
#   bash tests/smoke-onboard-web.sh
set -u
H="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/ops-web-smoke.XXXXXX")"
KEYS="$T/keys"; PINS="$T/pins.json"; INST="$T/inst"
OPS_KEYS_DIR="$KEYS" bash "$H/opsbin/ops-keygen.sh" >/dev/null 2>&1 || echo "keygen FAIL"
bash "$H/opsbin/ops-init.sh" "$INST" --no-git >/dev/null 2>&1 || echo "init FAIL"
PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')

echo "== pin new"
OPS_PINS="$PINS" bash "$H/opsbin/ops-pin.sh" new --for "Тест Тестович" --host demo-web --ttl 1 --port "$PORT" | tee "$T/pin.txt"
PIN=$(sed -n 's/^PIN: *//p' "$T/pin.txt" | tr -d ' ')
echo "PIN=[$PIN]"
echo "== list"; OPS_PINS="$PINS" bash "$H/opsbin/ops-pin.sh" list
echo "== права файла: $(stat -f '%Lp' "$PINS")"
grep -q "$PIN" "$PINS" && echo "!! PIN открытым текстом" || echo "ok: только хеш"

OPS_DATA="$INST" OPS_PINS="$PINS" OPS_KEYS_DIR="$KEYS" \
  bash "$H/opsbin/ops-onboard-web.sh" --port "$PORT" --bind 127.0.0.1 --idle 0 >"$T/srv.log" 2>&1 &
SRV=$!
for i in $(seq 1 60); do curl -fsS "http://127.0.0.1:$PORT/healthz" >/dev/null 2>&1 && break; sleep 0.2; done
echo "== healthz: $(curl -s "http://127.0.0.1:$PORT/healthz")"
echo "== / : $(curl -s "http://127.0.0.1:$PORT/" | grep -o 'PIN из 6 цифр' | head -1)"
echo "== /form без cookie: $(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/form")"
echo "== неверный PIN: $(curl -s -X POST -d 'pin=000000' "http://127.0.0.1:$PORT/auth" | grep -o 'Код не подошёл[^<]*' | head -1)"
echo "== верный PIN: $(curl -s -o /dev/null -w '%{http_code}' -c "$T/cj" -X POST -d "pin=$PIN" "http://127.0.0.1:$PORT/auth")"
echo "== /form: $(curl -s -b "$T/cj" "http://127.0.0.1:$PORT/form" | grep -o 'value="demo-web"' | head -1)"
curl -s -b "$T/cj" -X POST --data-urlencode "host=demo-web" --data-urlencode "person=Тест Тестович" \
  --data-urlencode "place=кухня" -d "notify=on" -d "inventory=on" "http://127.0.0.1:$PORT/kit" >"$T/done.html"
echo "== /kit: $(grep -o '/k/[A-Za-z0-9_-]*/onboard-demo-web.zip' "$T/done.html" | head -1)"
LINK=$(grep -o '/k/[A-Za-z0-9_-]*/onboard-demo-web.zip' "$T/done.html" | head -1)
curl -s "http://127.0.0.1:$PORT$LINK" -o "$T/kit.zip" -w '== zip: %{http_code} %{size_download} байт\n'
python3 - "$T/kit.zip" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = z.namelist()
print("== в архиве:", ", ".join(names))
print("== ключ в комплекте:", any("PRIVATE" in z.read(n).decode("utf-8","replace") for n in names if n.endswith((".ps1",".txt",".bat"))))
PY
echo "== заявка:"; ls "$INST/INBOX"; sed -n '1,8p' "$INST/INBOX"/*onboard-demo-web.md
echo "== повторный /kit: $(curl -s -o /dev/null -w '%{http_code}' -b "$T/cj" -X POST --data-urlencode 'host=demo-web' -d 'person=x' "http://127.0.0.1:$PORT/kit")"
echo "== чужой токен: $(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/k/aaaaaaaaaaaaaa/onboard-demo-web.zip")"
kill $SRV 2>/dev/null; wait $SRV 2>/dev/null
echo "== сервер:"; tail -6 "$T/srv.log"
echo "T=$T"
