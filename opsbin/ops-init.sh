#!/usr/bin/env bash
# ops-init.sh — разворачивает новый инстанс дерева администратора из шаблона.
#
#   opsbin/ops-init.sh <каталог-инстанса> [--no-git]
#
# Каталог должен не существовать или быть пустым. Скрипты проверок в инстанс не
# копируются: они живут в harness и запускаются с OPS_DATA=<инстанс>.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${1:-}"
[ -n "$TARGET" ] || { echo "usage: opsbin/ops-init.sh <каталог-инстанса> [--no-git]" >&2; exit 2; }
NOGIT=0
[ "${2:-}" = "--no-git" ] && NOGIT=1

mkdir -p "$TARGET"
DATA="$(cd "$TARGET" && pwd)"

for f in "$DATA"/* "$DATA"/.[!.]*; do
  [ -e "$f" ] || continue
  echo "FAIL: каталог $DATA не пуст (уже есть $(basename "$f"))" >&2
  exit 1
done

cp -R "$HERE/harness/_skeleton/." "$DATA/"
# .gitkeep держит пустые каталоги шаблона в git (CHANGES/, PLANS/_archive/);
# в инстансе они не нужны.
find "$DATA" -name .gitkeep -type f -delete 2>/dev/null || true
cp "$HERE/AGENTS.md" "$DATA/AGENTS.md"
cp -R "$HERE/harness/_templates" "$DATA/_templates"
cp -R "$HERE/harness/RUNBOOKS" "$DATA/RUNBOOKS"

# Журналы — за текущий месяц, а не фиксированный: шапки с примерами здесь.
month="$(date +%Y-%m)"
if [ ! -f "$DATA/CHANGES/$month.log" ]; then
  cat > "$DATA/CHANGES/$month.log" <<'EOF'
# Журнал изменений мира — <YYYY-MM>
#
# Одна строка на изменение. Формат, разделитель — вертикальная черта:
#   ДАТА ВРЕМЯ | актив | что изменилось | почему (W-XXX или -) | откат | кто | разрешил
#
# Правила:
#  - файл append-only: строки не правятся и не удаляются;
#  - нет строки здесь — изменение не считается сделанным;
#  - «почему» — W-NNN работы или прочерк; без этого строка не считается;
#  - «откат» — как вернуть, одной фразой (файл бэкапа, снапшот, обратная команда);
#  - «кто» — исполнитель; «разрешил» — владелец: для change и risky обязателен,
#    для read — прочерк.
#
# Пример:
# 2026-10-23 14:12 | hosts/nas-01 | включил SMART-тесты раз в сутки | W-014 | cron-файл из бэкапа nas-01-20261023 | ops | владелец
EOF
fi
if [ ! -f "$DATA/APPROVALS/$month.log" ]; then
  cat > "$DATA/APPROVALS/$month.log" <<'EOF'
# Журнал согласований — <YYYY-MM>
#
# Одна строка на каждый запрос. Формат:
#   ДАТА ВРЕМЯ | W-NNN | класс | что запрошено | исход | кто | дословно
#
# исход: pending | granted | denied | expired
#  - pending — запрос отправлен, ответа пока нет (пишется сразу, в момент запроса);
#  - granted — владелец сказал «да», дословная фраза в последнем поле;
#  - denied  — отказал, фраза тоже нужна: через месяц это объяснит, почему
#              работа не двигалась;
#  - expired — согласие истекло, не использовано.
#
# Файл append-only: исход — новая строка, а не правка старой. Строка здесь —
# единственное доказательство согласия: поле approval_given в карточке без
# строки granted здесь чеком считается фиктивным.
#
# Пример:
# 2026-10-23 14:05 | W-014 | change | рестарт nginx на web-01, откат: systemctl restart nginx | granted | владелец | "да, W-014, рестарт nginx"
EOF
fi

harness_ver="$(sed -n 's/^harness=//p' "$HERE/VERSION")"
schema_ver="$(sed -n 's/^schema=//p' "$HERE/VERSION")"

applied=""
write_version() {
  cat > "$DATA/.ops-version.tmp" <<EOF
harness=$harness_ver
schema=$schema_ver
migrations=$applied
source=profile
updated=$(date +%Y-%m-%d)
EOF
  mv "$DATA/.ops-version.tmp" "$DATA/.ops-version"
}

for m in "$HERE"/schema/[0-9][0-9][0-9]-*.sh; do
  [ -f "$m" ] || continue
  name="$(basename "$m" .sh)"
  if ! OPS_DATA="$DATA" bash "$m"; then
    echo "FAIL: миграция $name не применилась — инстанс в $DATA частичный;" >&2
    echo "удалите каталог и запустите opsbin/ops-init.sh заново" >&2
    exit 1
  fi
  applied="${applied:+$applied }$name"
  write_version
done
[ -n "$applied" ] || write_version

if [ "$NOGIT" -eq 0 ]; then
  git -C "$DATA" init -q
  printf '*.tmp\n' > "$DATA/.gitignore"
fi

echo "init: инстанс развёрнут в $DATA (harness $harness_ver, schema $schema_ver)"
OPS_DATA="$DATA" bash "$HERE/opsbin/ops-check.sh" "$DATA"
cat <<EOF

Дальше:
  1) открой $DATA/ONBOARDING.md и иди по фазам, начиная с Ф0;
  2) правила этого инстанса — $DATA/LOCAL.md;
  3) обновление шаблона: OPS_DATA=$DATA $HERE/opsbin/ops-update.sh
EOF
