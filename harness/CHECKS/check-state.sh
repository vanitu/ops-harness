#!/usr/bin/env bash
# check-state.sh — панель покрытия честная и полная.
#
# PASS: все домены присутствуют, уровень 0–3, у уровня 0 заполнено «Что нужно»,
#       в журнале изменений уровня есть хотя бы одна строка.
set -u

# Каталог инстанса (данные). Задаётся OPS_DATA; иначе — текущий каталог, если в нём STATE.md.
ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$(dirname "$0")/../.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA на каталог с STATE.md"; exit 1; }
ST="$ROOT/STATE.md"
fail=0

[ -f "$ST" ] || { echo "FAIL: нет STATE.md"; exit 1; }

DOMAINS="ASSETS/hosts ASSETS/net ASSETS/services ASSETS/accounts ASSETS/people INCIDENTS REGISTRY BACKUPS VENDORS PLANS WORKS CHECKS"

for dom in $DOMAINS; do
  line="$(awk -F'|' -v d="\`$dom\`" 'index($2, d) {print; exit}' "$ST")"
  if [ -z "${line:-}" ]; then
    echo "FAIL: домен $dom отсутствует в STATE.md"
    fail=1
    continue
  fi
  lvl="$(printf '%s' "$line" | awk -F'|' '{gsub(/[[:space:]]/, "", $3); print $3}')"
  case "${lvl:-}" in
    0|1|2|3) ;;
    *) echo "FAIL: $dom — уровень '$lvl' не из 0–3"; fail=1; continue ;;
  esac
  need="$(printf '%s' "$line" | awk -F'|' '{print $5}' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
  if [ "$lvl" = "0" ] && [ -z "${need:-}" ]; then
    echo "FAIL: $dom на уровне 0, но не сказано, что нужно"
    fail=1
  fi
done

if ! grep -qE '^\|[[:space:]]*[0-9]{4}-[0-9]{2}-[0-9]{2}[[:space:]]*\|' "$ST"; then
  echo "FAIL: в журнале изменений уровня нет ни одной строки"
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "PASS: STATE.md согласован (доменов: $(printf '%s\n' $DOMAINS | grep -c .))"
  exit 0
fi
exit 1
