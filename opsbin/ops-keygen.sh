#!/usr/bin/env bash
# ops-keygen.sh — один ключ на весь парк.
#
#   opsbin/ops-keygen.sh            # создать, если нет
#   opsbin/ops-keygen.sh --rotate   # перевыпустить (все машины придётся онбордить заново)
#   opsbin/ops-keygen.sh --show     # путь и отпечаток
#
# Ключ один: меньше движущихся частей. Приватная часть лежит вне дерева
# инстанса, по умолчанию ~/.ops-keys/fleet.key (600). В комплект онбординга
# попадает только .pub.
# Отдельный ключ для одной машины — исключение: положить файл рядом и указать
# `key:` в карточке актива.
set -eu

KEYS_DIR="${OPS_KEYS_DIR:-$HOME/.ops-keys}"
KEY="$KEYS_DIR/fleet.key"
PUB="$KEYS_DIR/fleet.pub"

show() {
  [ -f "$KEY" ] || { echo "ключа нет: $KEY"; exit 1; }
  echo "ключ:      $KEY"
  echo "публичный: $PUB"
  echo "отпечаток: $(ssh-keygen -lf "$PUB" 2>/dev/null | awk '{print $2}')"
  echo "публичная часть (её кладём на машины):"
  sed 's/^/  /' "$PUB"
}

case "${1:-}" in
  --show) show; exit 0 ;;
  --rotate) MODE=rotate ;;
  '') MODE=create ;;
  *) echo "usage: ops-keygen.sh [--rotate|--show]" >&2; exit 2 ;;
esac

command -v ssh-keygen >/dev/null 2>&1 || { echo "FAIL: нет ssh-keygen" >&2; exit 2; }
mkdir -p "$KEYS_DIR"; chmod 700 "$KEYS_DIR"

if [ -f "$KEY" ] && [ "$MODE" != "rotate" ]; then
  echo "ключ уже есть"
  show
  exit 0
fi

if [ -f "$KEY" ]; then
  ts="$(date +%Y%m%d%H%M%S)"
  mv "$KEY" "$KEY.old.$ts"
  [ -f "$PUB" ] && mv "$PUB" "$PUB.old.$ts"
  echo "старый ключ сохранён: $KEY.old.$ts"
  echo "ВНИМАНИЕ: после перевыпуска все машины нужно онбордить заново —"
  echo "старый ключ в administrators_authorized_keys больше не подойдёт."
fi

ssh-keygen -q -t ed25519 -N '' -C "ops-fleet@$(hostname -s)" -f "$KEY"
[ -f "$KEY.pub" ] && mv "$KEY.pub" "$PUB"
chmod 600 "$KEY"; chmod 644 "$PUB"

echo "создан ключ парка"
show
