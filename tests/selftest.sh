#!/usr/bin/env bash
# selftest.sh — проверка harness на одноразовых инстансах.
# Запуск: bash tests/selftest.sh   (данные пользователя не трогаются)
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
# Наследованные из окружения переменные ломают сценарии: gen-index находит
# чужой инстанс, секреты пишутся не туда, а обёртка доступа берёт чужой ключ
# (OPS_SSH_KEY=/dev/null из ручной проверки превращал «ключ парка» в /dev/null
# и падал непонятным «не взял ключ парка»).
unset OPS_DATA SOPS_AGE_KEY_FILE OPS_SSH_KEY OPS_SSH_USER OPS_SSH_WRAPPER OPS_KEYS_DIR OPS_KEYDIR 2>/dev/null || true
TMP="$(mktemp -d "${TMPDIR:-/tmp}/ops-selftest.XXXXXX")"
MON="$(date +%Y-%m)"
# Даты в сценариях считаются от сегодняшнего дня: зашитая дата «в будущем»
# через месяц превращает зелёный тест в красный, а не в находку.
day() { # day -30 → YYYY-MM-DD
  if date -v-1d +%F >/dev/null 2>&1; then date -v"$1"d +%F
  else date -d "$1 days" +%F; fi
}
D_PAST="$(day -30)"
D_FUT="$(day +30)"
trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok() { echo "PASS: $1"; pass=$((pass + 1)); }
no() { echo "FAIL: $1"; fail=$((fail + 1)); }

# 1. init в пустой каталог
if bash "$HERE/opsbin/ops-init.sh" "$TMP/inst" --no-git >"$TMP/init.log" 2>&1; then
  ok "init пустого инстанса"
else
  no "init пустого инстанса"; cat "$TMP/init.log"
fi
for p in STATE.md AGENTS.md LOCAL.md INDEX.md .ops-version ASSETS/hosts PLANS CHECKS/_results _templates RUNBOOKS; do
  [ -e "$TMP/inst/$p" ] && ok "создан $p" || no "нет $p"
done

# 2. init не трогает непустой каталог
if bash "$HERE/opsbin/ops-init.sh" "$TMP/inst" --no-git >/dev/null 2>&1; then
  no "init затёр непустой каталог"
else
  ok "init отказался от непустого каталога"
fi

# 3. проверки зелёные на свежем инстансе
if OPS_DATA="$TMP/inst" bash "$HERE/opsbin/ops-check.sh" >"$TMP/check1.log" 2>&1; then
  ok "проверки на свежем инстансе ($(tail -1 "$TMP/check1.log"))"
else
  no "проверки на свежем инстансе"; sed -n '1,20p' "$TMP/check1.log"
fi

# 4. INDEX.md собирается и не пустой
[ -s "$TMP/inst/INDEX.md" ] && grep -q 'Не покрыто' "$TMP/inst/INDEX.md" \
  && ok "панель INDEX.md собрана" || no "панель INDEX.md пустая или без раздела «Не покрыто»"

# 5. поломка STATE.md ловится проверкой и краснеет в панели
cp "$TMP/inst/STATE.md" "$TMP/state.bak"
grep -v 'ASSETS/hosts' "$TMP/state.bak" > "$TMP/inst/STATE.md"
if OPS_DATA="$TMP/inst" bash "$HERE/opsbin/ops-check.sh" >"$TMP/check2.log" 2>&1; then
  no "check-state не заметил пропавший домен"
else
  grep -q 'ASSETS/hosts отсутствует' "$TMP/inst/CHECKS/_results/"*-check.md 2>/dev/null \
    && ok "check-state поймал пропавший домен" || no "нет внятного FAIL по домену"
fi
grep -q 'FAIL' "$TMP/inst/CHECKS/_results/"*-check.md 2>/dev/null \
  && ok "FAIL попал в CHECKS/_results" || no "FAIL не записан в _results"
cp "$TMP/state.bak" "$TMP/inst/STATE.md"

# 6. update сохраняет данные и локальные правила
mkdir -p "$TMP/inst/ASSETS/hosts"
printf -- '---\nid: host-01\nrollback: image\n---\n\n# host-01\n\n## Доступ\n\nops-ssh host-01\n' \
  > "$TMP/inst/ASSETS/hosts/host-01.md"
echo "локальная правка правил" >> "$TMP/inst/AGENTS.md"
echo "местное правило" >> "$TMP/inst/LOCAL.md"
if OPS_DATA="$TMP/inst" bash "$HERE/opsbin/ops-update.sh" >"$TMP/update1.log" 2>&1; then
  ok "update на инстансе с данными"
else
  no "update упал"; sed -n '1,20p' "$TMP/update1.log"
fi
[ -f "$TMP/inst/ASSETS/hosts/host-01.md" ] && ok "данные выжили после update" || no "данные пропали после update"
grep -q "локальная правка правил" "$TMP/inst/AGENTS.md" && ok "AGENTS.md инстанса не перезаписан" || no "AGENTS.md перезаписан"
[ -f "$TMP/inst/AGENTS.md.new" ] && ok "изменения шаблона легли в AGENTS.md.new" || no "нет AGENTS.md.new"
grep -q "местное правило" "$TMP/inst/LOCAL.md" && ok "LOCAL.md не тронут" || no "LOCAL.md испорчен"

# 7. миграции не запускаются повторно
if OPS_DATA="$TMP/inst" bash "$HERE/opsbin/ops-update.sh" >"$TMP/update2.log" 2>&1; then
  grep -q '001-init' "$TMP/inst/.ops-version" && ! grep -q '→ миграция 001-init' "$TMP/update2.log" \
    && ok "повторный update не гоняет миграции" || no "миграция запустилась повторно"
else
  no "повторный update упал"
fi

# 8. инстанс «из будущего» отвергается
sed 's/^schema=.*/schema=99/' "$TMP/inst/.ops-version" > "$TMP/version.tmp"
mv "$TMP/version.tmp" "$TMP/inst/.ops-version"
if OPS_DATA="$TMP/inst" bash "$HERE/opsbin/ops-update.sh" >"$TMP/update3.log" 2>&1; then
  no "update согласился на schema=99"
else
  grep -q 'новее шаблона' "$TMP/update3.log" && ok "schema из будущего отвергнута" || no "непонятная ошибка на schema=99"
fi

# 9. без OPS_DATA и вне инстанса проверки честно падают
if ( cd "$TMP" && bash "$HERE/harness/CHECKS/gen-index.sh" >/dev/null 2>&1 ); then
  no "gen-index сработал без инстанса"
else
  ok "gen-index без инстанса падает с ошибкой"
fi

# 10-16. Согласования, доступ, миграция классов
bash "$HERE/opsbin/ops-init.sh" "$TMP/inst2" --no-git >"$TMP/init2.log" 2>&1 \
  && ok "второй инстанс для проверок согласований" \
  || { no "второй инстанс"; sed -n '1,20p' "$TMP/init2.log"; }

W="$TMP/inst2/WORKS/W-001-test.md"
write_work() {  # write_work <status> <given> <expires>
  cat > "$W" <<EOF
---
id: W-001
title: тест согласования
status: $1
class: change
asset: hosts/host-01
opened: 2026-10-31
closed: ""
next_step: —
check: "нет"
plan: ""
approval_requested: 2026-10-31 10:00
approval_given: $2
approval_by: владелец
approval_scope: тест
approval_expires: "$3"
---

# W-001 — тест
EOF
}

write_work in_progress '""' ""
if OPS_DATA="$TMP/inst2" bash "$HERE/opsbin/ops-check.sh" >"$TMP/c10.log" 2>&1; then
  no "check-approvals пропустил change без согласия"
else
  grep -q 'approval_given' "$TMP/inst2/CHECKS/_results/"*-check.md \
    && ok "change без согласия пойман" || no "нет внятного FAIL про approval_given"
fi

write_work in_progress "$D_PAST 10:05" "$D_FUT"
echo "$D_PAST 10:05 | W-001 | change | тест | granted | владелец | \"да, W-001, тест\"" \
  > "$TMP/inst2/APPROVALS/$MON.log"
if OPS_DATA="$TMP/inst2" bash "$HERE/opsbin/ops-check.sh" >"$TMP/c11.log" 2>&1; then
  ok "change с согласием проходит"
else
  no "change с согласием не прошёл"; sed -n '1,20p' "$TMP/c11.log"
fi

write_work in_progress "2026-10-01 10:05" "2026-10-02"
if OPS_DATA="$TMP/inst2" bash "$HERE/opsbin/ops-check.sh" >"$TMP/c12.log" 2>&1; then
  no "check-approvals пропустил истёкшее согласие"
else
  grep -q 'истекло' "$TMP/inst2/CHECKS/_results/"*-check.md \
    && ok "истёкшее согласие поймано" || no "нет FAIL про истечение"
fi

echo '2026-10-31 11:00 | hosts/host-01 | тест | W-001 | откат | ops' \
  >> "$TMP/inst2/CHANGES/2026-10.log"
if OPS_DATA="$TMP/inst2" bash "$HERE/opsbin/ops-check.sh" >"$TMP/c13.log" 2>&1; then
  no "check-approvals пропустил строку CHANGES с 6 полями"
else
  grep -q 'полей 6' "$TMP/inst2/CHECKS/_results/"*-check.md \
    && ok "строка CHANGES с 6 полями поймана" || no "нет FAIL про число полей"
fi

printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\ntest\n-----END OPENSSH PRIVATE KEY-----\n' \
  > "$TMP/inst2/key.txt"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-access.sh" >"$TMP/c14.log" 2>&1; then
  no "check-access пропустил приватный ключ в дереве"
else
  grep -q 'приватный ключ' "$TMP/c14.log" && ok "приватный ключ в дереве пойман" \
    || no "нет FAIL про приватный ключ"
fi
rm -f "$TMP/inst2/key.txt"

cat > "$TMP/inst2/ASSETS/hosts/host-01.md" <<'EOF'
---
type: host
id: host-01
criticality: 2
owner_of_record: владелец
last_verified: 2026-10-31
check: "нет"
---

# host-01

## Доступ

EOF
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-access.sh" >"$TMP/c15.log" 2>&1; then
  no "check-access пропустил пустой раздел «Доступ»"
