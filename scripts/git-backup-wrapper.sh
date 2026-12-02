#!/bin/sh
# Обёртка для cron: логика — в opsbin/ops-git-backup.sh, который приезжает
# дистрибутивом. Профиль считается от своего пути, инстанс — $PROFILE/ops.
PROFILE="$(cd "$(dirname "$0")/.." && pwd)"
exec "$PROFILE/opsbin/ops-git-backup.sh" "$@"
