#!/usr/bin/env bash
# ops-install-skills-local.sh — поставить локальные навыки инстанса в профиль.
#
#   opsbin/ops-install-skills-local.sh [<профиль>/skills]
#
# Копирует <инстанс>/skills-local/local-*/ в <профиль>/skills/local/.
# Мастер-навык и остальные навыки профиля не трогает. Идемпотентно.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$HERE/.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA" >&2; exit 2; }

DEST="${1:-$HOME/.hermes/skills}"
SRC="$ROOT/skills-local"

[ -d "$SRC" ] || { echo "нет $SRC — локальных навыков в инстансе не заведено"; exit 0; }
mkdir -p "$DEST/local"

n=0
for d in "$SRC"/local-*/; do
  [ -d "$d" ] || continue
  name="$(basename "$d")"
  [ -f "$d/SKILL.md" ] || { echo "SKIP $name: нет SKILL.md" >&2; continue; }
  rm -rf "$DEST/local/$name"
  cp -R "$d" "$DEST/local/$name"
  echo "установлен: $DEST/local/$name"
  n=$((n + 1))
done

[ "$n" -gt 0 ] && echo "итого: $n" || echo "локальных навыков не найдено"