else
  grep -q 'Доступ» пуст' "$TMP/c15.log" && ok "пустой «Доступ» пойман" \
    || no "нет FAIL про пустой раздел «Доступ»"
fi

cat > "$TMP/inst2/ASSETS/hosts/host-01.md" <<'EOF'
---
type: host
id: host-01
last_verified: 2026-10-31
---

# host-01

## Доступ

ops-ssh host-01 'uname -a'
EOF
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-access.sh" >"$TMP/c16.log" 2>&1; then
  no "check-access пропустил карточку без rollback"
else
  grep -q 'нет rollback' "$TMP/c16.log" && ok "отсутствие rollback поймано" \
    || no "нет FAIL про rollback"
fi
sed -i.bak 's/^last_verified:/rollback: none\nlast_verified:/' "$TMP/inst2/ASSETS/hosts/host-01.md"
rm -f "$TMP/inst2/ASSETS/hosts/host-01.md.bak"
OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-access.sh" >"$TMP/c17.log" 2>&1 \
  && ok "rollback: none принимается" || { no "rollback: none не принят"; cat "$TMP/c17.log"; }

grep -v '11:00 | hosts/host-01' "$TMP/inst2/CHANGES/2026-10.log" > "$TMP/ch.tmp"
mv "$TMP/ch.tmp" "$TMP/inst2/CHANGES/2026-10.log"
printf -- '---\nid: W-001\ntitle: тест\nstatus: todo\nclass: change\nopened: 2026-10-31\n---\n# W-001\n' \
  > "$TMP/inst2/WORKS/W-001-test.md"
printf '2026-10-31 12:00 | W-001 | change | тест | pending | владелец | ""\n' \
  > "$TMP/inst2/APPROVALS/$MON.log"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c18.log" 2>&1; then
  ok "pending в журнале согласований принимается"
else
  no "pending не принят"; cat "$TMP/c18.log"
fi

mkdir -p "$TMP/inst2/PLANS/P-001-retention"
printf -- '---\nid: P-001\ntitle: Политика хранения записей\nstatus: draft\n---\n\n# P-001\n' \
  > "$TMP/inst2/PLANS/P-001-retention/PLAN.md"
printf -- '---\nid: W-002\ntitle: чистка записей\nstatus: todo\nclass: risky\npolicy: P-001\n---\n# W-002\n' \
  > "$TMP/inst2/WORKS/W-002-retention.md"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c19.log" 2>&1; then
  no "политика со статусом draft прошла проверку"
else
  grep -q 'не утверждена' "$TMP/c19.log" && ok "неутверждённая политика поймана" \
    || no "нет FAIL про неутверждённую политику"
fi
sed -i.bak 's/^status: draft/status: approved/' "$TMP/inst2/PLANS/P-001-retention/PLAN.md"
rm -f "$TMP/inst2/PLANS/P-001-retention/PLAN.md.bak"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c20.log" 2>&1; then
  ok "утверждённая политика принимается"
else
  no "утверждённая политика не принята"; cat "$TMP/c20.log"
fi

printf -- '---\nid: W-003\ntitle: разовое удаление\nstatus: todo\nclass: forbidden\n---\n# W-003\n' \
  > "$TMP/inst2/WORKS/W-003-delete.md"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c21.log" 2>&1; then
  no "карточка класса forbidden прошла проверку"
else
  grep -q 'класс forbidden' "$TMP/c21.log" && ok "карточка forbidden поймана" \
    || no "нет FAIL про forbidden"
fi
rm -f "$TMP/inst2/WORKS/W-003-delete.md"

# 22. legacy-строка журнала согласований: без W-NNN, но до отсечки
# approvals_legacy_until (LOCAL.md) — WARN, не FAIL. Отсечка нужна потому, что
# журнал append-only: старую строку без карточки нельзя ни поправить, ни удалить.
printf '2026-10-30 09:00 | - (LXC 103) | change | старое согласие без карточки | granted | владелец | "делай"\n' \
  >> "$TMP/inst2/APPROVALS/$MON.log"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c22.log" 2>&1; then
  no "строка без W-NNN прошла без отсечки"
else
  grep -q 'нет ссылки на W-NNN' "$TMP/c22.log" && ok "строка без W-NNN без отсечки поймана" \
    || no "нет FAIL про ссылку на работу"
fi
printf 'approvals_legacy_until: 2026-10-31\n' >> "$TMP/inst2/LOCAL.md"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c23.log" 2>&1; then
  grep -q 'отсечки legacy' "$TMP/c23.log" && ok "legacy-строка до отсечки — WARN, чек зелёный" \
    || no "нет WARN про отсечку legacy"
else
  no "отсечка approvals_legacy_until не сработала"; cat "$TMP/c23.log"
fi
printf '2026-11-01 09:00 | - (LXC 104) | change | согласие после отсечки | granted | владелец | "делай"\n' \
  >> "$TMP/inst2/APPROVALS/$MON.log"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c24.log" 2>&1; then
  no "строка после отсечки прошла без W-NNN"
else
  grep -q 'нет ссылки на W-NNN' "$TMP/c24.log" && ok "строка после отсечки по-прежнему FAIL" \
    || no "нет FAIL для строки после отсечки"
fi
sed -i.bak '/2026-10-30 09:00 | - (LXC 103)/d; /2026-11-01 09:00 | - (LXC 104)/d' \
  "$TMP/inst2/APPROVALS/$MON.log"
rm -f "$TMP/inst2/APPROVALS/$MON.log.bak"

grep -v '^business_hours:' "$TMP/inst2/LOCAL.md" > "$TMP/local.tmp"
mv "$TMP/local.tmp" "$TMP/inst2/LOCAL.md"
OPS_DATA="$TMP/inst2" bash "$HERE/schema/003-rollback-and-windows.sh" >/dev/null 2>&1
grep -q '^business_hours:' "$TMP/inst2/LOCAL.md" \
  && ok "миграция 003 вернула business_hours" || no "миграция 003 не добавила business_hours"

printf -- '---\nid: W-009\ntitle: старая карточка\nstatus: todo\nrisk: B\n---\n\n# W-009\n' \
  > "$TMP/inst2/WORKS/W-009-old.md"
OPS_DATA="$TMP/inst2" bash "$HERE/schema/002-classes-and-approvals.sh" >/dev/null 2>&1
grep -q '^class: change' "$TMP/inst2/WORKS/W-009-old.md" \
  && ok "миграция 002 переименовала risk: B в class: change" \
  || no "миграция 002 не переименовала класс"

# 17. Префлайт OPS_DATA: несуществующий каталог — FAIL, а не PASS
if OPS_DATA="$TMP/no-such-instance" bash "$HERE/harness/CHECKS/check-access.sh" >/dev/null 2>&1; then
  no "check-access пропустил несуществующий OPS_DATA"
else
  ok "несуществующий OPS_DATA отвергнут (check-access)"
fi
if OPS_DATA="$TMP/no-such-instance" bash "$HERE/harness/CHECKS/check-incidents.sh" >/dev/null 2>&1; then
  no "check-incidents пропустил несуществующий OPS_DATA"
else
  ok "несуществующий OPS_DATA отвергнут (check-incidents)"
fi

# 18. Сверка согласия с журналом: approval_given без строки granted — FAIL
W="$TMP/inst2/WORKS/W-010-fake.md"
cat > "$W" <<EOF
---
id: W-010
title: фиктивное согласие
status: in_progress
class: change
opened: 2026-11-01
closed: ""
approval_requested: 2026-11-01 10:00
approval_given: 2026-11-01 10:05
approval_by: владелец
approval_scope: тест
approval_expires: $D_FUT
---
# W-010
EOF
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c30.log" 2>&1; then
  no "check-approvals пропустил approval_given без строки granted"
else
  grep -q 'строки granted' "$TMP/c30.log" && ok "approval_given без строки granted пойман" \
    || no "нет FAIL про фиктивное согласие"
fi
echo "2026-11-01 10:05 | W-010 | change | тест | granted | владелец | \"да, W-010, тест\"" \
  >> "$TMP/inst2/APPROVALS/$MON.log"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c31.log" 2>&1; then
  ok "approval_given со строкой granted проходит"
else
  no "approval_given со строкой granted не прошёл"; cat "$TMP/c31.log"
fi

# 19. CHANGES: поле «почему» — W-NNN или -
bad_line="2026-11-01 12:01 | hosts/host-01 | переткнул кабель | просто так | — | ops | владелец"
echo "$bad_line" >> "$TMP/inst2/CHANGES/$MON.log"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c32.log" 2>&1; then
  no "check-approvals пропустил CHANGES без W-NNN и без прочерка"
else
  grep -q 'должен быть W-NNN или -' "$TMP/c32.log" && ok "CHANGES со свободным текстом в «почему» пойман" \
    || no "нет FAIL про поле «почему»"
fi
grep -vF "$bad_line" "$TMP/inst2/CHANGES/$MON.log" > "$TMP/ch2.tmp" && mv "$TMP/ch2.tmp" "$TMP/inst2/CHANGES/$MON.log"
echo "2026-11-01 12:02 | hosts/host-01 | переткнул кабель | - | — | ops | владелец" \
  >> "$TMP/inst2/CHANGES/$MON.log"
OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c33.log" 2>&1 \
  && ok "прочерк в поле «почему» принимается" || { no "прочерк не принят"; cat "$TMP/c33.log"; }

# 20. Резолвер работы: имя без слага находится по ID
printf -- '---\nid: W-020\ntitle: работа без слага\nstatus: todo\nclass: read\n---\n# W-020\n' \
  > "$TMP/inst2/WORKS/W-020.md"
echo "2026-11-01 13:00 | W-020 | read | тест | granted | владелец | \"да\"" \
  >> "$TMP/inst2/APPROVALS/$MON.log"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c34.log" 2>&1; then
  ok "работа W-020.md без слага находится по ID"
else
  no "W-020.md без слага не найдена"; cat "$TMP/c34.log"
fi

# 20b. Карточка без `id:` с именем W-NNN-<слаг>.md — ID сводится к W-NNN
printf -- '---\ntitle: работа без поля id\nstatus: in_progress\nclass: change\napproval_requested: 2026-11-01 13:10\napproval_given: 2026-11-01 13:10\napproval_by: владелец\nopened: 2026-11-01 13:00\n---\n# W-021\n' \
  > "$TMP/inst2/WORKS/W-021-bez-id.md"
