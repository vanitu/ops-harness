#!/usr/bin/env bash
# check-drift.sh — производные копии не разошлись с шаблоном.
#
# Дрейф здесь — это не «файл отличается», а «знание или поведение потеряется
# при следующем обновлении». Поэтому:
#   1. версия инстанса (.ops-version) против шаблона (VERSION): отстаёт — нужен
#      ops-update; опережает — «инстанс из будущего», обновление откажется;
#   2. установленная обёртка доступа против harness/share/ops-ssh-macos: её
#      ops-update не трогает, старая копия молча игнорирует новые правила;
#   3. _templates инстанса против шаблона: их перезаписывает ops-update, значит
#      правка в инстансе потеряется;
#   4. RUNBOOKS: расхождение с шаблоном — предупреждение, а не FAIL (runbook
#      хранит процедуру своего парка), но оно должно быть объяснено строкой в
#      CHANGES, иначе это забытая копия;
#   5. код профиля против MANIFEST.sha256: профиль не git-репозиторий, поэтому
#      правка harness/ или opsbin/ руками иначе останется невидимой, а следующий
#      `hermes profile update` её молча сотрёт.
#
# Пути берутся из данных и окружения (OPS_DATA, OPS_SSH_WRAPPER), а не
# угадываются по $HOME; нечего сравнивать — честный SKIP, а не PASS.
set -u

ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$(dirname "$0")/../.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA"; exit 1; }

HARNESS="$(cd "$(dirname "$0")/../.." && pwd)"
fail=0; warn=0
ver() { sed -n "s/^$1=//p" "$2" 2>/dev/null; }

# 1. версии
if [ ! -f "$HARNESS/VERSION" ]; then
  echo "FAIL: в шаблоне нет VERSION"; fail=1
else
  h_ver="$(ver harness "$HARNESS/VERSION")"; h_schema="$(ver schema "$HARNESS/VERSION")"
  i_ver="$(ver harness "$ROOT/.ops-version")"; i_schema="$(ver schema "$ROOT/.ops-version")"
  if [ -z "$i_ver" ]; then
    echo "FAIL: в $ROOT/.ops-version нет harness= — инстанс не помечен версией"; fail=1
  elif [ "$i_ver" != "$h_ver" ]; then
    echo "FAIL: инстанс на harness $i_ver, шаблон $h_ver — прогони ops-update.sh с OPS_DATA"
    fail=1
  fi
  if [ -n "$i_schema" ] && [ -n "$h_schema" ]; then
    if [ "$i_schema" -gt "$h_schema" ]; then
      echo "FAIL: schema инстанса $i_schema больше шаблонной $h_schema — инстанс из будущего"
      fail=1
    elif [ "$i_schema" -lt "$h_schema" ]; then
      echo "FAIL: schema инстанса $i_schema, шаблон $h_schema — не применены миграции (ops-update.sh)"
      fail=1
    fi
  fi
fi

# 2. обёртка доступа. Путь приходит из OPS_SSH_WRAPPER или строки `ops_wrapper:`
# в LOCAL.md, а не из $HOME: иначе тестовый инстанс судится по машине агента,
# и чек краснеет из-за чужого файла (та же ошибка, что у обхода $HOME).
TEMPL="$HARNESS/harness/share/ops-ssh-macos"
WRAP="${OPS_SSH_WRAPPER:-}"
if [ -z "$WRAP" ] && [ -f "$ROOT/LOCAL.md" ]; then
  # LOCAL.md — проза владельца: значение берётся до первого «#», иначе
  # комментарий в той же строке уезжает в путь и чек ищет файл с решёткой в имени
  WRAP="$(sed -n 's/^ops_wrapper:[[:space:]]*//p' "$ROOT/LOCAL.md" | head -1 | sed 's/[[:space:]]*#.*$//' | tr -d '"' | sed 's/[[:space:]]*$//')"
  case "$WRAP" in
    "~")   WRAP="$HOME" ;;
    "~/"*) WRAP="$HOME/${WRAP#\~/}" ;;
  esac
fi
if [ ! -f "$TEMPL" ]; then
  echo "FAIL: в шаблоне нет $TEMPL"; fail=1
