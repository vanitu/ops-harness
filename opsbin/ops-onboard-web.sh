#!/usr/bin/env bash
# ops-onboard-web.sh — форма онбординга: PIN → данные машины → ZIP с комплектом.
#
#   OPS_DATA=<инстанс> opsbin/ops-onboard-web.sh [--port 8099] [--bind 0.0.0.0] [--idle 30]
#
# Код для человека выдаётся заранее: opsbin/ops-pin.sh new --for … --host ….
# Заявка с формы пишется в INBOX инстанса, комплект собирается шаблоном
# (opsbin/ops-onboard-kit.sh), в архив попадает только публичный ключ.
set -eu
HERE="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 "$HERE/harness/share/onboard-web/onboard_web.py" serve "$@"