echo "2026-11-01 13:10 | W-021 | change | тест | granted | владелец | \"да\"" \
  >> "$TMP/inst2/APPROVALS/$MON.log"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-approvals.sh" >"$TMP/c34b.log" 2>&1; then
  ok "карточка без id с именем W-021-<слаг>.md не даёт ложного FAIL"
else
  no "ложный FAIL на карточке без id"; cat "$TMP/c34b.log"
fi
rm -f "$TMP/inst2/WORKS/W-021-bez-id.md"

# 21. Инциденты: раздел о предотвращении, severity, status, opened
I="$TMP/inst2/INCIDENTS/I-2026-11-01-test.md"
cat > "$I" <<'EOF'
---
id: I-2026-11-01-test
title: тестовый инцидент
severity: S2
status: resolved
opened: 2026-11-01 09:00
resolved: 2026-11-01 10:00
---
# I-2026-11-01-test

## Хронология

## Причина

## Разбор
EOF
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-incidents.sh" >"$TMP/c35.log" 2>&1; then
  no "check-incidents пропустил resolved без раздела о предотвращении"
else
  grep -q 'предотвратит повтор' "$TMP/c35.log" && ok "resolved без «Что предотвратит повтор» пойман" \
    || no "нет FAIL про пустой раздел предотвращения"
fi
printf '\n## Что предотвратит повтор\n\nЧек диска раз в сутки.\n' >> "$I"
OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-incidents.sh" >"$TMP/c36.log" 2>&1 \
  && ok "resolved с разделом о предотвращении проходит" \
  || { no "инцидент с разделом не прошёл"; cat "$TMP/c36.log"; }
sed -i.bak 's/severity: S2/severity: S5/' "$I"; rm -f "$I.bak"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-incidents.sh" >"$TMP/c37.log" 2>&1; then
  no "severity S5 прошёл проверку"
else
  grep -q 'severity' "$TMP/c37.log" && ok "severity S5 пойман" || no "нет FAIL про severity"
fi
sed -i.bak 's/severity: S5/severity: S2/; s/status: resolved/status: reopened/' "$I"; rm -f "$I.bak"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-incidents.sh" >"$TMP/c38.log" 2>&1; then
  no "статус reopened прошёл проверку"
else
  grep -q 'status' "$TMP/c38.log" && ok "статус вне списка пойман" || no "нет FAIL про status"
fi
sed -i.bak 's/status: reopened/status: resolved/; s/opened: 2026-11-01 09:00/opened: ""/' "$I"; rm -f "$I.bak"
if OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-incidents.sh" >"$TMP/c39.log" 2>&1; then
  no "пустой opened прошёл проверку"
else
  grep -q 'opened' "$TMP/c39.log" && ok "пустой opened пойман" || no "нет FAIL про opened"
fi
sed -i.bak 's/opened: ""/opened: 2026-11-01 09:00/' "$I"; rm -f "$I.bak"
OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/check-incidents.sh" >"$TMP/c40.log" 2>&1 \
  && ok "исправленный инцидент проходит" || { no "исправленный инцидент не прошёл"; cat "$TMP/c40.log"; }

# 22. REGISTRY вне подпапок видна в панели сроков
cat > "$TMP/inst2/REGISTRY/flat.md" <<'EOF'
---
kind: license
title: Плоская запись
expires: 2026-11-15
---
# Плоская запись
EOF
OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/gen-index.sh" >/dev/null 2>&1
grep -q 'Плоская запись' "$TMP/inst2/INDEX.md" \
  && ok "REGISTRY/*.md вне подпапки попала в панель сроков" \
  || no "плоская запись REGISTRY не видна в INDEX"

# 23. Имена прогонов с временем; панель ссылается на последний
OPS_DATA="$TMP/inst2" bash "$HERE/opsbin/ops-check.sh" >/dev/null 2>&1 || true
ls -1 "$TMP/inst2/CHECKS/_results/" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}-check\.md$' \
  && ok "имя прогона содержит дату и время" \
  || no "имя прогона не по шаблону с временем"
latest="$(ls -1t "$TMP/inst2/CHECKS/_results/"*-check.md | head -1)"
OPS_DATA="$TMP/inst2" bash "$HERE/harness/CHECKS/gen-index.sh" >/dev/null 2>&1
grep -q "$(basename "$latest")" "$TMP/inst2/INDEX.md" \
  && ok "панель «Красные проверки» ссылается на последний прогон" \
  || no "панель не на последнем прогоне"

# 24. update с красной панелью: rc=0 и warning, а не провал
bash "$HERE/opsbin/ops-init.sh" "$TMP/inst3" --no-git >"$TMP/init3.log" 2>&1 \
  && ok "третий инстанс для проверки update" \
  || { no "третий инстанс не создался"; sed -n '1,20p' "$TMP/init3.log"; }
grep -v 'ASSETS/hosts' "$TMP/inst3/STATE.md" > "$TMP/st3.tmp" && mv "$TMP/st3.tmp" "$TMP/inst3/STATE.md"
if OPS_DATA="$TMP/inst3" bash "$HERE/opsbin/ops-update.sh" >"$TMP/c41.log" 2>&1; then
  grep -q 'warning: обновление применено, но проверки FAIL' "$TMP/c41.log" \
    && ok "update с красной панелью: rc=0 и warning" \
    || no "update прошёл без warning при красной панели"
else
  no "update с красной панелью вернул rc=1"
fi

# 25. init: журналы за текущий месяц
bash "$HERE/opsbin/ops-init.sh" "$TMP/inst4" --no-git >"$TMP/init4.log" 2>&1 \
  && ok "четвёртый инстанс для проверки журналов" \
  || { no "четвёртый инстанс не создался"; sed -n '1,20p' "$TMP/init4.log"; }
if [ -f "$TMP/inst4/CHANGES/$MON.log" ] && [ -f "$TMP/inst4/APPROVALS/$MON.log" ]; then
  ok "init создал журналы за текущий месяц ($MON)"
else
  no "журналов за текущий месяц нет"
fi
[ "$(ls -1 "$TMP/inst4/CHANGES/" | grep -c '\.log$')" -eq 1 ] \
  && ok "в CHANGES ровно один журнал" || no "в CHANGES журналов не один"

# 26. ops-access-init: merge / --replace / --sync без root (тестовый OPS_KEYDIR)
K="$TMP/keydir"
OPS_KEYDIR="$K" bash "$HERE/opsbin/ops-access-init.sh" --apply \
  --agent-user hermes --agent-host 10.0.0.50 --host a-01:10.0.0.1 --host b-02:10.0.0.2 >/dev/null 2>&1 \
  && ok "apply: базовые хосты записаны" || no "apply базовых хостов упал"
OPS_KEYDIR="$K" bash "$HERE/opsbin/ops-access-init.sh" --apply \
  --agent-user hermes --agent-host 10.0.0.50 --host c-03:10.0.0.3 >/dev/null 2>&1 \
  && ok "apply: слияние отработало" || no "apply слияния упал"
if grep -q 'a-01' "$K/allowed-hosts" && grep -q 'b-02' "$K/allowed-hosts" && grep -q 'c-03' "$K/allowed-hosts"; then
  ok "merge сохранил чужие хосты"
else
  no "merge потерял хосты"; cat "$K/allowed-hosts"
fi
OPS_KEYDIR="$K" bash "$HERE/opsbin/ops-access-init.sh" --apply --replace \
  --agent-user hermes --agent-host 10.0.0.50 --host c-03:10.0.0.3 >"$TMP/c42.log" 2>&1 \
  && ok "apply --replace отработал" || no "--replace упал"
if [ "$(grep -c . "$K/allowed-hosts")" -eq 1 ] && grep -q 'c-03' "$K/allowed-hosts"; then
  ok "--replace оставил только переданный хост"
else
  no "--replace не сузил список"; cat "$K/allowed-hosts"
fi
if OPS_DATA="$TMP/inst4" OPS_KEYDIR="$K" bash "$HERE/opsbin/ops-access-init.sh" --sync >"$TMP/c43.log" 2>&1; then
  grep -q 'c-03' "$TMP/c43.log" && ok "--sync печатает кандидатов на отзыв" \
    || no "--sync не напечатал кандидатов на отзыв"
else
  no "--sync упал"; cat "$TMP/c43.log"
fi
[ ! -s "$K/allowed-hosts" ] \
  && ok "--sync снял хосты, которых нет в инстансе" \
  || no "после --sync в allowed-hosts осталось лишнее"

# 26a. порт ssh: alias:addr:user:port → Port в config, --sync берёт его из карточки
OPS_KEYDIR="$K" bash "$HERE/opsbin/ops-access-init.sh" --apply --replace \
  --agent-user hermes --agent-host 10.0.0.50 --host v-01:10.0.0.9:root:43563 >"$TMP/c44.log" 2>&1 \
  && ok "apply с портом отработал" || { no "apply с портом упал"; cat "$TMP/c44.log"; }
grep -q '^  Port 43563' "$K/.ssh/config" && ok "порт из --host попал в config" \
  || { no "порта нет в config"; sed -n '1,20p' "$K/.ssh/config"; }
grep -q '^  Port 43563' "$K/.ssh/config" && ! grep -q '^  Port 22$' "$K/.ssh/config" \
  && ok "хост без порта не получил строку Port" || true
if OPS_KEYDIR="$K" bash "$HERE/opsbin/ops-access-init.sh" --apply --replace \
     --agent-user hermes --agent-host 10.0.0.50 --host v-01:10.0.0.9:root:70000 >"$TMP/c45.log" 2>&1; then
  no "apply принял порт 70000"
else
  grep -q 'порт' "$TMP/c45.log" && ok "apply отбил порт вне диапазона" || no "не та причина отказа порта"
fi

# --sync: порт из карточки правит config (источник правды — инстанс)
INST_P="$TMP/inst-port"
bash "$HERE/opsbin/ops-init.sh" "$INST_P" --no-git >/dev/null 2>&1
cat > "$INST_P/ASSETS/hosts/v-01.md" <<'CARD'
---
type: host
id: v-01
address: 10.0.0.9
port: 43563
transport: ssh
criticality: 2
owner_of_record: владелец
last_verified: 2026-01-01
rollback: snapshot
---
CARD
OPS_KEYDIR="$K" bash "$HERE/opsbin/ops-access-init.sh" --apply --replace \
  --agent-user hermes --agent-host 10.0.0.50 --host v-01:10.0.0.9:root >/dev/null 2>&1
