---
title: Выдача агенту доступа к целевым машинам
asset: ASSETS/hosts/
class: risky
last_tested: ""
---

# Выдача агенту доступа к целевым машинам

## Когда применять

Один раз на каждой машине, где работает агент (`Ф2` онбординга). При
добавлении хоста — сначала карточка в `ASSETS/hosts/`, потом `--apply`; при
расхождении списка доступа с карточками — `--sync`. Это `risky`: ключ даёт
root на целях и живёт, пока его не отзовут.

Источник правды по списку хостов — `ASSETS/hosts` инстанса. `config` и
`allowed-hosts` производные: `--apply` сливает переданные хосты, не трогая
чужие; `--apply --replace` заменяет список целиком и печатает удалённое;
`--sync` пересобирает списки из карточек и печатает кандидатов на отзыв.

## Предусловия

- Машина агента — Linux, есть `sudo`, `ssh`, `visudo`, `useradd`.
- Известен пользователь, под которым работает агент (`agent_user` в `LOCAL.md`).
- Известны адреса целей. Хоста нет в `ASSETS/hosts/` — сначала карточка, потом доступ.
- Владелец согласовал выдачу: `W-NNN` класса `risky` и строка в `APPROVALS/`.

## Шаги

1. На машине агента, от root, посмотреть план:

   ```bash
   opsbin/ops-access-init.sh --check \
     --agent-user <agent_user> --agent-host <адрес машины агента> \
     --host kassa-01:10.0.0.31 --host nas-01:10.0.0.10
   ```
   → ожидаемо: список хостов и «что будет сделано», без изменений в системе.

2. Применить (слияние — переданные хосты добавятся/обновятся, прочие не тронуты):

   ```bash
   opsbin/ops-access-init.sh --apply ...   # те же аргументы
   ```
   → ожидаемо: создан `opsnet`, ключ `ed25519` в `/var/lib/opsnet/.ssh/id_ops`,
   `allowed-hosts`, `/usr/local/bin/ops-ssh`, строка в sudoers. Чужие хосты в
   config напечатаны как «не тронуты».

3. На каждой цели, от root, добавить публичный ключ (скрипт печатает готовую строку):

   ```bash
   echo 'from="<адрес агента>",no-port-forwarding,no-agent-forwarding,no-X11-forwarding ssh-ed25519 AAAA... ops@...' \
     >> /root/.ssh/authorized_keys
   ```

4. На машине агента заполнить `known_hosts`, иначе `StrictHostKeyChecking=yes` не пустит:

   ```bash
   ssh-keyscan -H 10.0.0.31 >> /var/lib/opsnet/.ssh/known_hosts
   ```

5. Проверить, что работает **и** что ключ не читается:

   ```bash
   sudo -u opsnet /usr/local/bin/ops-ssh kassa-01 'id'      → uid=0(root)
   cat /var/lib/opsnet/.ssh/id_ops                          → Permission denied
   sudo -u opsnet cat /var/lib/opsnet/.ssh/id_ops           → command not allowed
   sudo -u opsnet /usr/local/bin/ops-ssh google.com 'id'    → host not allowed
   ```

6. Записать: `## Доступ` в карточке актива (команда обёртки, пользователь, чем
   проверено), строку в `CHANGES/` с «разрешил», `last_verified` в карточке.

## Синхронизация и отзыв

- Раз в квартал и после любых правок карточек:

  ```bash
  OPS_DATA=<инстанс> opsbin/ops-access-init.sh --sync
  ```
  → ожидаемо: списки пересобраны из `ASSETS/hosts`; карточки без адреса
  напечатаны отдельно (задать через `--apply --host <id>:<адрес>`); алиасы
  без карточек — кандидаты на отзыв.

- Полная замена списка (осторожно, удалённое печатается):

  ```bash
  opsbin/ops-access-init.sh --apply --replace --host kassa-01:10.0.0.31 ...
  ```

- Отзыв сделан, когда `ops-ssh` на хост отвечает `host not allowed` **и** ключ
  убран из `authorized_keys` на цели (шаг отката ниже).

## Проверка успеха

Все четыре команды шага 5 дают ожидаемое. Не «подключился» — а именно отказ на
ключ и отказ на чужой хост. После `--sync` пустых «кандидатов на отзыв» нет или
каждый из них осознанно оставлен.

## Откат

```bash
OPS_DATA=<инстанс> opsbin/ops-access-init.sh --sync    # списки = карточки инстанса
rm /etc/sudoers.d/90-ops-ssh
rm /usr/local/bin/ops-ssh
sed -i '/ops@/d' /root/.ssh/authorized_keys     # на каждой цели
userdel -r opsnet
```
Отзыв на цели не считается сделанным, пока `ssh` не вернул `Permission denied`.

## Заметки

- root на целях — временное решение: `target_root: yes` в `LOCAL.md` с датой
  пересмотра. Сужать — до `ops-rootctl` со списком команд.
- `opsnet` не должен иметь shell: `-s /usr/sbin/nologin`. Ключ читает только он.
- Если у цели нет `sshd` или она под Windows — эта процедура не применяется,
  нужен отдельный runbook (`access-windows.md`), добавление хоста в списки —
  тем же `--apply`.

## Заметки

- root на целях — временное решение: `target_root: yes` в `LOCAL.md` с датой
  пересмотра. Сужать — до `ops-rootctl` со списком команд.
- `opsnet` не должен иметь shell: `-s /usr/sbin/nologin`. Ключ читает только он.
- Если у цели нет `sshd` или она под Windows — эта процедура не применяется,
  нужен отдельный runbook.
