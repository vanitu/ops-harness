#!/usr/bin/env bash
# ops-install-wrapper.sh — ставит обёртку ops-ssh на машину агента (macOS).
#
#   opsbin/ops-install-wrapper.sh [каталог установки]
#
# По умолчанию ~/.local/bin. Linux-вариант контура ставит ops-ssh через
# opsbin/ops-access-init.sh (пользователь opsnet, sudo); здесь — режим «компромисс»:
# ключ остаётся у пользователя агента, обёртка только ограничивает список хостов.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${1:-$HOME/.local/bin}"

[ -f "$HERE/harness/share/ops-ssh-macos" ] || { echo "FAIL: нет harness/share/ops-ssh-macos" >&2; exit 1; }

mkdir -p "$DEST"
install -m 0755 "$HERE/harness/share/ops-ssh-macos" "$DEST/ops-ssh"
echo "обёртка установлена: $DEST/ops-ssh"

case ":$PATH:" in
  *":$DEST:"*) echo "PATH: $DEST уже в PATH" ;;
  *) echo "warning: добавь $DEST в PATH, иначе команда ops-ssh не найдётся" ;;
esac
