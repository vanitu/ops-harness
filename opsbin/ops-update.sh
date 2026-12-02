#!/usr/bin/env bash
# ops-update.sh — привести инстанс к версии кода, которая уже лежит в профиле.
#
#   OPS_DATA=<инстанс> opsbin/ops-update.sh
#
# Код здесь не скачивается: его приносит `hermes profile update <профиль>` (или
# первичная установка дистрибутива). Этот скрипт применяет то, что уже на
# диске, к данным: миграции schema/NNN, шаблоны документов, AGENTS.md.new и
# прогон панели. Так у кода один источник версии — VERSION профиля, а не
# git-хеш шаблона: профиль не git-репозиторий, и второго счётчика не будет.
#
# Данные инстанса не трогаются: код и инстанс — разные деревья.
# AGENTS.md не перезаписывается никогда: при расхождении рядом появляется .new.
# Чеки гоняются в конце; красная панель — предупреждение, а не провал обновления:
# rc=1 только за сбой самого обновления (миграции, нет каталога).
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${OPS_DATA:-${1:-}}"
[ -n "$DATA" ] || { echo "usage: OPS_DATA=<инстанс> opsbin/ops-update.sh" >&2; exit 2; }
[ -d "$DATA" ] || { echo "FAIL: нет каталога $DATA" >&2; exit 1; }
DATA="$(cd "$DATA" && pwd)"
[ -f "$DATA/STATE.md" ] || { echo "FAIL: $DATA не похож на инстанс (нет STATE.md)" >&2; exit 1; }
[ -f "$HERE/VERSION" ] || { echo "FAIL: нет $HERE/VERSION — это не корень контура (opsbin/ и harness/ должны лежать в профиле)" >&2; exit 1; }

# Где живёт версия кода: VERSION профиля. Хеша коммита в .ops-version больше
# нет — расхождение «код vs инстанс» видно по harness=, а целостность кода
# проверяет MANIFEST.sha256 (check-drift).
SRC="profile"

harness_ver="$(sed -n 's/^harness=//p' "$HERE/VERSION")"
schema_new="$(sed -n 's/^schema=//p' "$HERE/VERSION")"
schema_cur="$(sed -n 's/^schema=//p' "$DATA/.ops-version" 2>/dev/null || echo 0)"
applied="$(sed -n 's/^migrations=//p' "$DATA/.ops-version" 2>/dev/null || true)"

if [ "${schema_cur:-0}" -gt "${schema_new:-0}" ]; then
  echo "FAIL: инстанс на schema $schema_cur, harness на $schema_new — инстанс новее шаблона, обновление отменено" >&2
  exit 1
fi

for m in "$HERE"/schema/[0-9][0-9][0-9]-*.sh; do
  [ -f "$m" ] || continue
  name="$(basename "$m" .sh)"
  case " $applied " in *" $name "*) continue ;; esac
  echo "→ миграция $name"
  OPS_DATA="$DATA" bash "$m"
  applied="${applied:+$applied }$name"
done

if [ ! -f "$DATA/AGENTS.md" ]; then
  cp "$HERE/AGENTS.md" "$DATA/AGENTS.md"
  echo "→ AGENTS.md восстановлен из шаблона"
elif ! cmp -s "$HERE/AGENTS.md" "$DATA/AGENTS.md"; then
  cp "$HERE/AGENTS.md" "$DATA/AGENTS.md.new"
  echo "→ AGENTS.md в шаблоне изменился: рядом положен AGENTS.md.new (старый не тронут)"
fi

if [ -d "$HERE/harness/_templates" ]; then
  cp -R "$HERE/harness/_templates/." "$DATA/_templates/" 2>/dev/null \
    && echo "→ _templates обновлены из шаблона"
fi

if [ -d "$HERE/harness/RUNBOOKS" ]; then
  for rb in "$HERE/harness/RUNBOOKS"/*; do
    [ -f "$rb" ] || continue
    name_rb="$(basename "$rb")"
    if [ ! -f "$DATA/RUNBOOKS/$name_rb" ]; then
      cp "$rb" "$DATA/RUNBOOKS/$name_rb"
      echo "→ добавлен RUNBOOKS/$name_rb"
    elif ! cmp -s "$rb" "$DATA/RUNBOOKS/$name_rb"; then
      echo "note: RUNBOOKS/$name_rb отличается от шаблона — не перезаписываю (решает владелец)"
    fi
  done
fi

cat > "$DATA/.ops-version.tmp" <<EOF
harness=$harness_ver
schema=$schema_new
migrations=$applied
source=$SRC
updated=$(date +%Y-%m-%d)
EOF
mv "$DATA/.ops-version.tmp" "$DATA/.ops-version"

check_rc=0
OPS_DATA="$DATA" bash "$HERE/opsbin/ops-check.sh" "$DATA" || check_rc=$?
if [ "$check_rc" -ne 0 ]; then
  echo "warning: обновление применено, но проверки FAIL — см. $DATA/CHECKS/_results/" >&2
fi
echo "update: инстанс $DATA на harness $harness_ver / schema $schema_new (код из профиля $HERE)"
