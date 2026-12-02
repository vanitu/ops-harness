#!/usr/bin/env bash
# 002-classes-and-approvals.sh — классы словами, журнал согласований, седьмое поле CHANGES.
#
# Идемпотентен: повторный запуск ничего не меняет.
#   risk: A|B|C|D  →  class: read|change|risky|forbidden
#   CHANGES: 6 полей → 7 (дописывается «| —» как «разрешил»)
#   LOCAL.md: добавляются переключатели, если их нет
#   APPROVALS/ создаётся
set -eu

ROOT="${OPS_DATA:-${1:-}}"
[ -n "$ROOT" ] || { echo "FAIL: OPS_DATA не задан" >&2; exit 2; }
[ -f "$ROOT/STATE.md" ] || { echo "FAIL: $ROOT не инстанс (нет STATE.md)" >&2; exit 1; }

# 1. risk: B → class: change
find "$ROOT" -type f -name '*.md' -not -path '*/.git/*' | while IFS= read -r f; do
  if grep -qE '^risk:[[:space:]]*[ABCD]([[:space:]]|$)' "$f"; then
    sed -E -i.bak \
      -e 's/^risk:[[:space:]]*A([[:space:]]|$)/class: read\1/' \
      -e 's/^risk:[[:space:]]*B([[:space:]]|$)/class: change\1/' \
      -e 's/^risk:[[:space:]]*C([[:space:]]|$)/class: risky\1/' \
      -e 's/^risk:[[:space:]]*D([[:space:]]|$)/class: forbidden\1/' \
      "$f"
    rm -f "$f.bak"
  fi
done

# 2. Журнал согласований
mkdir -p "$ROOT/APPROVALS"
touch "$ROOT/APPROVALS/.gitkeep"
month="$(date +%Y-%m)"
[ -f "$ROOT/APPROVALS/$month.log" ] || cat > "$ROOT/APPROVALS/$month.log" <<'EOF'
# Журнал согласований — <YYYY-MM>
# Формат: ДАТА ВРЕМЯ | W-NNN | класс | что запрошено | granted|denied|expired | кто | дословно
# Append-only. Строка здесь — единственное доказательство согласия.
EOF

# 3. CHANGES: дописать седьмое поле
for f in "$ROOT"/CHANGES/*.log; do
  [ -f "$f" ] || continue
  tmp="$f.tmp"
  : > "$tmp"
  while IFS= read -r line; do
    case "$line" in
      ''|'#'*) printf '%s\n' "$line" >> "$tmp" ;;
      *)
        if [ "$(printf '%s' "$line" | awk -F'|' '{print NF}')" -eq 6 ]; then
          printf '%s | —\n' "$line" >> "$tmp"
        else
          printf '%s\n' "$line" >> "$tmp"
        fi ;;
    esac
  done < "$f"
  mv "$tmp" "$f"
done

# 4. Переключатели в LOCAL.md
if [ -f "$ROOT/LOCAL.md" ]; then
  if ! grep -q '^change_requires_approval:' "$ROOT/LOCAL.md"; then
    cat >> "$ROOT/LOCAL.md" <<'EOF'

## Настройки контура

```
change_requires_approval: yes
target_root: yes
review: YYYY-MM-DD
```
EOF
  fi
  if ! grep -q '^target_root:' "$ROOT/LOCAL.md"; then
    printf 'target_root: yes\n' >> "$ROOT/LOCAL.md"
  fi
fi

echo "002-classes-and-approvals: классы переименованы, APPROVALS/ на месте"