OPS_DATA="$INST_P" OPS_KEYDIR="$K" bash "$HERE/opsbin/ops-access-init.sh" --sync >"$TMP/c46.log" 2>&1 \
  && ok "--sync по карточке с портом отработал" || { no "--sync упал"; cat "$TMP/c46.log"; }
grep -q '^  Port 43563' "$K/.ssh/config" && ok "--sync взял port: из карточки" \
  || { no "--sync проигнорировал port:"; cat "$K/.ssh/config"; }
sed -i.bak 's/^port: 43563/port: abc/' "$INST_P/ASSETS/hosts/v-01.md"
OPS_DATA="$INST_P" OPS_KEYDIR="$K" bash "$HERE/opsbin/ops-access-init.sh" --sync >"$TMP/c47.log" 2>&1 || true
grep -q 'Port 43563' "$K/.ssh/config" && ok "--sync не пишет мусорный порт в config" \
  || no "--sync испортил config мусорным портом"

# check-cards-vs-state: карточка есть, уровень 0 → FAIL; после правки STATE → PASS
INST5="$TMP/inst5"
bash "$HERE/opsbin/ops-init.sh" "$INST5" --no-git >/dev/null 2>&1
cat > "$INST5/ASSETS/hosts/host-01.md" <<'CARD'
---
type: host
id: host-01
address: 10.0.0.31
transport: ssh
criticality: 3
owner_of_record: владелец
last_verified: 2026-01-01
rollback: image
---
# host-01
CARD
if OPS_DATA="$INST5" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c50.log" 2>&1; then
  no "check-cards-vs-state пропустил карточку при уровне 0"
else
  grep -q 'уровне 0' "$TMP/c50.log" && ok "check-cards-vs-state поймал карточку при уровне 0" \
    || { no "check-cards-vs-state упал не по той причине"; cat "$TMP/c50.log"; }
fi
sed -i.bak 's/^| `ASSETS\/hosts` | 0 /| `ASSETS\/hosts` | 2 /' "$INST5/STATE.md"
if OPS_DATA="$INST5" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c51.log" 2>&1; then
  ok "check-cards-vs-state зелёный после подъёма уровня"
else
  no "check-cards-vs-state красный на согласованном дереве"; cat "$TMP/c51.log"
fi

# карточка без address → FAIL (обёртка ops-ssh такой хост не найдёт)
sed -i.bak2 '/^address: /d' "$INST5/ASSETS/hosts/host-01.md"
if OPS_DATA="$INST5" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c52.log" 2>&1; then
  no "check-cards-vs-state пропустил пустой address"
else
  grep -q 'address' "$TMP/c52.log" && ok "check-cards-vs-state ругается на пустой address" \
    || no "не та причина FAIL для пустого address"
fi

# мусор в необязательном port: → FAIL (молчаливый отказ доступа дороже панели).
# Карточка переписывается целиком: BSD sed не понимает \n в замене и
# превращает вставку в «address: …nport: …».
port_card() { # <значение port:>
  cat > "$INST5/ASSETS/hosts/host-01.md" <<CARD
---
type: host
id: host-01
address: 10.0.0.31
port: $1
transport: ssh
criticality: 3
owner_of_record: владелец
last_verified: 2026-01-01
rollback: image
---
# host-01
CARD
}
port_card 99999
if OPS_DATA="$INST5" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c52b.log" 2>&1; then
  no "check-cards-vs-state пропустил port: 99999"
else
  grep -q 'port' "$TMP/c52b.log" && ok "check-cards-vs-state ругается на порт вне диапазона" \
    || { no "не та причина FAIL для port: 99999"; cat "$TMP/c52b.log"; }
fi
port_card abc
if OPS_DATA="$INST5" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c52c.log" 2>&1; then
  no "check-cards-vs-state пропустил port: abc"
else
  grep -q 'port' "$TMP/c52c.log" && ok "check-cards-vs-state ругается на нечисловой порт" \
    || { no "не та причина FAIL для port: abc"; cat "$TMP/c52c.log"; }
fi

# карточка с восстановленным address — нужна тестам обёртки ниже
cat > "$INST5/ASSETS/hosts/host-01.md" <<'CARD'
---
type: host
id: host-01
address: 10.0.0.31
transport: ssh
criticality: 3
owner_of_record: владелец
last_verified: 2026-01-01
rollback: image
---
# host-01
CARD

# обёртка ops-ssh: пускает хост из карточек и отказывает чужому
OPS_DATA="$INST5" bash -c "cat > '$TMP/fakebin_ssh' <<'EOF'
#!/bin/sh
echo \"FAKE-SSH \$*\"
EOF
chmod +x '$TMP/fakebin_ssh'"
if OPS_DATA="$INST5" PATH="$TMP:$PATH" bash -c "cp '$TMP/fakebin_ssh' '$TMP/ssh'; OPS_SSH_KEY=/dev/null bash '$HERE/harness/share/ops-ssh-macos' host-01 'true'" >"$TMP/c53.log" 2>&1; then
  grep -q 'svc_ops@10.0.0.31' "$TMP/c53.log" && ok "обёртка собрала адрес из карточки" \
    || { no "обёртка не передала адрес"; cat "$TMP/c53.log"; }
else
  no "обёртка отказала известному хосту"; cat "$TMP/c53.log"
fi
if OPS_DATA="$INST5" bash "$HERE/harness/share/ops-ssh-macos" 10.9.9.9 'true' >"$TMP/c54.log" 2>&1; then
  no "обёртка пустила хост вне ASSETS/hosts"
else
  grep -q 'не найден' "$TMP/c54.log" && ok "обёртка отказала хосту вне ASSETS/hosts" || no "не та причина отказа"
fi

# _index.md — не карточка: домен с одним _index.md при уровне 0 не должен краснеть
cat > "$INST5/ASSETS/hosts/host-01.md" <<'CARD'
---
type: host
id: host-01
address: 10.0.0.31
transport: ssh
criticality: 3
owner_of_record: владелец
last_verified: 2026-01-01
rollback: image
---
# host-01
CARD
mkdir -p "$INST5/REGISTRY"
printf '# Реестр сроков\n' > "$INST5/REGISTRY/_index.md"
if OPS_DATA="$INST5" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c55.log" 2>&1; then
  ok "check-cards-vs-state не считает _index.md карточкой"
else
  no "check-cards-vs-state ругается на пустой домен с _index.md"; cat "$TMP/c55.log"
fi

# transport: http — законный транспорт для веб-панели (роутер, панель бэкапов)
sed -i.bak3 's/^transport: ssh/transport: http/' "$INST5/ASSETS/hosts/host-01.md"
if OPS_DATA="$INST5" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c56.log" 2>&1; then
  ok "check-cards-vs-state принимает transport: http"
else
  no "check-cards-vs-state отверг transport: http"; cat "$TMP/c56.log"
fi

# а мусор в transport по-прежнему ловится
sed -i.bak4 's/^transport: http/transport: telnet/' "$INST5/ASSETS/hosts/host-01.md"
if OPS_DATA="$INST5" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c57.log" 2>&1; then
  no "check-cards-vs-state пропустил неизвестный transport"
else
  grep -q "transport:'telnet'" "$TMP/c57.log" && ok "check-cards-vs-state ловит неизвестный transport" \
    || { no "не та причина FAIL для transport"; cat "$TMP/c57.log"; }
fi
sed -i.bak5 's/^transport: telnet/transport: ssh/' "$INST5/ASSETS/hosts/host-01.md"

# host: у карточки сервиса — связь «сервис → машина» машинная, а не текстом
INST5S="$TMP/inst5s"
bash "$HERE/opsbin/ops-init.sh" "$INST5S" --no-git >/dev/null 2>&1
write_host_card() {
  cat > "$INST5S/ASSETS/hosts/host-01.md" <<'CARD'
---
type: host
id: host-01
address: 10.0.0.31
transport: ssh
criticality: 3
owner_of_record: владелец
last_verified: 2026-01-01
rollback: image
---
# host-01
CARD
}
write_service_card() {  # write_service_card <строка host: или пусто>
  if [ -n "${1:-}" ]; then
    hline="$1"
  else
    hline=""
  fi
  cat > "$INST5S/ASSETS/services/svc.md" <<CARD
---
type: service
id: svc
address: https://svc.local
transport: http
$hline
criticality: 2
owner_of_record: владелец
last_verified: 2026-01-01
rollback: config
---
# svc
CARD
}
write_host_card
sed -i.bak 's/^| `ASSETS\/hosts` | 0 /| `ASSETS\/hosts` | 2 /' "$INST5S/STATE.md"
sed -i.bak 's/^| `ASSETS\/services` | 0 /| `ASSETS\/services` | 2 /' "$INST5S/STATE.md"

# сервис с верным host: → PASS
write_service_card 'host: hosts/host-01'
if OPS_DATA="$INST5S" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c58.log" 2>&1; then
  ok "check-cards-vs-state принимает host: hosts/host-01"
else
  no "check-cards-vs-state отверг сервис с верным host:"; cat "$TMP/c58.log"
fi

# сервис без host: → FAIL (миграция ставит host: "", это же состояние)
write_service_card ""
if OPS_DATA="$INST5S" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c59.log" 2>&1; then
  no "check-cards-vs-state пропустил сервис без host:"
else
  grep -q 'svc — пустое или отсутствующее host' "$TMP/c59.log" \
    && ok "check-cards-vs-state требует host: у сервиса" \
    || { no "не та причина FAIL для пустого host:"; cat "$TMP/c59.log"; }
fi

# host: ведёт в несуществующую карточку → FAIL с именем сервиса
write_service_card 'host: hosts/нет-такого'
if OPS_DATA="$INST5S" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c60.log" 2>&1; then
  no "check-cards-vs-state пропустил host: hosts/нет-такого"
else
  grep -q 'svc — host:hosts/нет-такого' "$TMP/c60.log" \
    && ok "check-cards-vs-state ловит host: в несуществующий хост" \
    || { no "не та причина FAIL для висячего host:"; cat "$TMP/c60.log"; }
fi

