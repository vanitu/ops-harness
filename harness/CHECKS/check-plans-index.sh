#!/usr/bin/env bash
# check-plans-index.sh — панель планов совпадает с папками планов.
#
# PASS: у каждой папки PLANS/P-NNN-*/ есть PLAN.md и строка в _index.md;
#       каждая ссылка P-NNN из панели ведёт в существующую папку;
#       строк в панели не больше 30.
#
# Строки внутри ```-блоков не считаются: в шаблоне панели там живёт пример.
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
PLANS="$ROOT/PLANS"
IDX="$PLANS/_index.md"
fail=0

[ -f "$IDX" ] || { echo "FAIL: нет PLANS/_index.md"; exit 1; }

if ! ls -d "$PLANS"/P-*/ >/dev/null 2>&1; then
  echo "PASS: планов нет"
  exit 0
fi

# строки панели вне код-блоков
rows() { awk '/^[[:space:]]*```/ {f=!f; next} !f && /^[[:space:]]*P-[0-9][0-9][0-9]([[:space:]]|$)/ {print}' "$IDX"; }

# папка плана по ID (P-001 или P-001-<слаг>)
plan_dir() {
  for d in "$PLANS/$1" "$PLANS/$1"-*/; do
    [ -d "$d" ] && { printf '%s' "$d"; return 0; }
  done
  return 1
}

for d in "$PLANS"/P-*/; do
  [ -d "$d" ] || continue
  dir="$(basename "$d")"
  id="$(printf '%s' "$dir" | sed -E 's/^(P-[0-9]{3}).*/\1/')"
  if [ "$id" = "$dir" ]; then
    echo "FAIL: папка $dir не по шаблону P-NNN-<слаг>"
    fail=1
  fi
  [ -f "$d/PLAN.md" ] || { echo "FAIL: $dir без PLAN.md"; fail=1; }
  if ! rows | grep -qE "^[[:space:]]*$id([[:space:]]|$)"; then
    echo "FAIL: $id нет в PLANS/_index.md"
    fail=1
  fi
done

for id in $(rows | grep -oE 'P-[0-9]{3}' | sort -u); do
  if ! plan_dir "$id" >/dev/null; then
    echo "FAIL: _index.md ссылается на $id, папки нет"
    fail=1
  fi
done

n="$(rows | grep -c . || true)"
n="${n:-0}"
if [ "$n" -gt 30 ]; then
  echo "FAIL: строк в панели $n (>30) — старое пора в _index-archive.md"
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "PASS: панель планов согласована (строк: $n)"
  exit 0
fi
exit 1
