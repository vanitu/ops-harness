#!/usr/bin/env bash
# ops-verify-distribution.sh — проверить дистрибутив на живом Hermes.
#
#   opsbin/ops-verify-distribution.sh [имя-временного-профиля]
#
# Что делает: ставит этот каталог как профиль-пустышку (`hermes profile
# install`), проверяет раскладку, состав cron-задач и отсутствие данных
# инстанса, затем удаляет профиль. Ничего из существующих профилей не трогает.
#
# Почему не в тестовом HERMES_HOME: в чужом домашнем каталоге Hermes заново
# собирает Python-окружение (минуты и сеть), а к копированию файлов это
# отношения не имеет. Проверяется именно раскладка, поэтому берётся настоящий
# Hermes и одноразовое имя профиля.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
# Имя одноразовое: после `profile delete` Hermes оставляет отметку об удалённой
# личности и повторно то же имя не создаётся («Named profile home does not exist»),
# поэтому по умолчанию имя с временем, а не фиксированное.
NAME="${1:-opsdistchk-$(date +%H%M%S)}"
rc=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; rc=1; }

command -v hermes >/dev/null 2>&1 || { echo "FAIL: hermes не в PATH" >&2; exit 1; }

# Одноразовое имя: чужой профиль с таким именем будет удалён, поэтому
# проверяется до установки, а не после.
if hermes profile list 2>/dev/null | awk 'NR>2 {print $1}' | grep -qx "$NAME"; then
  echo "FAIL: профиль $NAME уже существует — дай другое имя или удали его" >&2
  exit 1
fi

echo "→ hermes profile install $HERE --name $NAME"
if ! hermes profile install "$HERE" --name "$NAME" -y >/tmp/ops-dist-install.log 2>&1; then
  echo "FAIL: установка не прошла:" >&2
  tail -15 /tmp/ops-dist-install.log >&2
  exit 1
fi
ok "установка прошла"

HH="${HERMES_HOME:-$HOME/.hermes}"
P="$HH/profiles/$NAME"
for f in SOUL.md VERSION distribution.yaml MANIFEST.sha256 \
         opsbin/ops-check.sh opsbin/ops-update.sh opsbin/ops-git-backup.sh \
         harness/CHECKS/check-drift.sh schema/001-init.sh \
         skills/system/sysadmin-ops-repo/SKILL.md \
         scripts/ops-check-wrapper.sh scripts/git-backup-wrapper.sh cron/jobs.json; do
  [ -e "$P/$f" ] && ok "$f на месте" || no "нет $f"
done
[ -e "$P/ops" ] && no "установка создала ops/ (данные — дело opsbin/ops-init.sh)" || ok "ops/ не создан"
[ -e "$P/config.yaml" ] && no "в дистрибутиве оказался config.yaml (настройки машины)" || ok "config.yaml не приехал"
[ -e "$P/tests" ] && no "приехали tests/ (dev-only)" || ok "tests/ не приехали"

if python3 - "$P" <<'PY'
import json, sys
jobs = json.load(open(sys.argv[1] + "/cron/jobs.json"))["jobs"]
assert jobs, "задач нет"
for j in jobs:
    assert not j.get("enabled"), f"{j.get('name')} приехала включённой"
    assert j.get("deliver") == "local", f"{j.get('name')}: deliver={j.get('deliver')!r}"
print(len(jobs))
PY
then ok "cron: задачи выключены, доставка локальная"
else no "cron-задачи приехали не в том состоянии"; fi

# Проверка, что профиль-пустышка не «почти работает»: панель на профиле без
# данных должна быть зелёной только по вакуумным проверкам и честно ругаться
# на отсутствие инстанса.
out="$(OPS_DATA="$P/ops" bash "$P/opsbin/ops-check.sh" "$P/ops" 2>&1 || true)"
case "$out" in
  *FAIL*) ok "панель без инстанса честно краснеет: $(printf '%s' "$out" | tail -1)" ;;
  *) no "панель без инстанса не сказала FAIL: $(printf '%s' "$out" | tail -1)" ;;
esac

# Код возврата delete не показатель: Hermes снимает каталог, но возвращает rc!=0,
# если «identity purge» отложен. Смотрим на каталог, а не на rc.
if hermes profile delete "$NAME" -y >/tmp/ops-dist-delete.log 2>&1; then
  ok "временный профиль удалён"
elif [ ! -d "$P" ]; then
  ok "временный профиль удалён (delete вернул rc!=0 на отложенном purge)"
else
  no "профиль $NAME не удалился — удали руками: hermes profile delete $NAME"
fi

echo "---"
[ "$rc" -eq 0 ] && echo "verify: дистрибутив устанавливается и раскладывается верно"
[ "$rc" -eq 0 ]
