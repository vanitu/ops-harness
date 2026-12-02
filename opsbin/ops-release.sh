#!/usr/bin/env bash
# ops-release.sh — пересобрать MANIFEST.sha256 по путям из distribution.yaml.
#
#   opsbin/ops-release.sh           # переписать MANIFEST.sha256
#   opsbin/ops-release.sh --check    # только проверить, ничего не писать
#
# Зачем: профиль, установленный дистрибутивом, — не git-репозиторий, поэтому
# «кто-то поправил harness/CHECKS руками» git status не покажет. Манифест
# хешей заменяет этот сигнал: check-drift сверяет дерево профиля с манифестом,
# а stale-манифест в репозитории валит selftest.
#
# Манифест не хеширует сам себя и distribution.yaml (в нём source/installed_at
# переписываются при установке).
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
cd "$HERE"
OUT="MANIFEST.sha256"
MODE="${1:-write}"

sha() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else sha256sum "$1" | awk '{print $1}'
  fi
}

# пути из манифеста: строки "- path" внутри блока distribution_owned
paths=()
while IFS= read -r p; do
  [ -n "$p" ] && paths+=("$p")
done <<EOF
$(awk '/^distribution_owned:/{f=1;next} f&&!/^[[:space:]]/{f=0} f&&/^[[:space:]]*-[[:space:]]*/{sub(/^[[:space:]]*-[[:space:]]*/,"");print}' distribution.yaml)
EOF
[ "${#paths[@]}" -gt 0 ] || { echo "FAIL: в distribution.yaml нет distribution_owned" >&2; exit 1; }

tmp="$(mktemp "${TMPDIR:-/tmp}/ops-manifest.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

for rel in "${paths[@]}"; do
  case "$rel" in
    # distribution.yaml и манифест переписываются при установке сами по себе,
    # а cron/jobs.json не копируется, а сливается по id в живое хранилище задач:
    # ни один из трёх в профиле не бывает побайтно равен репозиторию.
    distribution.yaml|"$OUT"|cron/jobs.json) continue ;;
  esac
  rel="${rel%/}"
  if [ -d "$rel" ]; then
    # файлы каталога, без служебного мусора; путь — относительный от корня
    find "$rel" -type f ! -name '.DS_Store' | LC_ALL=C sort | while IFS= read -r f; do
      printf '%s  %s\n' "$(sha "$f")" "$f"
    done >> "$tmp"
  elif [ -f "$rel" ]; then
    printf '%s  %s\n' "$(sha "$rel")" "$rel" >> "$tmp"
  else
    echo "FAIL: distribution_owned указывает на несуществующий путь: $rel" >&2
    exit 1
  fi
done
LC_ALL=C sort -k2 "$tmp" -o "$tmp"

if [ "$MODE" = "--check" ]; then
  if [ ! -f "$OUT" ]; then
    echo "FAIL: нет $OUT — прогони opsbin/ops-release.sh" >&2; exit 1
  fi
  if ! diff -q "$OUT" "$tmp" >/dev/null 2>&1; then
    echo "FAIL: $OUT устарел относительно дерева — прогони opsbin/ops-release.sh" >&2
    diff "$OUT" "$tmp" | head -10 | sed 's/^/      /' >&2
    exit 1
  fi
  echo "PASS: $OUT совпадает с деревом ($(wc -l < "$tmp" | tr -d ' ') файлов)"
  exit 0
fi

cp "$tmp" "$OUT"
echo "MANIFEST.sha256: $(wc -l < "$OUT" | tr -d ' ') файлов"
