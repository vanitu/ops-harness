# Обновление и откат

```bash
hermes profile update ops                       # приносит код
OPS_DATA=$P/ops $P/opsbin/ops-update.sh         # миграции схемы, шаблоны, AGENTS.md.new, панель
$P/opsbin/ops-install-wrapper.sh                # обёртку update не ставит — это отдельный шаг
$P/opsbin/ops-install-skill.sh <профиль>        # если правился навык
```

Две команды, потому что `profile update` умеет только раскладывать файлы, а
миграции и `AGENTS.md.new` — решение про данные. `AGENTS.md` в инстансе никогда
не перезаписывается: при расхождении рядом появляется `AGENTS.md.new`, слияние
делает владелец. Локальные правила парка живут в `LOCAL.md`, который шаблон не
трогает вообще.

## Бэкап перед обновлением

Данные инстанса — свой git-репозиторий, поэтому бэкап это коммит и отправка истории:

```bash
git -C ~/.hermes/profiles/ops/ops status --short   # должно быть пусто
OPS_DATA=~/.hermes/profiles/ops/ops ~/.hermes/profiles/ops/opsbin/ops-git-backup.sh
```

`ops-git-backup.sh` молчит при успехе и честно падает с `FAIL: у инстанса нет remote backup`,
если копия никуда не уезжает: история, которая копится только локально, бэкапом не считается.

Код отдельного бэкапа не требует: он приезжает из репозитория, и прежнее состояние
всегда можно поставить обратно.

## Откат

**Данные:** инстанс под git, откат — обычный `git` по каталогу данных.

```bash
git -C ~/.hermes/profiles/ops/ops log --oneline -10
git -C ~/.hermes/profiles/ops/ops revert <commit>     # откатить конкретную правку
```

**Код:** переустановка профиля из нужного состояния репозитория. Данные при этом
не трогаются (`--force` перезаписывает код профиля, пользовательские каталоги остаются).

```bash
git clone <repo> /tmp/ops-harness-old && git -C /tmp/ops-harness-old checkout <ref>
hermes profile install /tmp/ops-harness-old --name ops --force
OPS_DATA=~/.hermes/profiles/ops/ops ~/.hermes/profiles/ops/opsbin/ops-update.sh
```

Ограничение, которое лучше знать заранее: **миграции схемы не откатываются**.
`schema/NNN-*.sh` идемпотентны вперёд, обратного хода у них нет. Если миграция
уже применилась и что-то сломалось — восстанавливается панель и код, а данные
поднимаются из бэкапа инстанса.
