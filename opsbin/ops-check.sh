#!/usr/bin/env bash
# ops-check.sh — прогоняет все проверки harness и собирает панель.
#
#   opsbin/ops-check.sh <инстанс>      (или OPS_DATA=<инстанс>)
#
# Вывод — в <инстанс>/CHECKS/_results/YYYY-MM-DD-check.md, затем INDEX.md.
# Код возврата 1, если хоть одна проверка FAIL.
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${OPS_DATA:-${1:-}}"
if [ -z "$DATA" ]; then
  for c in "$PWD" "$(cd "$HERE/.." && pwd)"; do
    [ -f "$c/STATE.md" ] && DATA="$c" && break
  done
fi
[ -n "$DATA" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA" >&2; exit 1; }
[ -f "$DATA/STATE.md" ] || { echo "FAIL: $DATA не инстанс (нет STATE.md)" >&2; exit 1; }
DATA="$(cd "$DATA" && pwd)"
mkdir -p "$DATA/CHECKS/_results"

out="$DATA/CHECKS/_results/$(date +%Y-%m-%d-%H%M)-check.md"
pass=0; fail=0; n=0
{
  echo "# Прогон проверок — $(date '+%Y-%m-%d %H:%M')"
  echo
} > "$out"

for chk in "$HERE"/harness/CHECKS/check-*.sh; do
  [ -f "$chk" ] || continue
  n=$((n + 1))
  name="$(basename "$chk")"
  res="$(OPS_DATA="$DATA" bash "$chk" 2>&1)"
  rc=$?
  if [ "$rc" -eq 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); fi
  printf '## %s\n\n```\n%s\n```\n\n' "$name" "$res" >> "$out"
done

printf -- '---\nИтог: %s PASS / %s FAIL (проверок: %s), %s\n' \
  "$pass" "$fail" "$n" "$(date '+%Y-%m-%d %H:%M')" >> "$out"

OPS_DATA="$DATA" bash "$HERE/harness/CHECKS/gen-index.sh" >/dev/null || true
tail -1 "$out"
[ "$fail" -eq 0 ]
