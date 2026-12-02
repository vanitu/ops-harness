#!/usr/bin/env bash
# 007-service-host — поле host: у карточки сервиса.
#
# Идемпотентно: карточкам ASSETS/services/*.md без поля host: дописывает
# `host: ""` в YAML-шапку (сразу после transport:, если он есть). Пустое
# значение — приглашение заполнить, а не догадка: на какой машине живёт сервис,
# миграция не знает и угадывать не имеет права. Пустое поле валит
# check-cards-vs-state, и это единственный честный способ сказать «заполни».
#
# Что не делает: не трогает уже заполненный host:, не удаляет и не
# переименовывает файлы, не правит карточки без YAML-шапки и не считает
# карточками служебные `_index.md`.
set -eu
ROOT="${OPS_DATA:-${1:-}}"
[ -n "$ROOT" ] || { echo "007-service-host: нужен OPS_DATA" >&2; exit 2; }
[ -d "$ROOT" ] || { echo "007-service-host: нет каталога $ROOT" >&2; exit 1; }

added=0
for card in "$ROOT"/ASSETS/services/*.md; do
  [ -f "$card" ] || continue
  case "$(basename "$card")" in .*|_index.md) continue ;; esac
  [ "$(head -1 "$card")" = "---" ] || continue
  grep -q '^type:[[:space:]]*service' "$card" || continue
  grep -q '^host:' "$card" && continue

  tmp="$card.007.tmp"
  awk '
    NR == 1 { print; next }
    written { print; next }
    /^transport:/ { print; print "host: \"\""; written = 1; next }
    /^---[[:space:]]*$/ { print "host: \"\""; written = 1; print; next }
    { print }
  ' "$card" > "$tmp"
  # права и владелец остаются прежними: mv по тому же пути этого не гарантирует
  chmod --reference="$card" "$tmp" 2>/dev/null || true
  mv "$tmp" "$card"
  added=$((added + 1))
done

echo "007-service-host: host: \"\" добавлен в карточек сервисов — $added"
