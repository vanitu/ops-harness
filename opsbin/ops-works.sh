#!/usr/bin/env bash
# ops-works.sh — работы без листания каталога.
#
#   opsbin/ops-works.sh                     # незакрытые работы (то же, что active)
#   opsbin/ops-works.sh active              # todo | in_progress | blocked | review
#   opsbin/ops-works.sh done                # закрытые, свежие сверху (20 штук)
#   opsbin/ops-works.sh done --month 2026-11
#   opsbin/ops-works.sh done --day 2026-11-04
#   opsbin/ops-works.sh day 2026-11-04      # что было в этот день: работы, отчёты, CHANGES
#   opsbin/ops-works.sh month 2026-11       # сводка месяца
#   opsbin/ops-works.sh show W-003          # карточка и связанные файлы
#   opsbin/ops-works.sh stale [--days 14]   # незакрытые, которые висят дольше N дней
#   opsbin/ops-works.sh search <текст>      # по названию, цели и следующему шагу
#
# Работает по карточкам WORKS/W-*.md (и WORKS/_archive/*/W-*.md, если архив
# появится): поле status — источник истины, папка — нет.
set -u

ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$(dirname "$0")/.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA" >&2; exit 1; }
[ -f "$ROOT/STATE.md" ] || { echo "FAIL: $ROOT не инстанс (нет STATE.md)" >&2; exit 1; }

field() { grep -m1 -E "^$1:" "$2" 2>/dev/null | sed -e "s/^$1:[[:space:]]*//" -e 's/[[:space:]]*#.*$//' -e 's/^"//' -e 's/"$//'; }

