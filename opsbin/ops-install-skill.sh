#!/usr/bin/env bash
# ops-install-skill.sh — поставить навык контура в дерево навыков Hermes.
#
#   opsbin/ops-install-skill.sh [корень-навыков]     # по умолчанию ~/.hermes/skills
#
# Источник — навык рядом со скриптом (`<корень>/skills/system/sysadmin-ops-repo`):
# в репозитории это мастер, в профиле — копия, которую ставит дистрибутив. Для
# профиля, в котором скрипт уже лежит, это no-op: там копия и есть источник,
# обновляется она через `hermes profile update`.
#
# Смысл команды — доставить навык в ДРУГОЕ дерево (обычно в `~/.hermes/skills`
# дефолтного профиля), поэтому каталог сам в себя не копируется: `rm -rf` по
# совпадающему пути стирал бы источник.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$HERE/skills/system/sysadmin-ops-repo"
ROOT="${1:-$HOME/.hermes/skills}"
DEST="$ROOT/system/sysadmin-ops-repo"

[ -d "$SRC" ] || { echo "FAIL: нет навыка рядом со скриптом: $SRC" >&2; exit 1; }
SRC_REAL="$(cd "$SRC" && pwd -P)"

# каталог-назначение может не существовать — тогда сравнивать нечего
if [ -d "$DEST" ] && [ "$(cd "$DEST" && pwd -P)" = "$SRC_REAL" ]; then
  echo "note: $DEST — тот же каталог, что источник (навык уже на месте);"
  echo "      обновляется он дистрибутивом: hermes profile update <профиль>"
  exit 0
fi

mkdir -p "$ROOT/system"
rm -rf "$DEST"
cp -R "$SRC" "$DEST"
echo "навык установлен: $DEST"
