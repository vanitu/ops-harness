#!/usr/bin/env bash
# ops-notify.sh — показать сообщение человеку за Windows-машиной.
#
#   opsbin/ops-notify.sh <host> "текст"
#   opsbin/ops-notify.sh <host> --from-file <путь>
#
# Как: кладёт текст в C:\ProgramData\ops\notify.txt по SSH и запускает задачу
# ops-notify, созданную онбордингом. Задача живёт в сессии пользователя, поэтому
# окно действительно видно. Пароль не нужен, ничего не устанавливается.
#
# Если задачи нет (машина не онбордилась или задача удалена) — скрипт говорит
# об этом прямо и предлагает записку на рабочем столе, а не притворяется, что
# уведомил.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -ge 2 ] || { echo "usage: ops-notify.sh <host> \"текст\" | --from-file <путь>" >&2; exit 2; }
HOST="$1"; shift
if [ "${1:-}" = "--from-file" ]; then
  [ $# -ge 2 ] || { echo "usage: ops-notify.sh <host> --from-file <путь>" >&2; exit 2; }
  MSG="$(cat "$2")"
else
  MSG="$*"
fi
[ -n "$MSG" ] || { echo "FAIL: пустое сообщение" >&2; exit 2; }

OPS_BIN="$(dirname "$0")"
command -v ops-ssh >/dev/null 2>&1 || { echo "FAIL: нет ops-ssh в PATH (opsbin/ops-install-wrapper.sh)" >&2; exit 2; }

B64="$(printf '%s' "$MSG" | base64 | tr -d '\n')"

# 1) exists the task?  (cmd /c — иначе на PowerShell-DefaultShell не работает &&)
have_task="$(ops-ssh "$HOST" 'cmd /c "schtasks /Query /TN ops-notify >nul 2>&1 && echo YES || echo NO"' 2>/dev/null | LC_ALL=C tr -d '\r' | sed 's/[[:space:]]*$//' | tail -1)"
if [ "$have_task" != "YES" ]; then
  echo "FAIL: на $HOST нет задачи ops-notify — машина не онборжена для уведомлений" >&2
  echo "      варианты: прогнать онбординг (--with notify) или положить записку на рабочий стол" >&2
  exit 3
fi

# 2) write message (base64 -> UTF8, чтобы не ломать кавычки и кириллицу)
ops-ssh "$HOST" "powershell -NoProfile -Command \"\$d='C:\\ProgramData\\ops'; if(-not(Test-Path \$d)){New-Item -ItemType Directory \$d -Force|Out-Null}; [IO.File]::WriteAllText((Join-Path \$d 'notify.txt'), [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$B64')))\"" >/dev/null

# 3) run the task (Start-ScheduledTask: schtasks /Run отбивается 0x800710E0)
run_out="$(ops-ssh "$HOST" 'powershell -NoProfile -Command "try { Start-ScheduledTask -TaskName ops-notify -ErrorAction Stop; \"STARTED\" } catch { \"FAIL: \"+$_.Exception.Message }"' 2>&1 | LC_ALL=C tr -d '\r' | sed 's/[[:space:]]*$//' | tail -1)"
case "$run_out" in
  STARTED*) echo "ok: сообщение отправлено на $HOST (задача ops-notify)";;
  *) echo "FAIL: задача не запустилась: $run_out" >&2; exit 4;;
esac
