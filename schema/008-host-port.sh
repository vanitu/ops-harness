#!/usr/bin/env bash
# 008-host-port — поле port: у карточки хоста.
#
# Идемпотентно: карточкам ASSETS/hosts/*.md с `type: host`, у которых нет поля
# port:, дописывает `port: ""` сразу после address:. Пустое значение — это «22»,
# то есть законное состояние; поле нужно только тем машинам, где ssh перенесён
# с 22 (облачные образы, «чтобы не сканили»).
#
# Зачем поле вообще: порт — свойство машины, а не привычка на машине агента.
# Пока он жил в ~/.ssh/config, один и тот же вызов ops-ssh ходил по-разному с
# разных машин, а «не пускает» искали в ключах.
#
# Что не делает: не трогает уже заполненный port:, не удаляет и не
# переименовывает файлы, не правит карточки без YAML-шапки, служебные
# `_index.md` и файлы без `type: host`.
set -eu
ROOT="${OPS_DATA:-${1:-}}"
[ -n "$ROOT" ] || { echo "008-host-port: нужен OPS_DATA" >&2; exit 2; }
[ -d "$ROOT" ] || { echo "008-host-port: нет каталога $ROOT" >&2; exit 1; }

added=0
for card in "$ROOT"/ASSETS/hosts/*.md; do
  [ -f "$card" ] || continue
  case "$(basename "$card")" in .*|_index.md) continue ;; esac
  [ "$(head -1 "$card")" = "---" ] || continue
  grep -q '^type:[[:space:]]*host' "$card" || continue
  grep -q '^port:' "$card" && continue

  tmp="$card.008.tmp"
  awk '
    NR == 1 { print; next }
    written { print; next }
    /^address:/ { print; print "port: \"\""; written = 1; next }
    /^---[[:space:]]*$/ { print "port: \"\""; written = 1; print; next }
    { print }
  ' "$card" > "$tmp"
  # права и владелец остаются прежними: mv по тому же пути этого не гарантирует
  chmod --reference="$card" "$tmp" 2>/dev/null || true
  mv "$tmp" "$card"
  added=$((added + 1))
done

echo "008-host-port: port: \"\" добавлен в карточек хостов — $added"
