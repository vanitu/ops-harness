#!/usr/bin/env bash
# 001-init.sh — схема 1: инстанс содержит все обязательные каталоги и файлы.
# Идемпотентен: недостающее создаёт, существующее не переписывает.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${OPS_DATA:-}"
[ -n "$DATA" ] || { echo "FAIL: OPS_DATA не задан" >&2; exit 1; }
DATA="$(cd "$DATA" && pwd)"

mkdir -p "$DATA"/ASSETS/hosts "$DATA"/ASSETS/net "$DATA"/ASSETS/services \
         "$DATA"/ASSETS/accounts "$DATA"/ASSETS/people \
         "$DATA"/INCIDENTS "$DATA"/REGISTRY "$DATA"/BACKUPS "$DATA"/VENDORS \
         "$DATA"/PLANS "$DATA"/WORKS "$DATA"/WORKS/_done \
         "$DATA"/REPORTS "$DATA"/REPORTS/_digests "$DATA"/CHANGES \
         "$DATA"/RUNBOOKS "$DATA"/CHECKS/_results "$DATA"/INBOX \
         "$DATA"/INBOX/_triaged "$DATA"/_templates "$DATA"/_archive

[ -f "$DATA/LOCAL.md" ] || cp "$HERE/harness/_skeleton/LOCAL.md" "$DATA/LOCAL.md"
[ -f "$DATA/_deleted.log" ] || : > "$DATA/_deleted.log"

echo "001-init: структура инстанса на месте"
