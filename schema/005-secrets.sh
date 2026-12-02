#!/usr/bin/env bash
# 005-secrets — каталог secrets/ для sops+age.
#
# Идемпотентно: создаёт каталог, если его нет, и не трогает существующие файлы.
# Значения секретов не создаются: получателя age пишет владелец командой
# `opsbin/ops-secret.sh init`, иначе шаблон раздавал бы чужой публичный ключ.
set -eu
ROOT="${OPS_DATA:-}"
[ -n "$ROOT" ] || { echo "005-secrets: нужен OPS_DATA" >&2; exit 2; }
[ -d "$ROOT" ] || { echo "005-secrets: нет каталога $ROOT" >&2; exit 1; }

mkdir -p "$ROOT/secrets"
[ -f "$ROOT/secrets/.gitkeep" ] || : > "$ROOT/secrets/.gitkeep"

echo "005-secrets: secrets/ на месте (получателя age задаёт ops-secret.sh init)"
