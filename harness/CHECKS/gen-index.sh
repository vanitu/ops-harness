#!/usr/bin/env bash
# gen-index.sh — пересобирает INDEX.md из состояния дерева.
#
# INDEX.md руками не правится: это панель, а не документ. Всё, что здесь
# появляется, выведено из карточек WORKS/, INCIDENTS/, REGISTRY/, REPORTS/
# и CHECKS/_results/.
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
OUT="$ROOT/INDEX.md"
TMP="$OUT.tmp"
LIST="$OUT.list.tmp"
field() { grep -m1 -E "^$1:" "$2" 2>/dev/null | sed -E "s/^$1:[[:space:]]*//; s/[[:space:]]*#.*$//; s/^\"//; s/\"$//"; }

# дней до даты; отрицательное значение = просрочено. BSD и GNU date.
days_until() {
  local s t
  s="$(date -j -f "%Y-%m-%d" "$1" +%s 2>/dev/null || true)"
  [ -n "$s" ] || s="$(date -d "$1" +%s 2>/dev/null || true)"
  [ -n "$s" ] || return 1
  t="$(date +%s)"
  echo $(( (s - t) / 86400 ))
}

works_total=0; works_active=0; plans_draft=0; plans_approved=0; inc_open=0; expiring=0; bk_bad=0; pending=0

