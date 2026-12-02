#!/usr/bin/env bash
# ops-pin.sh — выдать/посмотреть/отозвать код для веб-формы онбординга.
#
#   opsbin/ops-pin.sh new --for "сотрудник" --host demo_pc [--ttl 72] [--uses 1]
#   opsbin/ops-pin.sh list
#   opsbin/ops-pin.sh revoke p-1a2b3c4d
#
# Коды хранятся хешами в ~/.ops-keys/pins.json (600), вне репозитория; сам PIN
# печатается один раз и больше нигде не сохраняется.
set -eu
HERE="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 "$HERE/harness/share/onboard-web/onboard_web.py" pin "$@"
