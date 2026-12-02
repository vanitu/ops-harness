#!/usr/bin/env bash
# check-approvals.sh — согласие записано до работы, а не после.
#
# PASS: у каждой работы change/risky вне todo заполнены approval_requested,
#       approval_given и approval_by, и approval_given подтверждён строкой
#       granted в APPROVALS; у risky — ещё scope и expires, и согласие
#       не истекло на сегодня и на дату закрытия; класс из четырёх допустимых;
#       работы класса forbidden нет; каждая строка CHANGES и APPROVALS имеет
#       семь полей; APPROVALS ссылается на существующую работу, исход — из
#       списка; поле «почему» в CHANGES содержит W-NNN или -. Строка APPROVALS
#       без ссылки на работу допустима только до даты approvals_legacy_until
#       из LOCAL.md (тогда WARN, а не FAIL): правка журнала задним числом
#       запрещена, а у старых парков согласия писались до появления карточек.
set -u

# Каталог инстанса (данные). Задаётся OPS_DATA; иначе — текущий каталог, если в нём STATE.md.
ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$(dirname "$0")/../.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA на каталог с STATE.md"; exit 1; }
[ -f "$ROOT/STATE.md" ] || { echo "FAIL: $ROOT не инстанс (нет STATE.md)"; exit 1; }
WORKS="$ROOT/WORKS"
fail=0
today="$(date +%Y-%m-%d)"

# Отсечка legacy для журнала согласований: строки до этой даты могли писаться, когда
# карточки работ ещё не заводились, и правка журнала задним числом запрещена. Значение —
# данные инстанса (`approvals_legacy_until: YYYY-MM-DD` в LOCAL.md), а не код: у нового
# парка отсечки нет, и каждая строка обязана ссылаться на работу.
legacy_until=""
if [ -f "$ROOT/LOCAL.md" ]; then
  legacy_until="$(sed -n 's/^approvals_legacy_until:[[:space:]]*//p' "$ROOT/LOCAL.md" | head -1 \
    | sed 's/[[:space:]]*#.*$//' | tr -d '"' | sed 's/[[:space:]]*$//')"
fi

field() {
  grep -m1 -E "^$1:" "$2" 2>/dev/null \
    | sed -E "s/^$1:[[:space:]]*//; s/[[:space:]]*#.*$//; s/^\"//; s/\"$//" \
    | sed -E 's/[[:space:]]+$//'
}

work_exists() {
  local f
  for f in "$WORKS/$1.md" "$WORKS/$1"-*.md; do
    [ -f "$f" ] && return 0
  done
  return 1
}

# папка плана по ID (P-001 или P-001-<слаг>)
plan_dir() {
  for d in "$ROOT/PLANS/$1" "$ROOT/PLANS/$1"-*/; do
    [ -d "$d" ] && { printf '%s' "$d"; return 0; }
  done
  return 1
}

