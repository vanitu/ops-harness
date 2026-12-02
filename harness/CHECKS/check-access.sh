#!/usr/bin/env bash
# check-access.sh — доступ описан, секретов в дереве нет, переключатели на месте.
#
# PASS: в дереве нет приватных ключей; у каждой карточки хоста заполнен раздел
#       «Доступ»; в LOCAL.md есть change_requires_approval и target_root.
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

# 1. Приватные ключи и явные секреты в дереве
hits="$(grep -rIlE -- '-----BEGIN [A-Z ]*PRIVATE KEY-----' \
          "$ROOT" --include='*.md' --include='*.log' --include='*.sh' 2>/dev/null || true)"
if [ -n "${hits:-}" ]; then
  echo "FAIL: в дереве приватный ключ: $(printf '%s' "$hits" | tr '\n' ' ')"
  fail=1
fi
hits="$(grep -rIlE '^[[:space:]]*(password|passwd|secret|api_key|token)[[:space:]]*[:=][[:space:]]*[^<[:space:]]' \
          "$ROOT" --include='*.md' --include='*.log' 2>/dev/null || true)"
if [ -n "${hits:-}" ]; then
  echo "FAIL: похоже на секрет в дереве: $(printf '%s' "$hits" | tr '\n' ' ')"
  fail=1
fi

# 2. У каждого хоста описан доступ
for f in "$ROOT"/ASSETS/hosts/*.md; do
  [ -f "$f" ] || continue
  case "$(basename "$f")" in _index.md) continue ;; esac
  hid="$(basename "$f" .md)"
  body="$(awk '/^## Доступ/ {f=1; next} /^## / {f=0} f' "$f" | grep -vE '^[[:space:]]*$' || true)"
  if [ -z "${body:-}" ]; then
    echo "FAIL: hosts/$hid — раздел «Доступ» пуст"
    fail=1
  fi
  rb="$(grep -m1 -E '^rollback:' "$f" | sed -E 's/^rollback:[[:space:]]*//; s/[[:space:]]*#.*$//; s/^"//; s/"$//')"
  case "${rb:-}" in
    snapshot|image|config|none) ;;
    "") echo "FAIL: hosts/$hid — нет rollback: snapshot|image|config|none"
        fail=1 ;;
    *)  echo "FAIL: hosts/$hid — rollback '$rb' не из snapshot|image|config|none"
        fail=1 ;;
  esac
done

# 3. Переключатели контура на месте
if [ -f "$ROOT/LOCAL.md" ]; then
  for k in change_requires_approval target_root; do
    grep -qE "^$k:[[:space:]]*(yes|no)" "$ROOT/LOCAL.md" \
      || { echo "FAIL: LOCAL.md — нет переключателя $k: yes|no"; fail=1; }
  done
fi

if [ "$fail" -eq 0 ]; then
  echo "PASS: доступ описан, секретов в дереве нет"
  exit 0
fi
exit 1
