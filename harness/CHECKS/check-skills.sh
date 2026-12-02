#!/usr/bin/env bash
# check-skills.sh — знание лежит там, где его не потеряют.
#
# Проверяет три вещи:
#   1. локальные навыки инстанса (skills-local/local-*/SKILL.md) имеют frontmatter
#      с name/description, имя с префиксом local-, и не содержат секретов;
#   2. установленная копия мастер-навыка в профилях не разошлась с шаблоном —
#      иначе знание живёт в копии и умрёт при следующей установке;
#   3. если расхождение есть, в INBOX должен лежать proposal: дрейф без
#      предложения — это тихая потеря, а не работа.
set -u

ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$(dirname "$0")/../.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA"; exit 1; }

HARNESS="$(cd "$(dirname "$0")/../.." && pwd)"
fail=0

# 1. локальные навыки
if [ -d "$ROOT/skills-local" ]; then
  for d in "$ROOT"/skills-local/*/; do
    [ -d "$d" ] || continue
    name="$(basename "$d")"
    card="$d/SKILL.md"
    if [ ! -f "$card" ]; then
      echo "FAIL: skills-local/$name — нет SKILL.md"; fail=1; continue
    fi
    case "$name" in local-*) ;; *) echo "FAIL: skills-local/$name — имя без префикса local-"; fail=1;; esac
    grep -q '^name:' "$card" || { echo "FAIL: skills-local/$name — нет поля name:"; fail=1; }
    grep -q '^description:' "$card" || { echo "FAIL: skills-local/$name — нет поля description:"; fail=1; }
    if grep -InE --include='SKILL.md' '^[[:space:]]*(password|passwd|token|api_key)[[:space:]]*[:=][[:space:]]*[^[:space:]<>"'"'"'`]{4,}' "$card" >/dev/null 2>&1; then
      echo "FAIL: skills-local/$name — похоже на секрет значением (нужна ссылка secret:)"; fail=1
    fi
  done
fi

# 2. дрейф установленной копии мастера — сравнивается весь каталог, а не только
# SKILL.md: reference-файлы уезжают ровно так же и так же молча.
# Область проверки задаётся явно: OPS_PROFILE_SKILLS или строка
# `profile_skills:` в LOCAL.md (несколько корней — через пробел). Без этого чеки
# в тестовом инстансе ловили бы чужие профили на машине агента.
MASTER_DIR="$HARNESS/skills/system/sysadmin-ops-repo"
[ -d "$MASTER_DIR" ] || { echo "FAIL: нет мастер-навыка в шаблоне: $MASTER_DIR"; exit 1; }

expand_home() {
  case "$1" in
    "~")   printf '%s' "$HOME" ;;
    "~/"*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
    *)     printf '%s' "$1" ;;
  esac
}

PROFILE_SKILLS="${OPS_PROFILE_SKILLS:-}"
if [ -z "$PROFILE_SKILLS" ] && [ -f "$ROOT/LOCAL.md" ]; then
  PROFILE_SKILLS="$(sed -n 's/^profile_skills:[[:space:]]*//p' "$ROOT/LOCAL.md" | head -1 | tr -d '"')"
fi
drift=0
if [ -z "$PROFILE_SKILLS" ]; then
  echo "SKIP: profile_skills не задан (LOCAL.md) — дрейф установленной копии не проверялся"
else
  for root in $PROFILE_SKILLS; do
    root="$(expand_home "$root")"
    # путь из LOCAL.md, который не существует, — это FAIL, а не «нечего проверять»:
    # раньше чек на таком пути молча зеленел, и дрейф копий жил незамеченным
    if [ ! -d "$root" ]; then
      echo "FAIL: profile_skills указывает на несуществующий каталог: $root"
      echo "      проверь строку profile_skills: в LOCAL.md (опечатка или тильда)"
      drift=1; fail=1; continue
    fi
    inst="$root/system/sysadmin-ops-repo"
    if [ ! -d "$inst" ]; then
      echo "note: копии мастера нет в $root — пропускаю (навык не установлен)"
      continue
    fi
    d="$(diff -r "$MASTER_DIR" "$inst" 2>&1)"
    if [ -n "$d" ]; then
      echo "FAIL: копия навыка разошлась с мастером: $inst"
      printf '%s\n' "$d" | head -6 | sed 's/^/      /'
      echo "      знание из копии уйдёт при следующей ops-install-skill.sh —"
      echo "      перенеси его в шаблон и обнови копию"
      drift=1; fail=1
    fi
  done
fi

# 3. незакрытое предложение объясняет дрейф
if [ "$drift" -eq 1 ]; then
  if ls "$ROOT"/INBOX/SKILL-PROPOSAL-*.md >/dev/null 2>&1; then
    echo "note: в INBOX есть предложение по навыку — дрейф объяснён, ждёт решения владельца"
  else
    echo "FAIL: дрейф без предложения в INBOX/SKILL-PROPOSAL-<дата>.md"
    fail=1
  fi
fi

if [ "$fail" -eq 0 ]; then
  echo "PASS: навыки на месте (локальные корректны, копии мастера совпадают)"
  exit 0
fi
exit 1
