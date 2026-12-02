#!/usr/bin/env bash
# ops-access-init.sh — контур доступа агента на Linux-машине, где он работает.
#
#   opsbin/ops-access-init.sh --agent-user hermes --agent-host 10.0.0.50 \
#     --host kassa-01:10.0.0.31 --host nas-01:10.0.0.10 [--check|--apply] [--replace]
#   OPS_DATA=<инстанс> opsbin/ops-access-init.sh --sync
#
# Источник правды по списку хостов — ASSETS/hosts инстанса. config и
# allowed-hosts производные от него:
#   --apply           слияние: добавляет/обновляет переданные хосты, чужие не трогает;
#   --apply --replace полная замена списком аргументов (удалённое печатается);
#   --sync            пересобрать списки из карточек ASSETS/hosts; лишнее печатается
#                     как кандидаты на отзыв, карточки без адреса — отдельным списком.
#
# Что делает --apply в боевом режиме (от root, на машине агента):
#   1. создаёт системного пользователя opsnet и каталог с ключом (700/600);
#   2. генерирует ключ, если его нет;
#   3. пишет config и allowed-hosts в каталоге ключа;
#   4. ставит /usr/local/bin/ops-ssh;
#   5. добавляет одну строку в sudoers для пользователя агента.
# На целевые машины не ходит: печатает строку для authorized_keys, её вставляет
# владелец. Цели трогает только человек.
#
# --check (по умолчанию) ничего не меняет: показывает план и текущее состояние.
# OPS_KEYDIR — каталог ключа (по умолчанию /var/lib/opsnet). Переопределение
# используется для прогонов без root: system-шаги пропускаются, пишутся только
# config и allowed-hosts.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
WRAPPER="$HERE/harness/share/ops-ssh"
KEYUSER="opsnet"
OPS_KEYDIR="${OPS_KEYDIR:-/var/lib/opsnet}"
AGENT_USER=""
AGENT_HOST=""
APPLY=0
REPLACE=0
SYNC=0
HOSTS=""

usage() {
  cat <<'EOF' >&2
usage: opsbin/ops-access-init.sh --agent-user <u> --agent-host <addr> \
          --host <alias>:<addr>[:<user>[:<port>]]... [--check|--apply] [--replace]
       OPS_DATA=<инстанс> opsbin/ops-access-init.sh --sync

  --check    (по умолчанию) план и текущее состояние, ничего не меняет
  --apply    слияние: добавить/обновить переданные хосты, чужие не трогать
  --replace  полная замена: списки = переданные хосты, удалённое печатается
  --sync     пересобрать списки из ASSETS/hosts (нужен OPS_DATA); лишнее — к отзыву
EOF
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --agent-user) AGENT_USER="${2:-}"; shift 2 ;;
    --agent-host) AGENT_HOST="${2:-}"; shift 2 ;;
    --host)       HOSTS="${HOSTS}${2:-}"$'\n'; shift 2 ;;
    --apply)      APPLY=1; shift ;;
    --check)      APPLY=0; shift ;;
    --replace)    REPLACE=1; shift ;;
    --sync)       SYNC=1; shift ;;
    -h|--help)    usage ;;
    *) echo "FAIL: неизвестный аргумент $1" >&2; usage ;;
  esac
done

# alias:addr[:user[:port]] → "alias<TAB>addr<TAB>user<TAB>port"
# Порт необязателен: пусто — в config строки Port нет, ssh идёт на 22. Нужен,
# когда ssh на цели перенесён с 22 (облачные образы, «чтобы не сканили»):
# тогда он живёт в карточке актива, а config производный от карточки.
parse_host() {
  local rest addr tuser tport
  rest="${1#*:}"                     # addr[:user[:port]]
  addr="${rest%%:*}"
  tuser="root"; tport=""
  case "$rest" in
    *:*)
      rest="${rest#*:}"              # user[:port]
      tuser="${rest%%:*}"
      case "$rest" in *:*) tport="${rest#*:}" ;; esac
      ;;
  esac
  printf '%s\t%s\t%s\t%s\n' "${1%%:*}" "$addr" "$tuser" "$tport"
}

# порт: только число 1-65535 — мусор в config уводит ssh в никуда и врёт
# понятным текстом
valid_port() {
  case "${1:-}" in
    ''|*[!0-9]*) return 1 ;;
  esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

[ "$SYNC" -eq 1 ] || { [ -n "$AGENT_USER" ] || { echo "FAIL: нужен --agent-user" >&2; exit 2; }; }
[ "$SYNC" -eq 1 ] || { [ -n "$AGENT_HOST" ] || { echo "FAIL: нужен --agent-host (адрес машины агента, для from=)" >&2; exit 2; }; }
if [ "$SYNC" -eq 1 ] && [ -n "$HOSTS" ]; then
  echo "FAIL: --sync берёт хосты из ASSETS/hosts, --host с ним не сочетается" >&2
  exit 2
