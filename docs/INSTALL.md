# Установка

Что нужно до начала:

- `bash`, `git`, `ssh`, `python3` (только стандартная библиотека — веб-форма онбординга без зависимостей);
- Hermes Agent `>=0.21.0` — для варианта «профиль одной командой»; для варианта «дерево рядом» хватает любого агента с доступом к каталогу;
- `sops` и `age` — только если нужны секреты: без age-ключа `check-secrets` отдаёт SKIP, а не PASS;
- `sudo` — только для жёсткого Linux-варианта двери (создаётся пользователь `opsnet`).

Проверялось на macOS (BSD `date`, `shasum`) и Linux (GNU `date`, `sha256sum`); `tests/selftest.sh` гоняется на обеих.

## Вариант 1 — профиль Hermes одной командой (рекомендуется)

```bash
hermes profile install github.com/<owner>/<repo> --name ops

hermes profile info ops        # версия, source, requirements
hermes -p ops setup            # модель и ключи: .env из репозитория не приезжает
```

Что приезжает: `SOUL.md`, `AGENTS.md`, `SCHEMA.md`, `VERSION`, `opsbin/`,
`harness/`, `schema/`, `scripts/`, навык `sysadmin-ops-repo`, `cron/jobs.json`
(задачи выключенными — включает владелец) и `MANIFEST.sha256`.
Что не приезжает и не должно: `config.yaml`, `.env`, `ops/`, память, сессии.

Дальше — дерево данных. Оно живёт **внутри профиля, но отдельным git-репозиторием**,
поэтому обновление дистрибутива его не видит:

```bash
P=~/.hermes/profiles/ops
$P/opsbin/ops-init.sh $P/ops
```

`ops-init.sh` создаёт пустое дерево (STATE.md с уровнями 0–3, домены, журналы,
шаблоны документов, RUNBOOKS) и первый коммит. Существующий каталог не
перезаписывает: только пустой или новый.

## Вариант 2 — дерево рядом с уже существующим профилем

Если профиль с агентом уже есть, клонируй репозиторий и разверни данные:

```bash
git clone git@github.com:<owner>/<repo>.git ~/ops-harness
OPS_DATA=~/.hermes/profiles/<профиль>/ops ~/ops-harness/opsbin/ops-init.sh \
  ~/.hermes/profiles/<профиль>/ops
```

Проверки и скрипты запускаются из репозитория с `OPS_DATA=<инстанс>` — в данные
они не копируются:

```bash
OPS_DATA=~/.hermes/profiles/<профиль>/ops ~/ops-harness/opsbin/ops-check.sh
```

## Доступ к парку машин

Ключ один на весь парк (`~/.ops-keys/fleet.key`), приватная часть лежит вне
дерева инстанса и в git не попадает.

```bash
$P/opsbin/ops-keygen.sh            # создать ключ парка (--show — путь и отпечаток)
```

Дальше — «дверь». Два режима, выбор зависит от того, насколько строго нужно
изолировать ключ:

| Режим | Где | Замок |
|---|---|---|
| macOS, «компромисс» | `opsbin/ops-install-wrapper.sh` → `~/.local/bin/ops-ssh` | хост обязан быть карточкой в `ASSETS/hosts`; ключ остаётся у пользователя агента |
| Linux, «жёсткий» | `sudo opsbin/ops-access-init.sh --apply …` | ключ у системного пользователя `opsnet`, агенту не читается; агент ходит через `sudo -u opsnet`, разрешён только список хостов |

```bash
# macOS
$P/opsbin/ops-install-wrapper.sh

# Linux: одна команда собирает пользователя opsnet, ключ, config, allowed-hosts,
# обёртку в /usr/local/bin и строку sudoers. На цели сам не ходит — печатает
# строку для authorized_keys, её вставляет владелец.
sudo $P/opsbin/ops-access-init.sh --agent-user hermes --agent-host 10.0.0.50 \
  --host kassa-01:10.0.0.31 \
  --host vps-01:203.0.113.9:root:43563 \
  --apply
# --check (по умолчанию) — только план; --sync — пересобрать списки из карточек
```

Проверка, что контур живой:

```bash
$P/opsbin/ops-check.sh $P/ops     # панель проверок, rc=1 при FAIL
ops-ssh <id> 'hostname'           # дверь пускает только на хосты из ASSETS/hosts
bash tests/selftest.sh            # проверка самого шаблона (в репозитории кода)
```

## Если что-то не так

| Сообщение | Действие |
|---|---|
| `инстанс на harness X, шаблон Y — прогони ops-update.sh` | `OPS_DATA=<инстанс> opsbin/ops-update.sh` |
| `обёртка отличается от шаблона` | `opsbin/ops-install-wrapper.sh` (update её не ставит) |
| `пустое address:, ops-ssh такой хост не найдёт` | заполнить карточку: адрес, транспорт, откат |
| `port:'abc' (ожидается число 1-65535)` | поправить `port:`; не число — значит опечатка |
| `host:'kuma' (ожидается hosts/<id>)` | у сервиса `host: hosts/<id>`, а не имя |
| `домен — N карточек при уровне 0` | поднять уровень в `STATE.md` (панель врёт) |
| `APPROVALS: нет строки granted для W-0NN` | согласие не записано: сначала строка, потом работа |
| `_templates инстанса разошлись с шаблоном` | `ops-update.sh` перезапишет; свои правки — в другой файл |

Обновление и откат — [UPDATES.md](UPDATES.md). Использование — [USAGE.md](USAGE.md).