# WORKS/_index.md — работы по датам, чтобы не искать руками по каталогу.
# Активные сверху, закрытые сгруппированы по месяцам; источник — поле status.
works_index() {
  local out="$ROOT/WORKS/_index.md" act="$ROOT/WORKS/.act.tmp" done_f="$ROOT/WORKS/.done.tmp"
  [ -d "$ROOT/WORKS" ] || return 0
  : > "$act"; : > "$done_f"
  local f st
  for f in "$ROOT"/WORKS/W-*.md "$ROOT"/WORKS/_archive/*/W-*.md; do
    [ -f "$f" ] || continue
    st="$(field status "$f")"
    case "${st:-}" in
      todo|in_progress|blocked|review)
        printf '%s|%s|%s|%s|%s|%s\n' "$(field id "$f")" "$st" "$(field class "$f")" \
          "$(field asset "$f")" "$(field opened "$f")" "$(field next_step "$f")" >> "$act" ;;
      done)
        printf '%s|%s|%s|%s|%s|%s\n' "$(field closed "$f")" "$(field id "$f")" \
          "$(field title "$f")" "$(field asset "$f")" "$(field class "$f")" \
          "$(field report "$f")" >> "$done_f" ;;
    esac
  done
  {
    echo "# Работы — индекс"
    echo
    echo "Собрано \`CHECKS/gen-index.sh\` из карточек \`WORKS/\`. Руками не правится."
    echo
    echo "<!-- GENERATED:start works -->"
    echo "## Незакрытые"
    echo
    if [ -s "$act" ]; then
      printf '| ID | Статус | Класс | Актив | Открыта | Следующий шаг |\n|---|---|---|---|---|---|\n'
      sort "$act" | awk -F'|' '{ printf "| %s | %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5, $6 }'
    else
      echo "*(незакрытых нет)*"
    fi
    echo
    echo "## Закрытые по датам"
    echo
    if [ -s "$done_f" ]; then
      sort -r "$done_f" | awk -F'|' '
        { m = substr($1, 1, 7)
          if (m != cur) { printf "\n### %s\n\n| Закрыто | ID | Работа | Актив | Класс | Отчёт |\n|---|---|---|---|---|---|\n", m; cur = m }
          for (i = 1; i <= 6; i++) if ($i == "") $i = "—"
          printf "| %s | %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5, $6 }'
    else
      echo "*(закрытых нет)*"
    fi
    echo
    echo "<!-- GENERATED:end -->"
  } > "$out"
  rm -f "$act" "$done_f"
}

# WORKS/_active.md — короткая панель активных. Раньше была ручной и разошлась
# с фактом; теперь собирается из тех же карточек.
works_active() {
  local out="$ROOT/WORKS/_active.md" n=0 f
  [ -d "$ROOT/WORKS" ] || return 0
  {
    echo "# Работы в процессе"
    echo
    echo "Собрано \`CHECKS/gen-index.sh\` из поля \`status\`. Руками не правится:"
    echo "правка затрётся следующим прогоном панели. Полный список — \`WORKS/_index.md\`."
    echo
    for f in "$ROOT"/WORKS/W-*.md; do
      [ -f "$f" ] || continue
      case "$(field status "$f")" in
        todo|in_progress|blocked|review) ;;
        *) continue ;;
      esac
      printf '%s | %s | %s | %s | %s\n' "$(field id "$f")" "$(field title "$f")" \
        "$(field class "$f")" "$(field next_step "$f")" "$(field opened "$f")"
      n=$((n + 1))
    done
    [ "$n" -eq 0 ] && echo "*(незакрытых работ нет)*"
  } > "$out"
}
{
  echo "# INDEX — $([ -n "${OPS_NOW:-}" ] && echo "$OPS_NOW" || date '+%Y-%m-%d %H:%M')"
  echo
  echo "Собрано \`CHECKS/gen-index.sh\`. Руками не правится — правка будет затёрта."
  echo

  echo "## Не покрыто"
  echo
  if [ -f "$ROOT/STATE.md" ]; then
    uncovered=0
    while IFS='|' read -r p1 dom lvl known need p6; do
      case "$dom" in *'`'*) ;; *) continue ;; esac
      l="$(printf '%s' "$lvl" | tr -d ' ')"
      case "$l" in
        0|1) uncovered=$((uncovered + 1))
          printf -- '- %s — уровень %s, нужно: %s\n' \
            "$(printf '%s' "$dom" | tr -d ' `')" "$l" \
            "$(printf '%s' "$need" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')" ;;
      esac
    done < "$ROOT/STATE.md"
    [ "$uncovered" -eq 0 ] && echo "*(все домены на уровне 2 и выше — состояние видно в INDEX)*"
  else
    echo "*(STATE.md нет — покрытие неизвестно)*"
  fi
  echo

  echo "## Инциденты"
  echo
  if ls "$ROOT"/INCIDENTS/I-*.md >/dev/null 2>&1; then
    printf '| ID | Что | Важность | Статус | С какого |\n|---|---|---|---|---|\n'
    for f in "$ROOT"/INCIDENTS/I-*.md; do
      [ -f "$f" ] || continue
      st="$(field status "$f")"
      case "${st:-}" in
        open|investigating|monitoring) inc_open=$((inc_open + 1))
          printf '| %s | %s | %s | %s | %s |\n' \
            "$(field id "$f")" "$(field title "$f")" "$(field severity "$f")" \
            "$st" "$(field opened "$f")" ;;
      esac
    done
    [ "$inc_open" -eq 0 ] && echo "*(открытых нет)*"
  else
    echo "*(инцидентов не было)*"
  fi
  echo

  echo "## Сроки: истекает в ближайшие 60 дней"
  echo
  : > "$LIST"
  for f in "$ROOT"/REGISTRY/*.md "$ROOT"/REGISTRY/*/*.md; do
    case "$(basename "$f")" in _index.md) continue ;; esac
    [ -f "$f" ] || continue
    e="$(field expires "$f")"
    case "${e:-}" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
      *) continue ;;
    esac
    d="$(days_until "$e" || true)"
    [ -n "${d:-}" ] || continue
    if [ "$d" -le 60 ]; then
      expiring=$((expiring + 1))
      printf '%s|%s|%s|%s\n' "$d" "$e" "$(field kind "$f")" "$(field title "$f")" >> "$LIST"
    fi
  done
  if [ -s "$LIST" ]; then
    printf '| Дней | Дата | Тип | Что |\n|---|---|---|---|\n'
    sort -n -t'|' -k1,1 "$LIST" | while IFS='|' read -r d e k t; do
      [ "$d" -lt 0 ] && d="просрочено ($d)"
      printf '| %s | %s | %s | %s |\n' "$d" "$e" "$k" "$t"
    done
    echo
    echo "За 60 дней — либо продление планом/работой, либо явное «пусть истекает» в карточке."
  else
    echo "*(в ближайшие 60 дней ничего не истекает)*"
  fi
  rm -f "$LIST"
  echo

  echo "## Бэкапы без проверки восстановления"
  echo
  for f in "$ROOT"/BACKUPS/*.md; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in _index.md) continue ;; esac
    last="$(field last_restore "$f")"
    if [ -z "${last:-}" ]; then
      bk_bad=$((bk_bad + 1))
      printf -- '- %s — проверки восстановления не было\n' "$(field title "$f")"
    else
      d="$(days_until "$last" || true)"
      if [ -n "${d:-}" ] && [ "$d" -lt -90 ]; then
        bk_bad=$((bk_bad + 1))
        printf -- '- %s — проверка %s, просрочена на %s дн.\n' \
          "$(field title "$f")" "$last" "$(( -d - 90 ))"
      fi
    fi
  done
  [ "$bk_bad" -eq 0 ] && echo "*(у всех задач была проверка за последние 90 дней)*"
  echo

  echo "## Работы в процессе"
  echo
  if ls "$ROOT"/WORKS/W-*.md >/dev/null 2>&1; then
    printf '| ID | Цель | Статус | Класс | Следующий шаг |\n|---|---|---|---|---|\n'
    for f in "$ROOT"/WORKS/W-*.md; do
      [ -f "$f" ] || continue
      works_total=$((works_total + 1))
      st="$(field status "$f")"
      case "${st:-}" in
        in_progress|blocked|review) works_active=$((works_active + 1))
          printf '| %s | %s | %s | %s | %s |\n' \
            "$(field id "$f")" "$(field title "$f")" "$st" "$(field class "$f")" "$(field next_step "$f")" ;;
      esac
    done
    [ "$works_active" -eq 0 ] && echo "*(нет: все работы закрыты или ещё не начаты)*"
  else
    echo "*(работ нет)*"
  fi
  echo

  echo "## Сделано (последние 10)"
  echo
  : > "$LIST"
  for f in "$ROOT"/WORKS/W-*.md; do
    [ -f "$f" ] || continue
    [ "$(field status "$f")" = "done" ] || continue
    printf '%s|%s|%s|%s|%s\n' "$(field closed "$f")" "$(field id "$f")" \
      "$(field title "$f")" "$(field asset "$f")" "$(field report "$f")" >> "$LIST"
  done
  if [ -s "$LIST" ]; then
    printf '| Закрыто | ID | Работа | Актив | Отчёт |\n|---|---|---|---|---|\n'
    sort -r "$LIST" | head -10 | while IFS='|' read -r c i t a r; do
      printf '| %s | %s | %s | %s | %s |\n' "${c:-—}" "$i" "$t" "${a:-—}" "$(basename "${r:-—}")"
    done
    echo
    echo "Полный список по датам — \`WORKS/_index.md\`; поиск по дням — \`opsbin/ops-works.sh day <дата>\`."
  else
    echo "*(закрытых работ нет)*"
  fi
  rm -f "$LIST"
  echo

  echo "## Ждут решения"
  echo
  : > "$LIST"
  for f in "$ROOT"/WORKS/W-*.md; do
    [ -f "$f" ] || continue
    cl="$(field class "$f")"
    case "$cl" in change|risky) ;; *) continue ;; esac
    st="$(field status "$f")"
    case "$st" in todo|in_progress|blocked|review) ;; *) continue ;; esac
    if [ -n "$(field approval_given "$f")" ]; then
      exp="$(field approval_expires "$f")"
      case "${exp:-}" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
          d="$(days_until "$exp" || true)"
          if [ -n "${d:-}" ] && [ "$d" -lt 0 ]; then
            pending=$((pending + 1))
            printf '| %s | %s | %s | согласие истекло %s |\n' \
              "$(field id "$f")" "$cl" "$(field title "$f")" "$exp" >> "$LIST"
          fi ;;
      esac
    else
      pending=$((pending + 1))
      printf '| %s | %s | %s | %s |\n' \
        "$(field id "$f")" "$cl" "$(field title "$f")" \
        "$(field approval_requested "$f")" >> "$LIST"
    fi
  done
  if [ -s "$LIST" ]; then
    printf '| ID | Класс | Что | Запрошено / истекло |\n|---|---|---|---|\n'
    cat "$LIST"
    echo
    echo "Без строки «да» в \`APPROVALS/\` работа не начинается."
  else
    echo "*(нет: всё согласовано или запросов не было)*"
  fi
  rm -f "$LIST"
  echo

  echo "## Планы на панели"
  echo
  if ls -d "$ROOT"/PLANS/P-*/ >/dev/null 2>&1; then
    for d in "$ROOT"/PLANS/P-*/; do
      [ -f "$d/PLAN.md" ] || continue
      st="$(field status "$d/PLAN.md")"
      case "${st:-}" in
        draft) plans_draft=$((plans_draft + 1)) ;;
        approved) plans_approved=$((plans_approved + 1)) ;;
      esac
    done
    echo "- в черновиках: $plans_draft"
    echo "- утверждено, работ ещё нет: $plans_approved"
  else
    echo "*(планов нет)*"
  fi
  echo

  echo "## Последние отчёты"
  echo
  last="$(ls -1t "$ROOT"/REPORTS/*.md 2>/dev/null | head -5 || true)"
  if [ -n "${last:-}" ]; then
    for r in $last; do echo "- $(basename "$r")"; done
  else
    echo "*(отчётов нет)*"
  fi
  echo

  echo "## Красные проверки"
  echo
  res="$(ls -1t "$ROOT"/CHECKS/_results/*.md 2>/dev/null | head -1 || true)"
  if [ -n "${res:-}" ]; then
    reds="$(grep -h 'FAIL' "$res" 2>/dev/null || true)"
    if [ -n "$reds" ]; then
      echo "Последний прогон: \`$(basename "$res")\`"
      echo '```'
      printf '%s\n' "$reds"
      echo '```'
    else
      echo "Последний прогон \`$(basename "$res")\`: всё зелёное."
    fi
  else
    echo "*(прогонов ещё не было)*"
  fi
  echo
  echo "---"
  echo "Инцидентов открыто: $inc_open · сроков в 60 днях: $expiring · бэкапов без проверки: $bk_bad · работ всего: $works_total (в процессе $works_active) · ждут решения: $pending"
} > "$TMP"

mv "$TMP" "$OUT"
works_index
works_active
echo "PASS: INDEX.md собран (инцидентов $inc_open, сроков $expiring, бэкапов без проверки $bk_bad, работ $works_total/$works_active, черновиков планов $plans_draft)"