elif [ -z "$WRAP" ]; then
  echo "SKIP: ops_wrapper не задан (OPS_SSH_WRAPPER или LOCAL.md) — обёртка не проверялась"
elif [ ! -f "$WRAP" ]; then
  echo "SKIP: обёртка не установлена ($WRAP) — сравнивать нечего"
elif ! cmp -s "$WRAP" "$TEMPL"; then
  echo "FAIL: обёртка отличается от шаблона: $WRAP"
  echo "      ops-update её не обновляет — нужен opsbin/ops-install-wrapper.sh"
  fail=1
fi

# 3. шаблоны документов
if [ -d "$HARNESS/harness/_templates" ] && [ -d "$ROOT/_templates" ]; then
  d="$(diff -r "$HARNESS/harness/_templates" "$ROOT/_templates" 2>&1)"
  if [ -n "$d" ]; then
    echo "FAIL: _templates инстанса разошлись с шаблоном (ops-update перезапишет):"
    printf '%s\n' "$d" | head -5 | sed 's/^/      /'
    fail=1
  fi
fi

# 4. runbook-и: расхождение допустимо, но должно быть решением, а не забывчивостью
if [ -d "$HARNESS/harness/RUNBOOKS" ] && [ -d "$ROOT/RUNBOOKS" ]; then
  for rb in "$HARNESS/harness/RUNBOOKS"/*.md; do
    [ -f "$rb" ] || continue
    b="$(basename "$rb")"
    [ -f "$ROOT/RUNBOOKS/$b" ] || continue
    cmp -s "$rb" "$ROOT/RUNBOOKS/$b" && continue
    if grep -q "$b" "$ROOT"/CHANGES/*.log 2>/dev/null; then
      echo "note: RUNBOOKS/$b отличается от шаблона — расхождение записано в CHANGES"
    else
      echo "WARN: RUNBOOKS/$b отличается от шаблона и не записан в CHANGES"
      echo "      либо приведи к шаблону, либо объясни строкой в CHANGES"
      warn=$((warn + 1))
    fi
  done
fi

# 5. целостность кода: MANIFEST.sha256 против дерева профиля
sha_of() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else sha256sum "$1" | awk '{print $1}'
  fi
}
MAN="$HARNESS/MANIFEST.sha256"
if [ ! -f "$MAN" ]; then
  echo "SKIP: нет MANIFEST.sha256 — целостность кода не проверялась (в шаблоне его генерит opsbin/ops-release.sh)"
elif ! command -v shasum >/dev/null 2>&1 && ! command -v sha256sum >/dev/null 2>&1; then
  echo "SKIP: нет shasum/sha256sum — целостность кода не проверялась"
else
  changed=""
  while read -r hash rel; do
    [ -n "${rel:-}" ] || continue
    f="$HARNESS/$rel"
    if [ ! -f "$f" ]; then
      changed="$changed
      нет файла: $rel"
    elif [ "$(sha_of "$f")" != "$hash" ]; then
      changed="$changed
      изменён: $rel"
    fi
  done < "$MAN"
  if [ -n "$changed" ]; then
    echo "FAIL: код профиля разошёлся с MANIFEST.sha256:$changed"
    echo "      правки кода — только в репозитории, потом push и hermes profile update"
    fail=1
  fi
  # обратная сторона: файл, которого в манифесте нет, — тоже правка руками
  extra=""
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    case "$rel" in .DS_Store|*/.*) continue ;; esac
    grep -q "  $rel\$" "$MAN" || extra="$extra
      лишний: $rel"
  done <<EOF
$(cd "$HARNESS" && for d in bin harness schema scripts; do
    [ -d "$d" ] && find "$d" -type f ! -name '.DS_Store' | LC_ALL=C sort
  done)
EOF
  if [ -n "$extra" ]; then
    echo "WARN: в коде профиля есть файлы вне MANIFEST.sha256:$extra"
    echo "      либо они лишние, либо манифест не пересобран (opsbin/ops-release.sh)"
    warn=$((warn + 1))
  fi
fi

if [ "$fail" -eq 0 ]; then
  if [ "$warn" -gt 0 ]; then
    echo "PASS: версия, обёртка и шаблоны совпадают (предупреждений: $warn)"
  else
    echo "PASS: версия, обёртка и шаблоны совпадают"
  fi
  exit 0
fi
exit 1
