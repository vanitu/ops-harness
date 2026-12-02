#!/usr/bin/env bash
# 004-retention.sh — процедура удаления по сроку хранения в инстансе.
#
# Идемпотентен: существующий RUNBOOKS/retention-cleanup.md не перезаписывается —
# инстанс мог его поправить под себя.
set -eu

ROOT="${OPS_DATA:-${1:-}}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
[ -n "$ROOT" ] || { echo "FAIL: OPS_DATA не задан" >&2; exit 2; }
[ -f "$ROOT/STATE.md" ] || { echo "FAIL: $ROOT не инстанс (нет STATE.md)" >&2; exit 1; }

mkdir -p "$ROOT/RUNBOOKS"
if [ ! -f "$ROOT/RUNBOOKS/retention-cleanup.md" ]; then
  cp "$HERE/harness/RUNBOOKS/retention-cleanup.md" "$ROOT/RUNBOOKS/retention-cleanup.md"
  echo "004-retention: добавлена процедура retention-cleanup.md"
else
  echo "004-retention: процедура уже есть, не трогаю"
fi