# host: без префикса hosts/ → FAIL (формат задан схемой)
write_service_card 'host: host-01'
if OPS_DATA="$INST5S" bash "$HERE/harness/CHECKS/check-cards-vs-state.sh" >"$TMP/c61.log" 2>&1; then
  no "check-cards-vs-state пропустил host: без префикса hosts/"
else
  grep -q "host:'host-01'" "$TMP/c61.log" \
    && ok "check-cards-vs-state требует формат hosts/<id>" \
    || { no "не та причина FAIL для host: без префикса"; cat "$TMP/c61.log"; }
fi

# миграция 007: host: "" дописан без угадывания и не дублируется повторным запуском
INST5M="$TMP/inst5m"
bash "$HERE/opsbin/ops-init.sh" "$INST5M" --no-git >/dev/null 2>&1
printf -- '---\ntype: service\nid: svc\naddress: 10.0.0.5\ntransport: http\ncriticality: 3\n---\n# svc\n' \
  > "$INST5M/ASSETS/services/svc.md"
OPS_DATA="$INST5M" bash "$HERE/schema/007-service-host.sh" >"$TMP/m07.log" 2>&1
OPS_DATA="$INST5M" bash "$HERE/schema/007-service-host.sh" >>"$TMP/m07.log" 2>&1
if [ "$(grep -c '^host:' "$INST5M/ASSETS/services/svc.md")" = "1" ] \
   && grep -q '^host: ""' "$INST5M/ASSETS/services/svc.md"; then
  ok "миграция 007 дописала host: \"\" и идемпотентна"
else
  no "миграция 007 не дописала host: \"\" (или дублирует)"; cat "$TMP/m07.log"; sed -n '1,10p' "$INST5M/ASSETS/services/svc.md"
fi

# sops + age: секреты шифруются, get/run работают, plaintext в дерево не попадает
if command -v sops >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1; then
  INST6="$TMP/inst6"
  bash "$HERE/opsbin/ops-init.sh" "$INST6" --no-git >/dev/null 2>&1
  AGEKEY="$TMP/age-key.txt"
  age-keygen -o "$AGEKEY" >/dev/null 2>&1
  export SOPS_AGE_KEY_FILE="$AGEKEY"
  OPS_DATA="$INST6" bash "$HERE/opsbin/ops-secret.sh" init >"$TMP/s1.log" 2>&1 \
    && ok "ops-secret init записал получателя" || { no "ops-secret init"; cat "$TMP/s1.log"; }
  printf 'hunter2-probe\n' | OPS_DATA="$INST6" bash "$HERE/opsbin/ops-secret.sh" set test/one --stdin >"$TMP/s2.log" 2>&1 \
    && ok "ops-secret set по stdin" || { no "ops-secret set"; cat "$TMP/s2.log"; }
  got="$(OPS_DATA="$INST6" bash "$HERE/opsbin/ops-secret.sh" get test/one 2>"$TMP/s2b.log")"
  [ "$got" = "hunter2-probe" ] && ok "ops-secret get вернул значение" || { no "ops-secret get вернул '$got'"; cat "$TMP/s2b.log"; }
  got2="$(OPS_DATA="$INST6" bash "$HERE/opsbin/ops-secret.sh" run test/one --as TOK -- sh -c 'printf %s "$TOK"' 2>/dev/null)"
  [ "$got2" = "hunter2-probe" ] && ok "ops-secret run подставил значение в переменную" || no "ops-secret run вернул '$got2'"
  lst="$(OPS_DATA="$INST6" bash "$HERE/opsbin/ops-secret.sh" list 2>/dev/null)"
  [ "$lst" = "test/one" ] && ok "ops-secret list показывает имена без значений" || no "ops-secret list вернул '$lst'"
  if grep -q '^sops:' "$INST6/secrets/secrets.enc.yaml" && ! grep -q 'hunter2-probe' "$INST6/secrets/secrets.enc.yaml"; then
    ok "secrets.enc.yaml зашифрован, значения в нём нет"
  else
    no "secrets.enc.yaml не зашифрован или содержит значение"
  fi
  printf -- '---\ntype: host\nid: h\npassword: hunter3\n---\n' > "$INST6/ASSETS/hosts/h.md"
  if OPS_DATA="$INST6" bash "$HERE/harness/CHECKS/check-secrets.sh" >"$TMP/s3.log" 2>&1; then
    no "check-secrets пропустил пароль значением в карточке"
  else
    grep -q 'похоже на секрет' "$TMP/s3.log" && ok "check-secrets ловит пароль значением" || no "не та причина FAIL"
  fi
  rm -f "$INST6/ASSETS/hosts/h.md"
  OPS_DATA="$INST6" bash "$HERE/harness/CHECKS/check-secrets.sh" >"$TMP/s4.log" 2>&1 \
    && ok "check-secrets зелёный на дереве без паролей" || { no "check-secrets красный на чистом дереве"; cat "$TMP/s4.log"; }
  unset SOPS_AGE_KEY_FILE

  # ключ берётся из дефолтного пути, когда SOPS_AGE_KEY_FILE не задан
  HOME2="$TMP/home2"
  mkdir -p "$HOME2/.config/sops/age"
  age-keygen -o "$HOME2/.config/sops/age/keys.txt" >/dev/null 2>&1
  INST8="$TMP/inst8"
  bash "$HERE/opsbin/ops-init.sh" "$INST8" --no-git >/dev/null 2>&1
  env -u SOPS_AGE_KEY_FILE HOME="$HOME2" OPS_DATA="$INST8" bash "$HERE/opsbin/ops-secret.sh" init >"$TMP/s5.log" 2>&1 \
    && ok "ops-secret init находит ключ по дефолтному пути" || { no "дефолтный путь age-ключа"; cat "$TMP/s5.log"; }
  printf 'probe-default\n' | env -u SOPS_AGE_KEY_FILE HOME="$HOME2" OPS_DATA="$INST8" bash "$HERE/opsbin/ops-secret.sh" set a/b --stdin >"$TMP/s6.log" 2>&1 \
    && ok "set работает без SOPS_AGE_KEY_FILE" || { no "set без SOPS_AGE_KEY_FILE"; cat "$TMP/s6.log"; }
  got=$(env -u SOPS_AGE_KEY_FILE HOME="$HOME2" OPS_DATA="$INST8" bash "$HERE/opsbin/ops-secret.sh" get a/b 2>/dev/null)
  [ "$got" = "probe-default" ] && ok "get расшифровывает без SOPS_AGE_KEY_FILE" || no "get вернул '$got'"
  if env -u SOPS_AGE_KEY_FILE HOME="$HOME2" OPS_DATA="$INST8" bash "$HERE/opsbin/ops-secret.sh" get no/such >/dev/null 2>&1; then
    no "get несуществующего ключа вернул успех"
  else
    ok "get несуществующего ключа падает с кодом"
  fi
else
  echo "SKIP: sops/age не установлены — сценарии секретов пропущены"
fi

# ключ парка + комплект онбординга: приватный ключ вне дерева, в комплект только .pub
KEYS="$TMP/ops-keys"
OPS_KEYS_DIR="$KEYS" bash "$HERE/opsbin/ops-keygen.sh" >"$TMP/k1.log" 2>&1 \
  && ok "ops-keygen создал ключ парка" || { no "ops-keygen"; cat "$TMP/k1.log"; }
perm=$(stat -f '%Lp' "$KEYS/fleet.key" 2>/dev/null || stat -c '%a' "$KEYS/fleet.key" 2>/dev/null)
[ "$perm" = "600" ] && ok "приватный ключ парка с правами 600" || no "права ключа парка: $perm"
out=$(OPS_KEYS_DIR="$KEYS" bash "$HERE/opsbin/ops-keygen.sh" --show 2>&1)
case "$out" in *"$KEYS/fleet.key"*) ok "ops-keygen --show печатает путь и отпечаток";; *) no "--show не показал ключ";; esac
OPS_KEYS_DIR="$KEYS" bash "$HERE/opsbin/ops-onboard-kit.sh" demo --with ssh --out "$TMP/kit" >"$TMP/k2.log" 2>&1 \
  && ok "комплект онбординга собран" || { no "комплект не собран"; cat "$TMP/k2.log"; }
grep -q 'ssh-ed25519' "$TMP/kit/onboard.ps1" && ok "в комплект попал публичный ключ" || no "публичного ключа в комплекте нет"
if grep -rq 'PRIVATE KEY' "$TMP/kit" 2>/dev/null; then no "в комплекте оказался приватный ключ"; else ok "приватного ключа в комплекте нет"; fi
grep -q '@@HOST_ID@@\|@@PUBKEY@@' "$TMP/kit/onboard.ps1" 2>/dev/null && no "плейсхолдеры не подставлены" || ok "плейсхолдеры комплекта подставлены"
if OPS_KEYS_DIR="$TMP/no-keys" bash "$HERE/opsbin/ops-onboard-kit.sh" demo --with ssh --out "$TMP/kit2" >/dev/null 2>&1; then
  no "комплект собран без ключа парка"
else
  ok "без ключа парка комплект не собирается"
fi

# комплект: лог с первой строки, свои права без cmd-утилит, чистый ASCII в .bat
grep -q 'onboard-run.log' "$TMP/kit/onboard.bat" && ok "лаунчер пишет лог с первой строки" || no "в лаунчере нет лога"
grep -q 'ops-onboard.log' "$TMP/kit/onboard.bat" && ok "у лога есть второй путь в %TEMP%" || no "нет запасного пути лога"
grep -q 'type "%LOG%"' "$TMP/kit/onboard.bat" && ok "лаунчер печатает лог в окно" || no "лог не печатается в окно"
grep -q 'fltmc' "$TMP/kit/onboard.bat" && ok "права проверяются через fltmc" || no "нет проверки прав через fltmc"
grep -q 'net session' "$TMP/kit/onboard.bat" && no "лаунчер всё ещё проверяет права через net session" || ok "net session в лаунчере не используется"
if LC_ALL=C grep -q '[^ -~[:space:]]' "$TMP/kit/onboard.bat"; then
  no "в .bat есть не-ASCII символы (кодовая страница 866 их испортит)"
else
  ok ".bat чистый ASCII"
fi
grep -q $'\r' "$TMP/kit/onboard.bat" && ok "у .bat концы строк CRLF" || no "у .bat не CRLF"
[ "$(head -c 3 "$TMP/kit/onboard.ps1")" = "$(printf '\357\273\277')" ] && ok "у .ps1 в комплекте UTF-8 BOM" || no "у .ps1 нет BOM"

