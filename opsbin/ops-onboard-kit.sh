#!/usr/bin/env bash
# ops-onboard-kit.sh — собрать комплект онбординга Windows-машины.
#
#   opsbin/ops-onboard-kit.sh <host-id> [--with ssh,notify,inventory] [--out <каталог>]
#
# Что делает: берёт публичный ключ машины из ~/.ops-keys и шаблоны из
# harness/share/windows-onboarding, подставляет id хоста и параметры, считает
# контрольные суммы. В комплект попадает ТОЛЬКО публичный ключ.
#
# Результат по умолчанию: ~/.hermes/cache/scratch/onboard/<host-id>/
# Дальше комплект отдаётся на машину (HTTP/scp/USB) и запускается onboard.bat
# от администратора.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
KEYS_DIR="${OPS_KEYS_DIR:-$HOME/.ops-keys}"
SRC="$HERE/harness/share/windows-onboarding"

HOST=""; WITH="ssh,notify,inventory"; OUT=""; MSI_MODE="auto"
while [ $# -gt 0 ]; do
  case "$1" in
    --with) WITH="$2"; shift 2 ;;
    --out)  OUT="$2"; shift 2 ;;
    --no-msi) MSI_MODE="off"; shift ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *)  HOST="$1"; shift ;;
  esac
done

[ -n "$HOST" ] || { echo "usage: ops-onboard-kit.sh <host-id> [--with …] [--out …]" >&2; exit 2; }
[ -d "$SRC" ] || { echo "FAIL: нет $SRC" >&2; exit 1; }
PUB="$KEYS_DIR/fleet.pub"
[ -f "$PUB" ] || { echo "FAIL: нет ключа парка $PUB — сначала opsbin/ops-keygen.sh" >&2; exit 1; }

OUT="${OUT:-$HOME/.hermes/cache/scratch/onboard/$HOST}"
rm -rf "$OUT"; mkdir -p "$OUT"

PUBKEY="$(tr -d '\n' < "$PUB")"
VERSION="$(sed -n 's/^harness=//p' "$HERE/VERSION")"

cp "$SRC/onboard.bat" "$SRC/notify.ps1" "$OUT/"
sed -e "s|@@HOST_ID@@|$HOST|g" \
    -e "s|@@PUBKEY@@|$PUBKEY|g" \
    -e "s|@@WITH@@|$WITH|g" \
    -e "s|@@KIT_VERSION@@|$VERSION|g" \
    "$SRC/onboard.ps1" > "$OUT/onboard.ps1"

MSI_NOTE="OpenSSH ставится из Windows Update (может занять десятки минут)."

if [ "$MSI_MODE" = "auto" ]; then
  msi_path="$(ls -1 "$HERE"/vendor/OpenSSH-Win64-*.msi 2>/dev/null | sort | tail -1 || true)"
  if [ -n "$msi_path" ]; then
    cp "$msi_path" "$OUT/"
    MSI_NOTE="OpenSSH ставится из MSI рядом с onboard.bat ($(basename "$msi_path")), Windows Update не нужен."
    echo "→ в комплект добавлен $(basename "$msi_path")"
  else
    MSI_NOTE="MSI рядом нет (vendor/OpenSSH-Win64-*.msi): OpenSSH ставится из Windows Update, это может занять десятки минут."
  fi
fi

# Windows: .bat обязан быть с CRLF, иначе cmd рвёт блоки if (...); .ps1 для
# PowerShell 5.1 — UTF-8 с BOM, иначе кириллица читается как ANSI и скрипт падает.
crlf() { awk '{ sub(/\r$/,""); printf "%s\r\n", $0 }' "$1" > "$1.crlf" && mv "$1.crlf" "$1"; }
bom()  { printf '\357\273\277' > "$1.bom" && cat "$1" >> "$1.bom" && mv "$1.bom" "$1"; }
crlf "$OUT/onboard.bat"
for f in "$OUT"/onboard.ps1 "$OUT"/notify.ps1; do crlf "$f"; bom "$f"; done

cat > "$OUT/README.txt" <<EOF
Комплект онбординга: $HOST
Версия harness: $VERSION
Шаги: $WITH
$MSI_NOTE

Как запускать:
  1. Правый клик по onboard.bat -> "Запустить от имени администратора".
  2. UAC -> Да. Дальше всё само, окно покажет итог.
  3. Если окно закрылось само или что-то упало: лог лежит в
     C:\ProgramData\ops\onboard-run.log (если каталог недоступен —
     %TEMP%\ops-onboard.log), в конце окно печатает его целиком.
     Проверка среды без установки:
     powershell -NoProfile -ExecutionPolicy Bypass -File .\onboard.ps1 -Doctor
  4. Если Windows не может скачать компонент OpenSSH: положи рядом
     OpenSSH-Win64-*.msi (Win32-OpenSSH с GitHub) и запусти onboard.bat снова —
     скрипт поставит из него.

Что ставится:
  - ssh: OpenSSH Server, локальный админ svc_ops, публичный ключ агента,
    sshd_config (только ключи), правило firewall на 22;
  - notify: папка C:\\ProgramData\\ops и задача ops-notify для текущего
    пользователя (показывает сообщение, когда агент его положит);
  - inventory: C:\\ProgramData\\ops\\facts.json.

Откат: onboard.bat --uninstall (снимает задачу, папку и ключ; sshd оставляет).

Секретов в комплекте нет: только публичный ключ.
EOF

( cd "$OUT" && shasum -a 256 * > SHA256SUMS 2>/dev/null || sha256sum * > SHA256SUMS )

echo "комплект: $OUT"
echo "шаги:     $WITH"
echo "ключ:     $PUBKEY" | cut -c1-60
echo "файлы:"; ls -1 "$OUT" | sed 's/^/  /'