# все карточки: рабочий каталог и архив, если он есть
cards() {
  for f in "$ROOT"/WORKS/W-*.md "$ROOT"/WORKS/_archive/*/W-*.md; do
    [ -f "$f" ] || continue
    printf '%s\n' "$f"
  done
}

# дни с даты; пусто, если дата кривая
days_since() {
  local s
  s="$(date -j -f "%Y-%m-%d" "$1" +%s 2>/dev/null || date -d "$1" +%s 2>/dev/null || true)"
  [ -n "$s" ] || return 1
  echo $(( ( $(date +%s) - s ) / 86400 ))
}

iso_today() { date +%Y-%m-%d; }

# одна строка про работу: ID | статус | класс | актив | открыта | следующий шаг
row() {
  local f="$1" id st cl as op ns age
  id="$(field id "$f")"; st="$(field status "$f")"; cl="$(field class "$f")"
  as="$(field asset "$f")"; op="$(field opened "$f")"; ns="$(field next_step "$f")"
  age=""
  [ -n "${op:-}" ] && age="$(days_since "$op" 2>/dev/null || true)"
  printf '%s | %s | %s | %s | %s%s | %s\n' \
    "${id:-?}" "${st:-?}" "${cl:-?}" "${as:-—}" "${op:-—}" \
    "${age:+ ($age дн)}" "${ns:-—}"
}

is_open() {
  case "$(field status "$1")" in
    todo|in_progress|blocked|review) return 0 ;;
    *) return 1 ;;
  esac
}

cmd_active() {
  local n=0
  while IFS= read -r f; do
    is_open "$f" || continue
    row "$f"; n=$((n + 1))
  done < <(cards | sort)
  [ "$n" -eq 0 ] && echo "незакрытых работ нет"
  return 0
}

cmd_done() {
  local month="" day="" limit=20
  while [ $# -gt 0 ]; do
    case "$1" in
      --month) month="${2:-}"; shift 2 ;;
      --day)   day="${2:-}"; shift 2 ;;
      --limit) limit="${2:-20}"; shift 2 ;;
      *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
  done
  local tmp; tmp="$(mktemp "${TMPDIR:-/tmp}/ops-works.XXXXXX")"
  while IFS= read -r f; do
    [ "$(field status "$f")" = "done" ] || continue
    printf '%s|%s|%s|%s|%s\n' \
      "$(field closed "$f")" "$(field id "$f")" "$(field title "$f")" \
      "$(field asset "$f")" "$(field report "$f")" >> "$tmp"
  done < <(cards)
  if [ -n "$day" ]; then
    grep "^$day|" "$tmp" 2>/dev/null
  elif [ -n "$month" ]; then
    grep "^$month" "$tmp" 2>/dev/null
  else
    sort -r "$tmp" | head -"$limit"
  fi | awk -F'|' 'NF>2 {printf "%s | %s | %s | %s | %s\n", $1, $2, $3, $4, $5}'
  [ -s "$tmp" ] || echo "закрытых работ нет"
  rm -f "$tmp"
}

cmd_show() {
  local id="${1:-}"
  [ -n "$id" ] || { echo "usage: ops-works.sh show W-NNN" >&2; exit 2; }
  local f
  f="$(cards | grep -E "/$id-" | head -1)"
  [ -n "$f" ] || { echo "нет карточки $id" >&2; exit 1; }
  echo "файл: $f"
  sed -n '1,200p' "$f"
  local plan report
  plan="$(field plan "$f")"; report="$(field report "$f")"
  [ -n "${plan:-}" ] && echo "план:   $plan"
  [ -n "${report:-}" ] && echo "отчёт:  $report"
}

cmd_stale() {
  local limit=14
  [ "${1:-}" = "--days" ] && limit="${2:-14}"
  local n=0
  while IFS= read -r f; do
    is_open "$f" || continue
    local op age
    op="$(field opened "$f")"
    [ -n "${op:-}" ] || continue
    age="$(days_since "$op" 2>/dev/null || true)"
    [ -n "${age:-}" ] || continue
    [ "$age" -ge "$limit" ] || continue
    row "$f"; n=$((n + 1))
  done < <(cards | sort)
  [ "$n" -eq 0 ] && echo "висящих работ нет (порог $limit дн.)"
  return 0
}

cmd_search() {
  local q="${1:-}"
  [ -n "$q" ] || { echo "usage: ops-works.sh search <текст>" >&2; exit 2; }
  local n=0
  while IFS= read -r f; do
    if field title "$f" | grep -qi -- "$q" || field next_step "$f" | grep -qi -- "$q" \
       || grep -qi -- "$q" "$f"; then
      row "$f"; n=$((n + 1))
    fi
  done < <(cards | sort)
  [ "$n" -eq 0 ] && echo "по '$q' ничего не нашлось"
  return 0
}

cmd_day() {
  local day="${1:-}"
  [ -n "$day" ] || { echo "usage: ops-works.sh day YYYY-MM-DD" >&2; exit 2; }
  echo "== $day"
  local found=0
  # работы, открытые в этот день
  local opens; opens="$(cards | while IFS= read -r f; do
      [ "$(field opened "$f")" = "$day" ] && printf '%s | %s\n' "$(field id "$f")" "$(field title "$f")"
    done)"
  if [ -n "$opens" ]; then echo; echo "-- работы открыты:"; printf '%s\n' "$opens"; found=1; fi
  # работы, закрытые в этот день
  local closes; closes="$(cards | while IFS= read -r f; do
      [ "$(field closed "$f")" = "$day" ] && printf '%s | %s\n' "$(field id "$f")" "$(field title "$f")"
    done)"
  if [ -n "$closes" ]; then echo; echo "-- работы закрыты:"; printf '%s\n' "$closes"; found=1; fi
  # отчёты за этот день
  if ls "$ROOT"/REPORTS/*"$day"*.md >/dev/null 2>&1; then
    echo; echo "-- отчёты:"; for r in "$ROOT"/REPORTS/*"$day"*.md; do [ -f "$r" ] && echo "$(basename "$r")"; done
    found=1
  fi
  # строки CHANGES за этот день
  if grep -h "^$day" "$ROOT"/CHANGES/*.log >/dev/null 2>&1; then
    echo; echo "-- изменения:"; grep -h "^$day" "$ROOT"/CHANGES/*.log | cut -c1-160; found=1
  fi
  [ "$found" -eq 0 ] && echo "(следов за этот день нет)"
  return 0
}

cmd_month() {
  local month="${1:-}"
  [ -n "$month" ] || { echo "usage: ops-works.sh month YYYY-MM" >&2; exit 2; }
  echo "== $month"
  echo
  echo "-- закрыто работ: $(cmd_done --month "$month" | grep -c . )"
  echo "-- открыто работ: $(cards | while IFS= read -r f; do
      case "$(field opened "$f")" in "$month"*) echo x;; esac; done | grep -c .)"
  echo "-- строк в CHANGES: $(grep -h "^$month" "$ROOT"/CHANGES/*.log 2>/dev/null | grep -c . )"
  echo "-- отчётов: $(ls "$ROOT"/REPORTS/*"$month"*.md 2>/dev/null | wc -l | tr -d ' ')"
  echo
  echo "-- по дням:"
  for d in $(cmd_done --month "$month" | awk -F' \\| ' '{print $1}' | sort -u); do
    printf '%s  %s\n' "$d" "$(cmd_done --day "$d" | grep -c . ) закрыто"
  done
  return 0
}

case "${1:-active}" in
  active)      shift || true; cmd_active ;;
  done)        shift || true; cmd_done "$@" ;;
  show)        shift || true; cmd_show "$@" ;;
  stale)       shift || true; cmd_stale "$@" ;;
  search|grep) shift || true; cmd_search "$@" ;;
  day)         shift || true; cmd_day "$@" ;;
  month)       shift || true; cmd_month "$@" ;;
  -h|--help|help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) echo "unknown command: $1 (см. --help)" >&2; exit 2 ;;
esac