# остатки cmd-утилит и локализованных имён в шаблоне комплекта
if grep -rn 'schtasks\|net localgroup\|net user\|net session' "$HERE/harness/share/windows-onboarding/" >"$TMP/cmd.log" 2>&1; then
  no "в комплекте остались cmd-утилиты: $(tr '\n' ' ' <"$TMP/cmd.log")"
else
  ok "в комплекте нет schtasks и net-утилит"
fi

# диагностика: -Doctor, preflight.txt, удаление задачи через cmdlet
grep -q '\$Doctor' "$TMP/kit/onboard.ps1" && ok "установщик умеет -Doctor" || no "нет режима -Doctor"
grep -q 'preflight.txt' "$TMP/kit/onboard.ps1" && ok "Doctor пишет preflight.txt" || no "нет preflight.txt"
grep -q 'powershell_probe_exit' "$TMP/kit/onboard.ps1" && ok "Doctor проверяет, поднимается ли движок" || no "нет проверки запуска powershell"
grep -q 'Unregister-ScheduledTask' "$TMP/kit/onboard.ps1" && ok "задача снимается Unregister-ScheduledTask" || no "удаление задачи не переведено на cmdlet"

# веб-форма: PIN → форма → комплект → заявка в INBOX
INST10="$TMP/inst10"
bash "$HERE/opsbin/ops-init.sh" "$INST10" --no-git >/dev/null 2>&1
W_PINS="$TMP/web-pins.json"
W_PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')
OPS_PINS="$W_PINS" bash "$HERE/opsbin/ops-pin.sh" new --for "Проверка" --host web-demo --ttl 1 --port "$W_PORT" >"$TMP/w1.log" 2>&1 \
  && ok "ops-pin выдал код" || { no "ops-pin new"; cat "$TMP/w1.log"; }
W_PIN=$(sed -n 's/^PIN: *//p' "$TMP/w1.log" | tr -d ' ')
[ "${#W_PIN}" = "6" ] && ok "код из 6 цифр" || no "код не 6 цифр: '$W_PIN'"
wperm=$(stat -f '%Lp' "$W_PINS" 2>/dev/null || stat -c '%a' "$W_PINS" 2>/dev/null)
[ "$wperm" = "600" ] && ok "pins.json с правами 600" || no "права pins.json: $wperm"
grep -q "$W_PIN" "$W_PINS" && no "PIN сохранён открытым текстом" || ok "в pins.json только хеш"
OPS_PINS="$W_PINS" bash "$HERE/opsbin/ops-pin.sh" list >"$TMP/w2.log" 2>&1
grep -q "web-demo" "$TMP/w2.log" && ok "ops-pin list показывает код" || no "list не показал код"

OPS_DATA="$INST10" OPS_PINS="$W_PINS" OPS_KEYS_DIR="$KEYS" \
  bash "$HERE/opsbin/ops-onboard-web.sh" --port "$W_PORT" --bind 127.0.0.1 --idle 0 >"$TMP/w3.log" 2>&1 &
W_PID=$!
W_UP=0
for i in $(seq 1 60); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$W_PORT/healthz")" = "200" ] && { W_UP=1; break; }
  sleep 0.2
done
if [ "$W_UP" = "1" ]; then
  ok "веб-форма отвечает"
  curl -s "http://127.0.0.1:$W_PORT/" >"$TMP/w4.log"
  grep -q 'PIN из 6 цифр' "$TMP/w4.log" && ok "страница входа просит PIN" || no "нет формы PIN"
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$W_PORT/form")
  [ "$code" = "303" ] && ok "форма закрыта без PIN" || no "форма отдалась без PIN (код $code)"
  curl -s -X POST -d 'pin=000000' "http://127.0.0.1:$W_PORT/auth" >"$TMP/w5.log"
  grep -q 'не подошёл' "$TMP/w5.log" && ok "неверный PIN отклонён" || no "неверный PIN принят"
  curl -s -c "$TMP/cj" -o /dev/null -X POST -d "pin=$W_PIN" "http://127.0.0.1:$W_PORT/auth"
  curl -s -b "$TMP/cj" "http://127.0.0.1:$W_PORT/form" >"$TMP/w6.log"
  grep -q 'value="web-demo"' "$TMP/w6.log" && ok "после PIN форма знает машину" || no "форма без подставленного id"
  curl -s -b "$TMP/cj" -X POST --data-urlencode 'host=web-demo' --data-urlencode 'person=Проверка' \
    -d 'notify=on' "http://127.0.0.1:$W_PORT/kit" >"$TMP/w7.log"
  grep -q '/k/' "$TMP/w7.log" && ok "комплект собран по форме" || { no "нет ссылки на комплект"; cat "$TMP/w7.log"; }
  W_LINK=$(grep -o '/k/[A-Za-z0-9_-]*/onboard-web-demo.zip' "$TMP/w7.log" | head -1)
  curl -s "http://127.0.0.1:$W_PORT$W_LINK" -o "$TMP/w.zip"
  python3 -c 'import sys,zipfile;z=zipfile.ZipFile(sys.argv[1]);assert any(n.endswith("onboard.bat") for n in z.namelist())' "$TMP/w.zip" 2>/dev/null \
    && ok "ссылка отдаёт ZIP с установщиком" || no "ZIP не скачался или пустой"
  [ -f "$INST10/INBOX/$(date +%Y-%m-%d)-onboard-web-demo.md" ] && ok "заявка легла в INBOX" || no "нет заявки в INBOX"
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$W_PORT/k/aaaaaaaaaaaaaaaa/onboard-web-demo.zip")
  [ "$code" = "404" ] && ok "чужой токен не отдаёт файл" || no "файл отдался по чужому токену ($code)"
else
  no "веб-форма не поднялась"; cat "$TMP/w3.log"
fi
kill "$W_PID" 2>/dev/null; wait "$W_PID" 2>/dev/null

# ops-ssh по умолчанию идёт ключом парка
INST7="$TMP/inst7"
bash "$HERE/opsbin/ops-init.sh" "$INST7" --no-git >/dev/null 2>&1
printf -- '---\ntype: host\nid: demo\naddress: 10.0.0.31\ntransport: ssh\nrollback: image\n---\n' > "$INST7/ASSETS/hosts/demo.md"
printf '#!/bin/sh\necho "FAKE-SSH $*"\n' > "$TMP/ssh"; chmod +x "$TMP/ssh"
out=$(OPS_DATA="$INST7" OPS_KEYS_DIR="$KEYS" PATH="$TMP:$PATH" bash "$HERE/harness/share/ops-ssh-macos" demo true 2>&1)
case "$out" in *"$KEYS/fleet.key"*) ok "ops-ssh идёт ключом парка";; *) no "ops-ssh не взял ключ парка: $out";; esac
printf -- '---\ntype: host\nid: demo2\naddress: 10.0.0.32\ntransport: ssh\nkey: special.key\nrollback: image\n---\n' > "$INST7/ASSETS/hosts/demo2.md"
out=$(OPS_DATA="$INST7" OPS_KEYS_DIR="$KEYS" PATH="$TMP:$PATH" bash "$HERE/harness/share/ops-ssh-macos" demo2 true 2>&1)
case "$out" in *"special.key"*) ok "ops-ssh уважает key: как исключение";; *) no "ops-ssh проигнорировал key:";; esac

# порт: флаг старше карточки, карточка старше 22, мусор отбивается
printf -- '---\ntype: host\nid: demo3\naddress: 10.0.0.33\nport: 43563\ntransport: ssh\nrollback: image\n---\n' > "$INST7/ASSETS/hosts/demo3.md"
out=$(OPS_DATA="$INST7" OPS_KEYS_DIR="$KEYS" PATH="$TMP:$PATH" bash "$HERE/harness/share/ops-ssh-macos" demo3 true 2>&1)
case "$out" in *"-p 43563"*) ok "ops-ssh берёт порт из карточки";; *) no "ops-ssh не взял port: из карточки: $out";; esac
out=$(OPS_DATA="$INST7" OPS_KEYS_DIR="$KEYS" PATH="$TMP:$PATH" bash "$HERE/harness/share/ops-ssh-macos" -p 2222 demo3 true 2>&1)
case "$out" in *"-p 2222"*) ok "флаг -p старше карточки";; *) no "флаг -p не перекрыл карточку: $out";; esac
out=$(OPS_DATA="$INST7" OPS_KEYS_DIR="$KEYS" PATH="$TMP:$PATH" bash "$HERE/harness/share/ops-ssh-macos" -u root -p 2222 demo3 true 2>&1)
case "$out" in *"root@10.0.0.33"*) ok "флаг -u меняет логин";; *) no "флаг -u не сработал: $out";; esac
out=$(OPS_DATA="$INST7" OPS_KEYS_DIR="$KEYS" PATH="$TMP:$PATH" bash "$HERE/harness/share/ops-ssh-macos" demo true 2>&1)
case "$out" in *"-p 22 "*) ok "хост без порта идёт на 22";; *) no "хост без порта ушёл не на 22: $out";; esac
if OPS_DATA="$INST7" OPS_KEYS_DIR="$KEYS" PATH="$TMP:$PATH" bash "$HERE/harness/share/ops-ssh-macos" -p abc demo3 true >"$TMP/c55.log" 2>&1; then
  no "ops-ssh принял порт abc"
else
  grep -q 'числом 1-65535' "$TMP/c55.log" && ok "ops-ssh отбил нечисловой порт" || no "не та причина отказа порта"
fi
if OPS_DATA="$INST7" OPS_KEYS_DIR="$KEYS" PATH="$TMP:$PATH" bash "$HERE/harness/share/ops-ssh-macos" -o ProxyCommand=x demo true >"$TMP/c56.log" 2>&1; then
  no "ops-ssh принял -o (выход из-под замка)"
else
  grep -q 'неизвестный параметр' "$TMP/c56.log" && ok "ops-ssh не даёт -o" || no "не та причина отказа -o"
fi

