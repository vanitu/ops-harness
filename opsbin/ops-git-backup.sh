#!/bin/sh
# ops-git-backup.sh — отправить историю инстанса на remote `backup`.
#
#   opsbin/ops-git-backup.sh                  # инстанс рядом с кодом: <корень-профиля>/ops
#   OPS_DATA=<инстанс> opsbin/ops-git-backup.sh
#
# Молчит при успехе (в cron это значит «ничего не пришло — всё хорошо»),
# печатает одну строку при ошибке. Живёт в шаблоне, а не в данных: задача cron
# приезжает дистрибутивом и обязана работать на свежем профиле, где в ops/
# ещё нет своих скриптов.
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
REPO="${OPS_DATA:-$HERE/ops}"

[ -d "$REPO" ] || { echo "FAIL: нет каталога инстанса: $REPO"; exit 1; }
[ -d "$REPO/.git" ] || { echo "FAIL: инстанс не под git: $REPO"; exit 1; }

# Своё имя remote не угадываем по origin: origin инстанса — это его собственная
# история, а копия едет в отдельное место.
if ! git -C "$REPO" remote get-url backup >/dev/null 2>&1; then
  echo "FAIL: у инстанса ($REPO) нет remote backup — история копится только локально"
  exit 1
fi

if [ -n "$(git -C "$REPO" status --porcelain 2>/dev/null)" ]; then
  # Незакоммиченное не отправляем: backup — копия истории, а не рабочих черновиков.
  echo "FAIL: в инстансе есть незакоммиченные изменения — backup неполный"
  exit 1
fi

out="$(git -C "$REPO" push backup HEAD:main 2>&1)" || {
  echo "FAIL: git push backup: $(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
  exit 1
}

exit 0
