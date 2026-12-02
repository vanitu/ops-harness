#!/usr/bin/env bash
# ops-secret.sh — единственная дверь к секретам инстанса (sops + age).
#
#   opsbin/ops-secret.sh init                      # записать age-получателя в инстанс
#   opsbin/ops-secret.sh set <group/name>          # спросит значение, в историю не попадёт
#   opsbin/ops-secret.sh set <group/name> --stdin  # значение из stdin
#   opsbin/ops-secret.sh get <group/name>          # печатает значение (для пайпов)
#   opsbin/ops-secret.sh run <group/name> [--as VAR] -- <команда…>
#   opsbin/ops-secret.sh list                      # только имена, без значений
#
# Значения живут в <инстанс>/secrets/secrets.enc.yaml, зашифрованном на age.
# В дереве и в git — только ссылки вида `secret: group/name`.
# Зависимости: sops, age (age-keygen), python3 (только stdlib).
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$HERE/.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA" >&2; exit 2; }
ROOT="$(cd "$ROOT" && pwd)"

SECRETS_DIR="$ROOT/secrets"
SECRETS_FILE="$SECRETS_DIR/secrets.enc.yaml"
RECIPIENT_FILE="$SECRETS_DIR/.age-recipient"
AGE_KEY="${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"
# sops на этой сборке не находит дефолтный путь сам — задаём явно, иначе
# расшифровка падает с «identity did not match any of the recipients».
export SOPS_AGE_KEY_FILE="$AGE_KEY"

need_sops() { command -v sops >/dev/null 2>&1 || { echo "FAIL: нет sops (brew install sops)" >&2; exit 2; }; }
need_key()  { [ -r "$AGE_KEY" ] || { echo "FAIL: нет age-ключа $AGE_KEY" >&2; exit 2; }; }
need_file() { [ -f "$SECRETS_FILE" ] || { echo "FAIL: нет $SECRETS_FILE — сначала set" >&2; exit 2; }; }
check_identity() {
  # Ключ должен подходить к получателю инстанса: иначе получим «расшифровать
  # нечем» уже после ввода пароля, что выглядит как поломка инструмента.
  [ -f "$RECIPIENT_FILE" ] || return 0
  command -v age-keygen >/dev/null 2>&1 || return 0
  rcpt="$(tr -d '[:space:]' < "$RECIPIENT_FILE")"
  mine="$(age-keygen -y "$AGE_KEY" 2>/dev/null || true)"
  if [ -n "$rcpt" ] && [ "$rcpt" != "$mine" ]; then
    echo "FAIL: ключ не подходит к этому инстансу" >&2
    echo "  инстанс ждёт: $rcpt" >&2
    echo "  ключ даёт:    ${mine:-<не прочитать>}" >&2
    echo "  либо укажи нужный ключ: SOPS_AGE_KEY_FILE=<путь> ops-secret.sh …" >&2
    echo "  либо перевыпусти секреты заново (значения придётся ввести снова)" >&2
    exit 2
  fi
}
split_ref() {
  case "$1" in */*) ;; *) echo "FAIL: ссылка должна быть вид group/name" >&2; exit 2;; esac
}

case "${1:-}" in
  init)
    need_key
    mkdir -p "$SECRETS_DIR"
    rcpt="$(sed -n 's/^# public key:[[:space:]]*//p' "$AGE_KEY" | head -1)"
    [ -n "$rcpt" ] || { echo "FAIL: в $AGE_KEY нет строки '# public key:'" >&2; exit 2; }
    printf '%s\n' "$rcpt" > "$RECIPIENT_FILE"
    echo "ok: получатель записан в secrets/.age-recipient ($rcpt)"
    ;;

  set)
    [ $# -ge 2 ] || { echo "usage: ops-secret.sh set <group/name> [--stdin]" >&2; exit 2; }
    REF="$2"; MODE="${3:-}"
    split_ref "$REF"
    need_sops; need_key
    [ -f "$RECIPIENT_FILE" ] || { echo "FAIL: нет secrets/.age-recipient — выполни ops-secret.sh init" >&2; exit 2; }
    check_identity
    RCPT="$(tr -d '[:space:]' < "$RECIPIENT_FILE")"
    mkdir -p "$SECRETS_DIR"

    if [ ! -f "$SECRETS_FILE" ]; then
      printf '{}\n' > "$SECRETS_DIR/.init.yaml"
      sops --encrypt --age "$RCPT" --input-type yaml --output-type yaml "$SECRETS_DIR/.init.yaml" > "$SECRETS_FILE"
      rm -f "$SECRETS_DIR/.init.yaml"
    fi

    if [ "$MODE" = "--stdin" ]; then
      VALUE="$(cat)"
    else
      printf 'значение для %s (ввод не отображается): ' "$REF" >&2
      stty -echo 2>/dev/null || true
      IFS= read -r VALUE || true
      stty echo 2>/dev/null || true
      printf '\n' >&2
    fi
    [ -n "${VALUE:-}" ] || { echo "FAIL: пустое значение" >&2; exit 2; }

    group="${REF%%/*}"; name="${REF#*/}"
    # sops set ждёт JSON-значение: строка должна быть в кавычках и экранирована.
    printf '%s' "$VALUE" | python3 -c 'import json,sys; sys.stdout.write(json.dumps(sys.stdin.read()))' \
      | sops set --value-stdin "$SECRETS_FILE" "[\"$group\"][\"$name\"]"
    echo "ok: $REF записан (значение не показано)"
    ;;

  get)
    [ $# -ge 2 ] || { echo "usage: ops-secret.sh get <group/name>" >&2; exit 2; }
    split_ref "$2"
    need_sops; need_key; need_file; check_identity
    group="${2%%/*}"; name="${2#*/}"
    if ! out="$(sops --decrypt --extract "[\"$group\"][\"$name\"]" "$SECRETS_FILE" 2>/dev/null)"; then
      echo "FAIL: нет такого секрета: $2 (список: ops-secret.sh list)" >&2
      exit 3
    fi
    printf '%s\n' "$out"
    ;;

  run)
    [ $# -ge 4 ] || { echo "usage: ops-secret.sh run <group/name> [--as VAR] -- <команда…>" >&2; exit 2; }
    REF="$2"; split_ref "$REF"; shift 2
    VARNAME=""
    if [ "${1:-}" = "--as" ]; then VARNAME="${2:-}"; shift 2; fi
    [ "${1:-}" = "--" ] && shift
    [ $# -ge 1 ] || { echo "FAIL: нет команды" >&2; exit 2; }
    need_sops; need_key; need_file; check_identity
    group="${REF%%/*}"; name="${REF#*/}"
    VALUE="$(sops --decrypt --extract "[\"$group\"][\"$name\"]" "$SECRETS_FILE")"
    if [ -n "$VARNAME" ]; then
      env "$VARNAME=$VALUE" "$@"
    else
      printf '%s' "$VALUE" | "$@"
    fi
    ;;

  list)
    need_sops; need_key; need_file; check_identity
    sops --decrypt --output-type json "$SECRETS_FILE" | python3 -c '
import json, sys
d = json.load(sys.stdin) or {}
for g in sorted(d):
    if isinstance(d[g], dict):
        for n in sorted(d[g]):
            print(f"{g}/{n}")
'
    ;;

  *)
    echo "usage: ops-secret.sh {init|set|get|run|list} …" >&2
    exit 2
    ;;
esac