# локальные навыки: скелет, установка в профиль, проверка качества
INST9="$TMP/inst9"
bash "$HERE/opsbin/ops-init.sh" "$INST9" --no-git >/dev/null 2>&1
[ -d "$INST9/skills-local" ] && ok "ops-init создал skills-local" || no "нет skills-local в скелете"
mkdir -p "$INST9/skills-local/local-mgts-panel"
cat > "$INST9/skills-local/local-mgts-panel/SKILL.md" <<'SK'
---
name: local-mgts-panel
description: "Use when logging into the MGTS CPE panel."
version: 1.0.0
---
# Панель МГТС
Один вход, чтение одним проходом.
SK
PROFILE_SKILLS="$TMP/profile-skills"
OPS_DATA="$INST9" bash "$HERE/opsbin/ops-install-skills-local.sh" "$PROFILE_SKILLS" >"$TMP/l1.log" 2>&1 \
  && ok "ops-install-skills-local поставил навык" || { no "установка локального навыка"; cat "$TMP/l1.log"; }
[ -f "$PROFILE_SKILLS/local/local-mgts-panel/SKILL.md" ] && ok "локальный навык попал в профиль" || no "навыка нет в профиле"
if OPS_DATA="$INST9" bash "$HERE/harness/CHECKS/check-skills.sh" >"$TMP/l2.log" 2>&1; then
  ok "check-skills зелёный на корректном навыке"
else
  no "check-skills красный на корректном навыке"; cat "$TMP/l2.log"
fi
printf -- '---\nname: bad-name\n---\n# без description\n' > "$INST9/skills-local/local-mgts-panel/SKILL.md"
if OPS_DATA="$INST9" bash "$HERE/harness/CHECKS/check-skills.sh" >"$TMP/l3.log" 2>&1; then
  no "check-skills пропустил навык без description"
else
  grep -q 'description' "$TMP/l3.log" && ok "check-skills ловит навык без description" || no "не та причина FAIL"
fi
printf -- '---\nname: local-x\ndescription: "Use when x."\n---\npassword: hunter4\n' > "$INST9/skills-local/local-mgts-panel/SKILL.md"
if OPS_DATA="$INST9" bash "$HERE/harness/CHECKS/check-skills.sh" >"$TMP/l4.log" 2>&1; then
  no "check-skills пропустил пароль в навыке"
else
  grep -q 'секрет' "$TMP/l4.log" && ok "check-skills ловит секрет в навыке" || no "не та причина FAIL на секрете"
fi

# check-skills: дрейф копии — весь каталог (SKILL.md + references), путь из LOCAL.md
SKROOT="$TMP/skills-root"
mkdir -p "$SKROOT/system"
cp -R "$HERE/skills/system/sysadmin-ops-repo" "$SKROOT/system/"
INST11="$TMP/inst11"
bash "$HERE/opsbin/ops-init.sh" "$INST11" --no-git >/dev/null 2>&1
printf 'profile_skills: %s\n' "$SKROOT" >> "$INST11/LOCAL.md"
OPS_DATA="$INST11" bash "$HERE/harness/CHECKS/check-skills.sh" >"$TMP/sk1.log" 2>&1 \
  && ok "check-skills зелёный при совпадающей копии" || { no "check-skills красный при совпадающей копии"; cat "$TMP/sk1.log"; }
printf '\nстрочка дрейфа\n' >> "$SKROOT/system/sysadmin-ops-repo/references/new-windows-host-onboarding.md"
if OPS_DATA="$INST11" bash "$HERE/harness/CHECKS/check-skills.sh" >"$TMP/sk2.log" 2>&1; then
  no "check-skills пропустил дрейф в reference-файле"
else
  grep -q 'разошлась с мастером' "$TMP/sk2.log" && ok "check-skills ловит дрейф reference-файла" || no "не та причина FAIL на reference"
fi
INST12="$TMP/inst12"
bash "$HERE/opsbin/ops-init.sh" "$INST12" --no-git >/dev/null 2>&1
printf 'profile_skills: ~/ops-nope-%s\n' "$$" >> "$INST12/LOCAL.md"
if OPS_DATA="$INST12" bash "$HERE/harness/CHECKS/check-skills.sh" >"$TMP/sk3.log" 2>&1; then
  no "check-skills молча зеленеет на несуществующем profile_skills (тильда)"
else
  grep -q 'несуществующий каталог' "$TMP/sk3.log" && ok "check-skills ругается на несуществующий profile_skills" || no "не та причина FAIL на пути"
fi

# check-drift: версия, обёртка, _templates и runbook-и
DRIFT_INST="$TMP/inst13"
bash "$HERE/opsbin/ops-init.sh" "$DRIFT_INST" --no-git >/dev/null 2>&1
OPS_DATA="$DRIFT_INST" OPS_SSH_WRAPPER="$TMP/no-such-wrapper" \
  bash "$HERE/harness/CHECKS/check-drift.sh" >"$TMP/dr1.log" 2>&1 \
  && ok "check-drift зелёный на свежем инстансе без обёртки" || { no "check-drift красный на свежем инстансе"; cat "$TMP/dr1.log"; }
printf '#!/bin/sh\necho old-wrapper\n' > "$TMP/wrap"; chmod +x "$TMP/wrap"
if OPS_DATA="$DRIFT_INST" OPS_SSH_WRAPPER="$TMP/wrap" bash "$HERE/harness/CHECKS/check-drift.sh" >"$TMP/dr2.log" 2>&1; then
  no "check-drift пропустил старую обёртку"
else
  grep -q 'обёртка отличается' "$TMP/dr2.log" && ok "check-drift ловит старую обёртку" || no "не та причина FAIL на обёртке"
fi
cp "$HERE/harness/share/ops-ssh-macos" "$TMP/wrap"
OPS_DATA="$DRIFT_INST" OPS_SSH_WRAPPER="$TMP/wrap" \
  bash "$HERE/harness/CHECKS/check-drift.sh" >/dev/null 2>&1 \
  && ok "check-drift зелёный при совпадающей обёртке" || no "check-drift красный при совпадающей обёртке"
# путь обёртки приходит и из LOCAL.md; комментарий в той же строке не должен
# уезжать в путь — иначе чек ищет файл с решёткой в имени и молча SKIP-ит
printf 'ops_wrapper: %s   # путь установленной обёртки\n' "$TMP/wrap" >> "$DRIFT_INST/LOCAL.md"
OPS_DATA="$DRIFT_INST" bash "$HERE/harness/CHECKS/check-drift.sh" >"$TMP/dr5.log" 2>&1 \
  && ok "check-drift читает ops_wrapper из LOCAL.md (комментарий срезан)" \
  || { no "ops_wrapper из LOCAL.md не прочитан"; grep -i 'обёртк' "$TMP/dr5.log" | head -3; }
sed -i.bak 's/^harness=.*/harness=0.0.1/' "$DRIFT_INST/.ops-version"
if OPS_DATA="$DRIFT_INST" OPS_SSH_WRAPPER="$TMP/wrap" bash "$HERE/harness/CHECKS/check-drift.sh" >"$TMP/dr3.log" 2>&1; then
  no "check-drift пропустил отстающую версию инстанса"
else
  grep -q 'прогони ops-update' "$TMP/dr3.log" && ok "check-drift ловит отстающую версию" || no "не та причина FAIL на версии"
fi
printf 'local edit\n' >> "$DRIFT_INST/_templates/asset.md"
if OPS_DATA="$DRIFT_INST" OPS_SSH_WRAPPER="$TMP/wrap" bash "$HERE/harness/CHECKS/check-drift.sh" >"$TMP/dr4.log" 2>&1; then
  no "check-drift пропустил правку _templates в инстансе"
else
  grep -q '_templates' "$TMP/dr4.log" && ok "check-drift ловит правку _templates" || no "не та причина FAIL на шаблонах"
fi

# работы: индекс по датам, генерация активной панели, ops-works
WINST="$TMP/inst14"
bash "$HERE/opsbin/ops-init.sh" "$WINST" --no-git >/dev/null 2>&1
cat > "$WINST/WORKS/W-001-demo.md" <<'WC'
---
id: W-001
title: Демо работа по сети
status: done
class: change
asset: hosts/demo
opened: 2026-11-04
closed: 2026-11-05
next_step: ""
report: REPORTS/R-001-2026-11-05.md
---
# W-001 — демо
WC
cat > "$WINST/WORKS/W-002-demo.md" <<'WC'
---
id: W-002
title: Демо активная работа
status: blocked
class: risky
asset: hosts/demo
opened: 2026-11-01
closed: ""
next_step: "ждём цель в сети"
---
# W-002 — демо
WC
OPS_DATA="$WINST" bash "$HERE/harness/CHECKS/gen-index.sh" >"$TMP/wg.log" 2>&1 \
  && ok "gen-index собрал панель работ" || { no "gen-index на панели работ"; cat "$TMP/wg.log"; }
{ [ -f "$WINST/WORKS/_index.md" ] && grep -q '2026-11-05 | W-001' "$WINST/WORKS/_index.md"; } \
  && ok "WORKS/_index.md перечисляет закрытую работу по дате" || no "в _index.md нет закрытой работы по дате"
grep -q 'W-002' "$WINST/WORKS/_active.md" 2>/dev/null \
  && ok "_active.md собрана из статусов" || no "в _active.md нет активной работы"
grep -q 'Закрыто | ID | Работа' "$WINST/INDEX.md" 2>/dev/null \
  && ok "INDEX показывает закрытые работы" || no "в INDEX нет раздела «Сделано»"
out="$(OPS_DATA="$WINST" bash "$HERE/opsbin/ops-works.sh" 2>&1)"
case "$out" in *W-002*) ok "ops-works active показывает незакрытую";; *) no "ops-works active: $out";; esac
case "$out" in *W-001*) no "ops-works active показал закрытую работу";; *) ok "ops-works active не показывает закрытые";; esac
out="$(OPS_DATA="$WINST" bash "$HERE/opsbin/ops-works.sh" done --day 2026-11-05 2>&1)"
case "$out" in *W-001*) ok "ops-works done --day находит работу по дате";; *) no "done --day: $out";; esac
out="$(OPS_DATA="$WINST" bash "$HERE/opsbin/ops-works.sh" day 2026-11-05 2>&1)"
printf '%s' "$out" | grep -q 'работы закрыты' && printf '%s' "$out" | grep -q 'W-001' \
  && ok "ops-works day показывает закрытие работы" || no "day: $(printf '%s' "$out" | head -3)"
