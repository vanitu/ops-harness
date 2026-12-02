#!/usr/bin/env bash
# check-links.sh — связи «план ↔ работы» согласованы в обе стороны.
#
# PASS: каждая работа с полем plan: P-NNN ссылается на существующий план и
#       упомянута в его PLAN.md; каждая работа, упомянутая в PLAN.md, существует
#       файлом в WORKS/.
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
WORKS="$ROOT/WORKS"
PLANS="$ROOT/PLANS"
fail=0

# папка плана по ID (P-001 или P-001-<слаг>)
plan_dir() {
  for d in "$PLANS/$1" "$PLANS/$1"-*/; do
    [ -d "$d" ] && { printf '%s' "$d"; return 0; }
  done
  return 1
}

if ! ls "$WORKS"/W-*.md >/dev/null 2>&1; then
  echo "PASS: работ нет"
  exit 0
fi

# работа -> план
for f in "$WORKS"/W-*.md; do
  [ -f "$f" ] || continue
  wid="$(basename "$f" .md | sed -E 's/^(W-[0-9]{3}).*/\1/')"
  pid="$(grep -m1 -E '^plan:[[:space:]]*P-[0-9]{3}' "$f" | grep -oE 'P-[0-9]{3}' || true)"
  [ -n "${pid:-}" ] || continue
  dir="$(plan_dir "$pid" || true)"
  if [ -z "$dir" ]; then
    echo "FAIL: $wid ссылается на $pid, папки плана нет"
    fail=1
    continue
  fi
  if ! grep -q "$wid" "$dir/PLAN.md" 2>/dev/null; then
    echo "FAIL: $wid указана в $pid, но в его PLAN.md не упомянута"
    fail=1
  fi
done

# план -> работы
for d in "$PLANS"/P-*/; do
  [ -d "$d" ] || continue
  pid="$(basename "$d")"
  [ -f "$d/PLAN.md" ] || continue
  for w in $(grep -oE 'W-[0-9]{3}' "$d/PLAN.md" | sort -u); do
    if ! ls "$WORKS/$w"-*.md >/dev/null 2>&1; then
      echo "FAIL: $pid упоминает $w, файла работы нет"
      fail=1
    fi
  done
done

if [ "$fail" -eq 0 ]; then
  echo "PASS: связи план ↔ работа согласованы"
  exit 0
fi
exit 1