fi
if [ "$SYNC" -eq 0 ]; then
  [ -n "$HOSTS" ] || { echo "FAIL: нужен хотя бы один --host <alias>:<адрес>[:<пользователь>]" >&2; exit 2; }
fi
case "$AGENT_USER" in [!a-z]*|*[!a-z0-9_-]*) [ -n "$AGENT_USER" ] && { echo "FAIL: имя пользователя агента странное: $AGENT_USER" >&2; exit 2; } ;; esac

[ -f "$WRAPPER" ] || { echo "FAIL: нет $WRAPPER — шаблон неполный" >&2; exit 1; }
[ -x /usr/bin/ssh ] || { echo "FAIL: нет /usr/bin/ssh" >&2; exit 1; }

TESTMODE=0
[ "$OPS_KEYDIR" != "/var/lib/opsnet" ] && TESTMODE=1
cfg="$OPS_KEYDIR/.ssh/config"
ah="$OPS_KEYDIR/allowed-hosts"

say() { printf '%s\n' "$*"; }

# --- разбор и проверка входных хостов (для --apply/--replace/--check) -------
order=""
if [ "$SYNC" -eq 0 ]; then
  bad=0
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    alias="${h%%:*}"
    case "$alias" in ''|*[!a-zA-Z0-9._-]*) echo "FAIL: странное имя хоста: $alias" >&2; bad=1 ;; esac
    addr="${h#*:}"; addr="${addr%%:*}"
    [ -n "$addr" ] || { echo "FAIL: у $alias нет адреса" >&2; bad=1; }
    pport="$(parse_host "$h" | cut -f4)"
    if [ -n "$pport" ] && ! valid_port "$pport"; then
      echo "FAIL: у $alias порт '$pport' — ожидается число 1-65535" >&2; bad=1
    fi
    order="${order:+$order }$alias"
    say "   хост: $alias → $addr${pport:+ (порт $pport)}"
  done <<< "$HOSTS"
  [ "$bad" -eq 0 ] || exit 2
fi

say "== контур доступа: ключ у $KEYUSER в $OPS_KEYDIR"
[ "$SYNC" -eq 1 ] && say "== режим --sync: источник правды — ASSETS/hosts из $OPS_DATA"
say ""