out="$(OPS_DATA="$WINST" bash "$HERE/opsbin/ops-works.sh" show W-002 2>&1)"
case "$out" in *"W-002"*) ok "ops-works show находит карточку";; *) no "show: $out";; esac
out="$(OPS_DATA="$WINST" bash "$HERE/opsbin/ops-works.sh" stale --days 0 2>&1)"
case "$out" in *W-002*) ok "ops-works stale ловит незакрытую";; *) no "stale: $out";; esac

# --- дистрибутив как профиль Hermes -----------------------------------------
# Смысл этих сценариев: профиль ставится одной командой и в нём не оказывается
# ничего, чего там быть не должно (данных инстанса, чужих чатов, личных имён),
# а обновление работает без git, потому что профиль — не репозиторий.

# 27. манифест дистрибутива сходится с деревом и не заявляет данные пользователя
DIST="$HERE/distribution.yaml"
if [ -f "$DIST" ]; then
  ok "distribution.yaml есть"
  dv="$(sed -n 's/^version:[[:space:]]*//p' "$DIST" | head -1 | tr -d '"')"
  hv="$(sed -n 's/^harness=//p' "$HERE/VERSION")"
  [ "$dv" = "$hv" ] && ok "версия манифеста = VERSION ($hv)" || no "version: '$dv' != VERSION '$hv'"
  bad=""; miss=""
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$p" in
      ops|ops/*|memories|memories/*|sessions|sessions/*|secrets|secrets/*|vault|vault/*|local|local/*|state.db|.env|.env.*|plans|plans/*|workspace|workspace/*|home|home/*|backups|backups/*|cache|cache/*)
        bad="$bad $p" ;;
    esac
    [ -e "$HERE/$p" ] || miss="$miss $p"
  done <<EOF
$(awk '/^distribution_owned:/{f=1;next} f&&!/^[[:space:]]/{f=0} f&&/^[[:space:]]*-[[:space:]]*/{sub(/^[[:space:]]*-[[:space:]]*/,"");print}' "$DIST")
EOF
  [ -z "$bad" ] && ok "манифест не заявляет данные пользователя" || no "в distribution_owned данные пользователя:$bad"
  [ -z "$miss" ] && ok "все пути манифеста существуют в дереве" || no "нет путей из манифеста:$miss"
else
  no "нет distribution.yaml — профиль не установить"
fi

# 28. MANIFEST.sha256 соответствует дереву: иначе раздаётся не то, что проверено
if [ -f "$HERE/opsbin/ops-release.sh" ]; then
  if bash "$HERE/opsbin/ops-release.sh" --check >"$TMP/man.log" 2>&1; then
    ok "MANIFEST.sha256 актуален"
  else
    no "MANIFEST.sha256 устарел — прогони opsbin/ops-release.sh"; tail -6 "$TMP/man.log"
  fi
fi

# 29. обновление без git: в профиле нет .git, и это не мешает миграциям и шаблонам
KIT="$TMP/kit"; mkdir -p "$KIT"
( cd "$HERE" && tar cf - --exclude .git --exclude vendor . ) 2>/dev/null | ( cd "$KIT" && tar xf - ) 2>/dev/null
[ ! -d "$KIT/.git" ] && ok "тестовый комплект без .git" || no "в комплекте остался .git"
UINST="$TMP/inst-u"
if bash "$KIT/opsbin/ops-init.sh" "$UINST" --no-git >"$TMP/uinit.log" 2>&1; then
  ok "init из комплекта без git"
else
  no "init из комплекта без git"; tail -5 "$TMP/uinit.log"
fi
if OPS_DATA="$UINST" bash "$KIT/opsbin/ops-update.sh" >"$TMP/uupd.log" 2>&1; then
  ok "ops-update без git отработал"
else
  no "ops-update без git"; tail -8 "$TMP/uupd.log"
fi
grep -q '^source=profile$' "$UINST/.ops-version" && ok ".ops-version: source=profile" || no "в .ops-version нет source=profile"
grep -q '^commit=' "$UINST/.ops-version" && no ".ops-version всё ещё пишет commit=" || ok ".ops-version без commit="

# 30. в шаблоне нет личных идентификаторов: репозиторий публичный, и чужие имена
# машин и домашние пути в примерах читаются как утечка. Список конкретных имён
# держать здесь нельзя — он сам их и публикует, поэтому проверка общая: домашние
# пути и адреса вне документационных диапазонов (10/8, 192.0.2.0/24, 198.51.100.0/24,
# 203.0.113.0/24, 127.0.0.1).
personal="$(grep -rnIE "/Users/[a-z]|/home/[a-z]+/" \
  --exclude-dir=.git --exclude='MANIFEST.sha256' --exclude='selftest.sh' "$HERE" 2>/dev/null | head -5)"
publicip="$(grep -rnIE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' --exclude-dir=.git \
  --exclude='MANIFEST.sha256' --exclude='selftest.sh' "$HERE" 2>/dev/null \
  | grep -vE '\b(10\.|127\.0\.0\.1|192\.0\.2\.|198\.51\.100\.|203\.0\.113\.|0\.0\.0\.0|0\.0\.1\.0|239\.255\.255\.250|255\.255|8\.8\.8\.8|1\.1\.1\.1)' \
  | head -5)"
personal="${personal}${publicip:+$'\n'$publicip}"
if [ -z "$personal" ]; then
  ok "личных идентификаторов в шаблоне нет"
else
  no "личные идентификаторы в шаблоне:"; printf '%s\n' "$personal" | sed 's/^/      /'
fi

# 30b. следы механического переименования bin/ -> opsbin/: двойная подстановка
# (`opsopsbin`) и покалеченные системные пути (`/usr/local/opsbin`, `~/.local/opsbin`).
# Один такой случай уже ставил обёртку доступа в несуществующий каталог.
corrupt="$(grep -rnE "opsopsbin|local/opsbin" --exclude-dir=.git --exclude='MANIFEST.sha256' --exclude='selftest.sh' "$HERE" 2>/dev/null | head -5)"
if [ -z "$corrupt" ]; then
  ok "следов двойной подстановки bin/ -> opsbin нет"
else
  no "покалеченные пути после переименования:"; printf '%s\n' "$corrupt" | sed 's/^/      /'
fi

# 31. cron-задания дистрибутива: скрипт есть в scripts/, доставка не угадывает чужой чат
if [ -f "$HERE/cron/jobs.json" ]; then
  if python3 - "$HERE" >"$TMP/cron.log" 2>&1 <<'PY'
import json, os, sys
root = sys.argv[1]
jobs = json.load(open(os.path.join(root, "cron/jobs.json"))).get("jobs", [])
assert jobs, "в cron/jobs.json нет заданий"
for j in jobs:
    name = j.get("name") or j.get("id")
    s = j.get("script")
    assert s, f"{name}: нет script"
    assert os.path.isfile(os.path.join(root, "scripts", s)), f"{name}: нет scripts/{s}"
    assert j.get("deliver") == "local", f"{name}: deliver={j.get('deliver')!r} — чужой чат не угадывается"
print(len(jobs))
PY
  then ok "cron: $(cat "$TMP/cron.log") задания, скрипты на месте, доставка local"
  else no "cron/jobs.json не сходится"; tail -5 "$TMP/cron.log"; fi
fi

# 32. каждый верхний уровень репозитория либо объявлен, либо явно dev-only:
# так новый каталог (например ops/ с данными) не уедет в чужой профиль молча.
declared="$(awk '/^distribution_owned:/{f=1;next} f&&!/^[[:space:]]/{f=0} f&&/^[[:space:]]*-[[:space:]]*/{sub(/^[[:space:]]*-[[:space:]]*/,"");print}' "$DIST" 2>/dev/null)"
# сравнивается верхний компонент: объявлено `cron/jobs.json` — значит каталог
# cron принадлежит дистрибутиву целиком, остальные файлы в нём runtime-овские
declared_top=""
for p in $declared; do declared_top="$declared_top ${p%%/*}"; done
dev_only="README.md CHANGELOG.md LICENSE docs tests vendor"
undeclared=""
for entry in $(cd "$HERE" && ls -A | grep -v '^\.'); do
  case " $declared_top " in *" $entry "*) continue ;; esac
  case " $dev_only " in *" $entry "*) continue ;; esac
  undeclared="$undeclared $entry"
done
if [ -z "$undeclared" ]; then
  ok "каждый верхний уровень дерева объявлен или dev-only"
else
  no "верхний уровень не объявлен и не dev-only:$undeclared"
fi

# 32b. Пустые каталоги шаблона: git их не хранит, поэтому в свежем клоне
# CHANGES/ и PLANS/_archive/ не появляются, и `ops-init.sh` падает на первом
# же журнале. Ловится только у того, кто клонировал: значит проверять здесь.
empty_dirs="$(find "$HERE/harness/_skeleton" -type d -empty 2>/dev/null | head -5)"
if [ -z "$empty_dirs" ]; then
  ok "в шаблоне нет пустых каталогов (пустые держит .gitkeep)"
else
  no "пустые каталоги шаблона git не сохранит: $(printf '%s' "$empty_dirs" | tr '\n' ' ')"
fi

# 33. манифест непустой: пустой distribution_owned включает легаси-режим
# «всё верхнее дерево наше», при котором update заменяет каталоги целиком.
n_declared="$(printf '%s\n' "$declared" | grep -c . || true)"
[ "${n_declared:-0}" -gt 0 ] && ok "distribution_owned задан явно ($n_declared путей)" || no "distribution_owned пуст — легаси-режим опасен"

# 34. установка навыка не копирует каталог сам в себя: в профиле источник и
# назначение — один и тот же путь, и `rm -rf` по нему стирал бы навык.
before="$(find "$HERE/skills/system/sysadmin-ops-repo" -type f | wc -l | tr -d ' ')"
if bash "$HERE/opsbin/ops-install-skill.sh" "$HERE/skills" >"$TMP/sk1.log" 2>&1; then
  after="$(find "$HERE/skills/system/sysadmin-ops-repo" -type f 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$before" = "$after" ] && [ "${after:-0}" -gt 0 ]; then
    ok "install-skill в себя — no-op, навык цел ($after файлов)"
  else
    no "install-skill стёр навык сам в себя ($before -> $after файлов)"
  fi
else
  no "install-skill в себя упал"; tail -3 "$TMP/sk1.log"
fi

echo "---"
echo "selftest: $pass PASS / $fail FAIL"
[ "$fail" -eq 0 ]
