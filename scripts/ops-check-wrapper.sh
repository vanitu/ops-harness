#!/bin/sh
# Обёртка для cron: валидатор Hermes принимает только реальный файл внутри
# scripts/ профиля (симлинк и абсолютный путь отклоняются). Корень профиля
# считается от своего пути, а не от $HERMES_HOME: так обёртка работает и из
# cron, и руками.
PROFILE="$(cd "$(dirname "$0")/.." && pwd)"
exec "$PROFILE/opsbin/ops-check.sh" "$PROFILE/ops"