# раскладывает существующий ssh config на файлы по одному на Host в $1;
# печатает список старых алиасов через пробел
split_config() {
  local d="$1"
  awk -v dir="$d" '
    /^Host[[:space:]]+/ {
      if (name != "") close(namefile)
      name = $2
      namefile = dir "/" name
      print > namefile
      next
    }
    name != "" { print >> namefile }
    END { if (name != "") close(namefile) }
  ' "$cfg" 2>/dev/null || true
  local f a old=""
  for f in "$d"/*; do
    [ -f "$f" ] || continue
    a="$(basename "$f")"
    old="${old:+$old }$a"
  done
  printf '%s' "$old"
}

write_block() { # alias addr user [port] — блок Host в $blocks_dir/<alias>
  {
    printf 'Host %s\n' "$1"
    printf '  HostName %s\n' "$2"
    printf '  User %s\n' "$3"
    if [ -n "${4:-}" ]; then printf '  Port %s\n' "$4"; fi
    printf '  IdentityFile %s/.ssh/id_ops\n' "$OPS_KEYDIR"
    printf '  IdentitiesOnly yes\n\n'
  } > "$blocks_dir/$1"
}

assemble() { # алиасы через пробел — config из блоков, allowed-hosts из набора
  : > "$cfg"
  local a
  for a in "$@"; do
    [ -f "$blocks_dir/$a" ] && cat "$blocks_dir/$a" >> "$cfg"
  done
  if [ "$#" -eq 0 ]; then
    : > "$ah"
  else
    printf '%s\n' "$@" | sort -u > "$ah"
  fi
}

publish() { # права и владелец боевых файлов
  [ "$TESTMODE" -eq 1 ] && return 0
  chown "$KEYUSER:$KEYUSER" "$cfg" "$ah"
  chmod 600 "$cfg" "$ah"
}

# --- --check: план и состояние, ничего не меняем ----------------------------
if [ "$APPLY" -eq 0 ] && [ "$SYNC" -eq 0 ]; then
  say "Режим --check: ничего не меняется."
  if [ "$REPLACE" -eq 1 ]; then
    say "Что будет сделано при --apply --replace: config и allowed-hosts = переданные хосты, остальное удалится (список будет напечатан)."
  else
    say "Что будет сделано при --apply: переданные хосты добавятся/обновятся, прочие хосты в config не тронут."
  fi
  say ""
  say "Текущее состояние:"
  if [ "$TESTMODE" -eq 0 ]; then
    if id "$KEYUSER" >/dev/null 2>&1; then say "  пользователь $KEYUSER: есть"; else say "  пользователь $KEYUSER: нет"; fi
    if [ -f "$OPS_KEYDIR/.ssh/id_ops" ]; then say "  ключ: есть"; else say "  ключ: нет"; fi
    if [ -f /usr/local/bin/ops-ssh ]; then say "  обёртка: есть"; else say "  обёртка: нет"; fi
    if [ -f /etc/sudoers.d/90-ops-ssh ]; then say "  sudoers: есть"; else say "  sudoers: нет"; fi
  else
    say "  (тестовый OPS_KEYDIR: system-шаги пропускаются)"
  fi
  if [ -f "$ah" ]; then say "  алиасы в allowed-hosts: $(paste -sd' ' - < "$ah" 2>/dev/null || cat "$ah")"; else say "  allowed-hosts: нет"; fi
  exit 0
fi

# --- подготовка -------------------------------------------------------------
[ "$TESTMODE" -eq 1 ] || [ "$(id -u)" -eq 0 ] || { echo "FAIL: --apply/--sync запускаются от root (или задайте тестовый OPS_KEYDIR)" >&2; exit 1; }
install -d -m 700 "$OPS_KEYDIR" "$OPS_KEYDIR/.ssh"
blocks_dir="$(mktemp -d "${TMPDIR:-/tmp}/ops-ssh-blocks.XXXXXX")"
trap 'rm -rf "$blocks_dir"' EXIT

# --- боевые системные шаги (не в тестовом режиме, не для чистого --sync) ----
if [ "$TESTMODE" -eq 0 ] && [ "$SYNC" -eq 0 ]; then
  if ! id "$KEYUSER" >/dev/null 2>&1; then
    useradd --system -m -d "$OPS_KEYDIR" -s /usr/sbin/nologin "$KEYUSER"
    say "→ создан пользователь $KEYUSER"
  fi
  install -d -m 700 -o "$KEYUSER" -g "$KEYUSER" "$OPS_KEYDIR" "$OPS_KEYDIR/.ssh"
  if [ ! -f "$OPS_KEYDIR/.ssh/id_ops" ]; then
    sudo -u "$KEYUSER" ssh-keygen -q -t ed25519 -a 100 -N '' -C "ops@$AGENT_HOST" -f "$OPS_KEYDIR/.ssh/id_ops"
    say "→ сгенерирован ключ $OPS_KEYDIR/.ssh/id_ops"
  fi
  chmod 600 "$OPS_KEYDIR/.ssh/id_ops"
fi

old_aliases=""
[ -f "$cfg" ] && old_aliases="$(split_config "$blocks_dir")"

# --- --sync: инстанс первичен ------------------------------------------------
if [ "$SYNC" -eq 1 ]; then
  DATA="${OPS_DATA:-}"
  [ -n "$DATA" ] || { echo "FAIL: --sync требует OPS_DATA=<инстанс>" >&2; exit 2; }
  [ -f "$DATA/STATE.md" ] || { echo "FAIL: $DATA не инстанс (нет STATE.md)" >&2; exit 1; }
  ids=""
  for f in "$DATA"/ASSETS/hosts/*.md; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in _index.md) continue ;; esac
    id="$(grep -m1 -E '^id:' "$f" 2>/dev/null | sed -E 's/^id:[[:space:]]*//; s/[[:space:]]+$//' || true)"
    [ -n "$id" ] || id="$(basename "$f" .md)"
    ids="${ids:+$ids }$id"
  done
  kept="" missing="" revoked=""
  for a in $ids; do
    if [ -f "$blocks_dir/$a" ]; then kept="${kept:+$kept }$a"; else missing="${missing:+$missing }$a"; fi
  done
  for a in $old_aliases; do
    case " $ids " in *" $a "*) ;; *) revoked="${revoked:+$revoked }$a" ;; esac
  done
  # Порт из карточки: карточка — источник правды, config производный. Без
  # этого --sync не замечал бы перенос ssh на другой порт и молча оставлял
  # старый Port (или его отсутствие) в конфиге.
  for a in $kept; do
    card="$DATA/ASSETS/hosts/$a.md"
    [ -f "$card" ] || continue
    p="$(sed -n 's/^port:[[:space:]]*//p' "$card" | head -1 | sed 's/[[:space:]]#.*$//' \
         | sed -e "s/[\"']//g" -e 's/[[:space:]]*$//')"
    [ -n "$p" ] || continue
    if ! valid_port "$p"; then
      say "  FAIL: $a — port:'$p' в карточке, ожидается число 1-65535 (config не тронут)"
      continue
    fi
    block="$blocks_dir/$a"
    awk -v p="$p" '
      /^[[:space:]]*Port[[:space:]]/ { next }
      { print }
      /^[[:space:]]*HostName[[:space:]]/ && !done { print "  Port " p; done = 1 }
    ' "$block" > "$block.new" && mv "$block.new" "$block"
    grep -q '^[[:space:]]*Port[[:space:]]' "$block" || printf '  Port %s\n' "$p" >> "$block"
  done
  # shellcheck disable=SC2086
  assemble $kept
  publish
  say "→ allowed-hosts и config пересобраны из ASSETS/hosts ($DATA)"
  [ -n "$kept" ] && say "  оставлены: $kept"
  if [ -n "$missing" ]; then
    say "  нет адреса в config (задать: --apply --host <id>:<адрес>):"
    for a in $missing; do say "    $a"; done
  fi
  if [ -n "$revoked" ]; then
    say "  кандидаты на отзыв (карточек нет, authorized_keys на цели — по runbook):"
    for a in $revoked; do say "    $a"; done
  fi
  exit 0
