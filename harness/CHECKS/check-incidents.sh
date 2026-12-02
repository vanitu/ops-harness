#!/usr/bin/env bash
# check-incidents.sh — инциденты закрыты по правилам: важность, статус, предотвращение повтора.
#
# PASS: у каждого инцидента severity из S1–S4, status из списка шаблона,
#       opened заполнен датой YYYY-MM-DD; у инцидента со status resolved|closed
#       раздел «Что предотвратит повтор» существует и не пуст.
set -u

# Каталог инстанса (данные). Задаётся OPS_DATA; иначе — текущий каталог, если в нём STATE.md.
ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$(dirname "$0")/../.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA на каталог с STATE.md"; exit 1; }
[ -f "$ROOT/STATE.md" ] || { echo "FAIL: $ROOT не инстанс (нет STATE.md)"; exit 1; }
fail=0

field() {
  grep -m1 -E "^$1:" "$2" 2>/dev/null \
    | sed -E "s/^$1:[[:space:]]*//; s/[[:space:]]*#.*$//; s/^\"//; s/\"$//" \
    | sed -E 's/[[:space:]]+$//'
}

for f in "$ROOT"/INCIDENTS/I-*.md; do
  [ -f "$f" ] || continue
  iid="$(field id "$f")"; [ -n "$iid" ] || iid="$(basename "$f" .md)"
  sev="$(field severity "$f")"
  case "$sev" in
    S1|S2|S3|S4) ;;
    *) echo "FAIL: $iid — severity '${sev:-нет}' не из S1|S2|S3|S4"; fail=1 ;;
  esac
  st="$(field status "$f")"
  case "$st" in
    open|investigating|monitoring|resolved) ;;
    *) echo "FAIL: $iid — status '${st:-нет}' не из open|investigating|monitoring|resolved"; fail=1 ;;
  esac
  opened="$(field opened "$f")"
  case "$opened" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]*) ;;
    *) echo "FAIL: $iid — opened '${opened:-нет}' не похож на дату YYYY-MM-DD"; fail=1 ;;
  esac
  case "$st" in
    resolved|closed)
      body="$(awk '/^## Что предотвратит повтор/ {f=1; next} /^## / {f=0} f' "$f" | grep -vE '^[[:space:]]*$' || true)"
      if [ -z "${body:-}" ]; then
        echo "FAIL: $iid ($st) — раздел «Что предотвратит повтор» пуст или отсутствует"
        fail=1
      fi ;;
  esac
done

if [ "$fail" -eq 0 ]; then
  echo "PASS: инциденты согласованы"
  exit 0
fi
exit 1
