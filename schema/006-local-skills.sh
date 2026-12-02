#!/usr/bin/env bash
# 006-local-skills — каталог skills-local/ в инстансе.
#
# Идемпотентно: создаёт каталог и README с правилами, существующие навыки не
# трогает. Знания инстанса переезжают сюда из установленной копии мастер-навыка.
set -eu
ROOT="${OPS_DATA:-}"
[ -n "$ROOT" ] || { echo "006-local-skills: нужен OPS_DATA" >&2; exit 2; }
[ -d "$ROOT" ] || { echo "006-local-skills: нет каталога $ROOT" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/skills-local"

if [ ! -f "$ROOT/skills-local/README.md" ] && [ -f "$HERE/harness/_skeleton/skills-local/README.md" ]; then
  cp "$HERE/harness/_skeleton/skills-local/README.md" "$ROOT/skills-local/README.md"
fi

echo "006-local-skills: skills-local/ на месте"