fi

# --- --apply (слияние по умолчанию) / --apply --replace ---------------------
while IFS= read -r h; do
  [ -n "$h" ] || continue
  IFS=$'\t' read -r alias addr tuser tport <<EOF
$(parse_host "$h")
EOF
  write_block "$alias" "$addr" "$tuser" "$tport"
done <<< "$HOSTS"

others=""   # старые алиасы вне переданных: в merge сохраняются, в replace удаляются
for a in $old_aliases; do
  case " $order " in
    *" $a "*) ;;
    *) others="${others:+$others }$a" ;;
  esac
done
assemble_list="$order"
if [ "$REPLACE" -eq 0 ]; then
  for a in $(printf '%s\n' $others | sort); do
    assemble_list="$assemble_list $a"
  done
  [ -n "$others" ] && say "= чужие хосты не тронуты: $others"
else
  if [ -n "$others" ]; then
    say "→ --replace: удалены из config и allowed-hosts:"
    for a in $others; do say "    $a (на цели убрать ключ из authorized_keys — по runbook)"; done
  fi
fi
# shellcheck disable=SC2086
assemble $assemble_list
publish
say "→ записаны $cfg и $ah"

# --- боевые шаги 4–5 (обёртка и sudoers) ------------------------------------
if [ "$TESTMODE" -eq 0 ]; then
  install -m 755 -o root -g root "$WRAPPER" /usr/local/bin/ops-ssh
  say "→ установлена обёртка /usr/local/bin/ops-ssh"
  tmp="/etc/sudoers.d/.90-ops-ssh.$$"
  printf '%s ALL=(%s) NOPASSWD: /usr/local/bin/ops-ssh\n' "$AGENT_USER" "$KEYUSER" > "$tmp"
  chmod 440 "$tmp"
  if visudo -cf "$tmp" >/dev/null 2>&1; then
    mv "$tmp" /etc/sudoers.d/90-ops-ssh
    say "→ добавлена строка sudoers для $AGENT_USER"
  else
    rm -f "$tmp"
    echo "FAIL: строка sudoers не прошла visudo -cf, ничего не записано" >&2
    exit 1
  fi
fi

if [ "$TESTMODE" -eq 0 ]; then
  pub="$(cat "$OPS_KEYDIR/.ssh/id_ops.pub")"
  say ""
  say "Дальше — вручную, на каждой цели (от root):"
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    alias="${h%%:*}"
    say "  echo 'from=\"$AGENT_HOST\",no-port-forwarding,no-agent-forwarding,no-X11-forwarding $pub' \\"
    say "    >> /root/.ssh/authorized_keys    # $alias"
  done <<< "$HOSTS"
  say ""
  say "known_hosts на машине агента (от $KEYUSER):"
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    alias="${h%%:*}"; addr="${h#*:}"; addr="${addr%%:*}"
    say "  ssh-keyscan -H $addr >> $OPS_KEYDIR/.ssh/known_hosts    # $alias"
  done <<< "$HOSTS"
fi
say ""
say "Проверка (должна пройти после authorized_keys):"
say "  sudo -u $KEYUSER /usr/local/bin/ops-ssh <host> 'id'    # от имени $AGENT_USER"
say "  cat $OPS_KEYDIR/.ssh/id_ops            → Permission denied"
say "  sudo -u $KEYUSER cat $OPS_KEYDIR/.ssh/id_ops → command not allowed"