# 1. Работы: класс и согласие
for f in "$WORKS"/W-*.md; do
  [ -f "$f" ] || continue
  wid="$(field id "$f")"; [ -n "$wid" ] || wid="$(basename "$f" .md)"
  # ID сводим к W-NNN: карточка без `id:` с именем W-021-<слаг>.md иначе
  # ищется в журнале по всему имени файла и даёт ложный FAIL.
  case "$wid" in
    W-[0-9][0-9][0-9]) ;;
    *) wnorm="$(printf '%s' "$wid" | grep -oE 'W-[0-9]{3}' | head -1)"
       [ -n "${wnorm:-}" ] && wid="$wnorm" ;;
  esac
  cl="$(field class "$f")"
  st="$(field status "$f")"
  case "$cl" in
    read|change|risky) ;;
    forbidden)
      echo "FAIL: $wid — класс forbidden: такой работы не может существовать"
      fail=1; continue ;;
    "")
      echo "FAIL: $wid — нет поля class"
      fail=1; continue ;;
    *)
      echo "FAIL: $wid — класс '$cl' не из read|change|risky|forbidden"
      fail=1; continue ;;
  esac
  case "$cl" in change|risky) ;; *) continue ;; esac

  # политика хранения: ссылка должна вести на утверждённый план
  pol="$(field policy "$f")"
  if [ -n "${pol:-}" ]; then
    case "$pol" in
      P-[0-9][0-9][0-9]) ;;
      *) echo "FAIL: $wid — policy '$pol' не вида P-NNN"; fail=1 ;;
    esac
    if dir="$(plan_dir "$pol")"; then
      pst="$(field status "$dir/PLAN.md")"
      case "$pst" in
        approved|active) ;;
        *) echo "FAIL: $wid — политика $pol не утверждена (status '${pst:-нет}')"; fail=1 ;;
      esac
    else
      echo "FAIL: $wid — политика $pol: папки плана нет"
      fail=1
    fi
  fi

  case "$st" in in_progress|review|done) ;; *) continue ;; esac

  for k in approval_requested approval_given approval_by; do
    if [ -z "$(field "$k" "$f")" ]; then
      echo "FAIL: $wid ($cl, $st) — не заполнено $k"
      fail=1
    fi
  done
  if [ "$cl" = "risky" ]; then
    for k in approval_scope approval_expires; do
      if [ -z "$(field "$k" "$f")" ]; then
        echo "FAIL: $wid (risky) — не заполнено $k"
        fail=1
      fi
    done
  fi
  exp="$(field approval_expires "$f")"
  case "${exp:-}" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
      if [ "$st" = "in_progress" ] && [ "$exp" \< "$today" ]; then
        echo "FAIL: $wid — согласие истекло $exp, а работа в in_progress"
        fail=1
      fi
      closed="$(field closed "$f")"
      case "${closed:-}" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
          if [ "$exp" \< "$closed" ]; then
            echo "FAIL: $wid — закрыта $closed, а согласие истекло $exp"
            fail=1
          fi ;;
      esac ;;
  esac

  # Согласие должно быть подтверждено строкой granted в журнале (§3.1.4):
  # карточка без строки в APPROVALS — фиктивное «да».
  if [ -n "$(field approval_given "$f")" ]; then
    if ! grep -hE "^[^#|]*\|[[:space:]]*${wid}[[:space:]]*\|" "$ROOT"/APPROVALS/*.log 2>/dev/null \
        | awk -F'|' '$5 ~ /^[[:space:]]*granted[[:space:]]*$/ {found=1} END {exit !found}'; then
      echo "FAIL: $wid — approval_given в карточке, а строки granted в APPROVALS нет"
      fail=1
    fi
  fi
done

# 2. Журнал изменений: семь полей и существующая работа
for f in "$ROOT"/CHANGES/*.log; do
  [ -f "$f" ] || continue
  n=0
  while IFS= read -r line; do
    n=$((n + 1))
    case "$line" in ''|'#'*) continue ;; esac
    fields="$(printf '%s' "$line" | awk -F'|' '{print NF}')"
    if [ "${fields:-0}" -ne 7 ]; then
      echo "FAIL: $(basename "$f"):$n — полей $fields, нужно 7 (…| кто | разрешил)"
      fail=1
      continue
    fi
    why="$(printf '%s' "$line" | awk -F'|' '{print $4}' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    case "${why:-}" in
      -) ;;
      *W-[0-9][0-9][0-9]*)
        w="$(printf '%s' "$why" | grep -oE 'W-[0-9]{3}' | head -1)"
        if [ -n "${w:-}" ] && ! work_exists "$w"; then
          echo "FAIL: $(basename "$f"):$n — ссылка на $w, работы нет"
          fail=1
        fi ;;
      *) echo "FAIL: $(basename "$f"):$n — в поле «почему» должен быть W-NNN или -"
         fail=1 ;;
    esac
  done < "$f"
done

# 3. Журнал согласований: семь полей, исход из списка, работа существует
for f in "$ROOT"/APPROVALS/*.log; do
  [ -f "$f" ] || continue
  n=0
  while IFS= read -r line; do
    n=$((n + 1))
    case "$line" in ''|'#'*) continue ;; esac
    fields="$(printf '%s' "$line" | awk -F'|' '{print NF}')"
    if [ "${fields:-0}" -ne 7 ]; then
      echo "FAIL: $(basename "$f"):$n — полей $fields, нужно 7 (…| исход | кто | дословно)"
      fail=1
      continue
    fi
    w="$(printf '%s' "$line" | awk -F'|' '{print $2}' | grep -oE 'W-[0-9]{3}' || true)"
    outcome="$(printf '%s' "$line" | awk -F'|' '{print $5}' | tr -d ' ')"
    case "${outcome:-}" in
      granted|denied|expired|pending) ;;
      *) echo "FAIL: $(basename "$f"):$n — исход '$outcome' не из pending|granted|denied|expired"; fail=1 ;;
    esac
    if [ -z "${w:-}" ]; then
      when="$(printf '%s' "$line" | awk -F'|' '{print $1}' \
        | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | cut -c1-10)"
      if [ -n "$legacy_until" ] && [ -n "$when" ] && [[ "$when" < "$legacy_until" ]]; then
        echo "WARN: $(basename "$f"):$n — строка $when без W-NNN, до отсечки legacy $legacy_until: остаётся как есть"
      else
        echo "FAIL: $(basename "$f"):$n — нет ссылки на W-NNN"
        fail=1
      fi
    elif ! work_exists "$w"; then
      echo "FAIL: $(basename "$f"):$n — ссылка на $w, работы нет"
      fail=1
    fi
  done < "$f"
done

if [ "$fail" -eq 0 ]; then
  echo "PASS: согласования и журналы согласованы"
  exit 0
fi
exit 1
