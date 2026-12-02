#!/usr/bin/env bash
# check-cards-vs-state.sh — панель не врёт о том, что уже сделано.
#
# PASS: нет расхождений между тем, что лежит в домене, и уровнем в STATE.md.
# Ловит два случая, которые иначе живут неделями:
#   1. в домене есть карточки, а STATE.md держит уровень 0 («слепо»);
#   2. карточка хоста без address/transport или с пустым rollback — обёртка
#      ops-ssh такой хост не увидит, а откат не определены;
#   3. карточка сервиса без host: hosts/<id> или со ссылкой на несуществующий
#      хост — «где живёт сервис» описано текстом, а не машинной связью.
# Уровень 1 («со слов») с карточками — законно: карточка ещё не подтверждена
# командой.
set -u

ROOT="${OPS_DATA:-}"
if [ -z "$ROOT" ]; then
  for c in "$PWD" "$(cd "$(dirname "$0")/../.." && pwd)"; do
    [ -f "$c/STATE.md" ] && ROOT="$c" && break
  done
fi
[ -n "$ROOT" ] || { echo "FAIL: не найден инстанс — задай OPS_DATA"; exit 1; }

ST="$ROOT/STATE.md"
[ -f "$ST" ] || { echo "FAIL: нет STATE.md"; exit 1; }
fail=0

level_of() {
  awk -F'|' -v d="\`$1\`" 'index($2, d) {gsub(/[[:space:]]/,"",$3); print $3; exit}' "$ST"
}

# Домены, у которых карточки лежат файлами
for dom in ASSETS/hosts ASSETS/net ASSETS/services ASSETS/accounts ASSETS/people VENDORS REGISTRY BACKUPS; do
  dir="$ROOT/$dom"
  [ -d "$dir" ] || continue
  have=0
  for f in "$dir"/*.md; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in .*|_index.md) continue ;; esac
    # карточка = файл с YAML-шапкой и полем type; структурные документы домена
    # (ASSETS/net/*.md) шапки не имеют и карточками не считаются
    [ "$(head -1 "$f")" = "---" ] || continue
    grep -q '^type:' "$f" || continue
    have=$((have + 1))
  done
  cards=$have
  [ "$cards" -eq 0 ] && continue
  lvl="$(level_of "$dom")"
  if [ "${lvl:-0}" = "0" ]; then
    echo "FAIL: $dom — $cards карточек(и) при уровне 0 в STATE.md: панель врёт, подними уровень"
    fail=1
  fi
done

# Обязательные поля карточки хоста
for card in "$ROOT"/ASSETS/hosts/*.md; do
  [ -e "$card" ] || continue
  case "$(basename "$card")" in .*) continue;; esac
  name="$(basename "$card" .md)"
  addr=$(sed -n 's/^address:[[:space:]]*//p' "$card" | head -1 | tr -d '"'"'"' ')
  tr_=$(sed -n 's/^transport:[[:space:]]*//p' "$card" | head -1 | tr -d '"'"'"' ')
  rb=$(sed -n 's/^rollback:[[:space:]]*//p' "$card" | head -1 | tr -d '"'"'"' ')
  # port: необязателен (пусто = 22), но мусор в нём — молчаливый отказ доступа:
  # ssh уйдёт на «порт abc» и ответит так, что причину будут искать в ключах
  p=$(sed -n 's/^port:[[:space:]]*//p' "$card" | head -1 \
        | sed 's/[[:space:]]#.*$//' | sed -e "s/[\"']//g" -e 's/[[:space:]]*$//')
  if [ -n "${p:-}" ]; then
    case "$p" in
      *[!0-9]*) echo "FAIL: $name — port:'$p' (ожидается число 1-65535)"; fail=1 ;;
      *) if [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
           echo "FAIL: $name — port:$p вне диапазона 1-65535"; fail=1
         fi ;;
    esac
  fi
  [ -n "$addr" ] || { echo "FAIL: $name — пустое address:, ops-ssh такой хост не найдёт"; fail=1; }
  case "${tr_:-}" in ssh|local|http) ;; *) echo "FAIL: $name — transport:'${tr_:-}' (ожидается ssh|local|http)"; fail=1;; esac
  case "${rb:-}" in snapshot|image|config|none) ;; *) echo "FAIL: $name — rollback:'${rb:-}' (snapshot|image|config|none)"; fail=1;; esac
done

# Обязательные поля карточки сервиса: host: hosts/<id> — машина, где он живёт.
# Текст «живёт на …» глазами не проверяется: опечатка в имени хоста не ловится
# ничем, а вопрос «что крутится на машине X» требует grep. Поле host: делает
# связь машинной, поэтому пустое и висячее значение — FAIL.
for card in "$ROOT"/ASSETS/services/*.md; do
  [ -e "$card" ] || continue
  case "$(basename "$card")" in .*|_index.md) continue;; esac
  [ "$(head -1 "$card")" = "---" ] || continue
  grep -q '^type:[[:space:]]*service' "$card" || continue
  name="$(basename "$card" .md)"
  # значение без кавычек и хвостового комментария: шаблон пишет `host: ""   # …`
  h=$(sed -n 's/^host:[[:space:]]*//p' "$card" | head -1 \
        | sed 's/[[:space:]]#.*$//' | tr -d '\"'\'' ')
  if [ -z "${h:-}" ]; then
    echo "FAIL: $name — пустое или отсутствующее host:, сервис не привязан к машине"
    fail=1
    continue
  fi
  case "$h" in
    hosts/?*) hid="${h#hosts/}" ;;
    *) echo "FAIL: $name — host:'$h' (ожидается hosts/<id>)"; fail=1; continue ;;
  esac
  if [ ! -f "$ROOT/ASSETS/hosts/$hid.md" ]; then
    echo "FAIL: $name — host:$h, а карточки ASSETS/hosts/$hid.md нет"
    fail=1
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "PASS: карточки, уровни STATE.md и host: сервисов согласованы"
  exit 0
fi
exit 1
