#!/usr/bin/env bash
# 003-rollback-and-windows.sh — откат по активу, окна обслуживания.
#
# Идемпотентен: повторный запуск ничего не меняет.
#   LOCAL.md: business_hours, maintenance_window — если их нет;
#   ничего не выдумывает: пустые значения, чтобы check-access и человек
#   заполнили осознанно. Карточки активов не трогает: rollback — решение
#   владельца, а не догадка миграции.
set -eu

ROOT="${OPS_DATA:-${1:-}}"
[ -n "$ROOT" ] || { echo "FAIL: OPS_DATA не задан" >&2; exit 2; }
[ -f "$ROOT/STATE.md" ] || { echo "FAIL: $ROOT не инстанс (нет STATE.md)" >&2; exit 1; }

if [ -f "$ROOT/LOCAL.md" ]; then
  grep -q '^business_hours:' "$ROOT/LOCAL.md" \
    || printf 'business_hours: ""          # Пн–Пт 9:00–18:00 — когда машины должны работать\n' >> "$ROOT/LOCAL.md"
  grep -q '^maintenance_window:' "$ROOT/LOCAL.md" \
    || printf 'maintenance_window: ""      # Пн–Пт 20:00–23:00 — когда можно ронять\n' >> "$ROOT/LOCAL.md"
fi

echo "003-rollback-and-windows: окна обслуживания на месте, откат — в карточках активов"
