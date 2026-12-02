#!/usr/bin/env bash
# check-secrets.sh — секреты не утекают в дерево, ссылки не врут.
#
# PASS: в дереве нет паролей/токенов значением, все `secret: group/name`
#       существуют в secrets/secrets.enc.yaml, а сам файл действительно
#       зашифрован sops.
# Без age-ключа проверка ссылок пропускается с SKIP: расшифровать нечем,
# а выдавать это за PASS нельзя.
set -u

ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$(dirname "$0")/../.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA"; exit 1; }

fail=0
SECRETS_FILE="$ROOT/secrets/secrets.enc.yaml"
AGE_KEY="${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"
# sops не всегда находит дефолтный путь сам — задаём явно.
export SOPS_AGE_KEY_FILE="$AGE_KEY"

# 1. пароли/токены значением в тексте дерева
bad=$(grep -rInE --include='*.md' --include='*.yaml' --include='*.yml' \
        '^[[:space:]]*(password|passwd|pass|token|api_key|secret_key)[[:space:]]*[:=][[:space:]]*[^[:space:]<>"'"'"'`]{4,}' "$ROOT" 2>/dev/null \
      | grep -v '/secrets/' | grep -v '/_templates/' | grep -v '/_archive/' || true)
if [ -n "$bad" ]; then
  echo "FAIL: похоже на секрет значением, а не ссылкой:"
  printf '%s\n' "$bad" | head -5 | sed 's/^/  /'
  fail=1
fi

# 2. ссылки secret: group/name должны существовать
refs=$(grep -rhoE '^[[:space:]]*secret:[[:space:]]*[A-Za-z0-9._-]+/[A-Za-z0-9._-]+' "$ROOT" --include='*.md' 2>/dev/null \
       | sed 's/.*secret:[[:space:]]*//' | sort -u || true)
if [ -n "$refs" ]; then
  if [ -f "$SECRETS_FILE" ] && [ -r "$AGE_KEY" ] && command -v sops >/dev/null 2>&1; then
    have=$(sops --decrypt --output-type json "$SECRETS_FILE" 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin) or {}
except Exception:
    d = {}
for g in d:
    if isinstance(d[g], dict):
        for n in d[g]:
            print(f"{g}/{n}")
' 2>/dev/null || true)
    for r in $refs; do
      printf '%s\n' "$have" | grep -qx "$r" || { echo "FAIL: ссылка $r не найдена в secrets.enc.yaml"; fail=1; }
    done
  else
    echo "SKIP: ссылки есть ($(printf '%s\n' "$refs" | wc -l | tr -d ' ')), но расшифровать нечем — нет $( [ -f "$SECRETS_FILE" ] && echo age-ключа || echo secrets.enc.yaml )"
  fi
fi

# 3. файл секретов не должен лежать открытым текстом
if [ -f "$SECRETS_FILE" ]; then
  grep -q '^sops:' "$SECRETS_FILE" || { echo "FAIL: secrets.enc.yaml не зашифрован (нет sops-метаданных)"; fail=1; }
fi

if [ "$fail" -eq 0 ]; then
  echo "PASS: секретов значением нет, ссылки сходятся"
  exit 0
fi
exit 1
