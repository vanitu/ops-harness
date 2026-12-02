---
title: Доступ агента к Windows-машине
asset: ASSETS/hosts/
class: risky
last_tested: ""
---

# Доступ к Windows-машине

## Когда применять

Машина под Windows попадает под управление: сервер 1С, терминальный хост,
рабочий ПК бухгалтерии. Linux-часть контура — `RUNBOOKS/access-install.md`.

## Предусловия

- На машине установлен OpenSSH Server (`Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0`).
- Служба `sshd` запущена и в автозапуске.
- Ключ агента уже есть на машине агента (`/var/lib/opsnet/.ssh/id_ops`).
- Согласие владельца: `W-NNN` класса `risky`, строка `granted` в `APPROVALS/`.

## Шаги

1. На машине агента взять публичный ключ:

   ```bash
   sudo cat /var/lib/opsnet/.ssh/id_ops.pub
   ```

2. На Windows, от администратора, положить его в файл администраторов, **не** в
   профиль пользователя:

   ```powershell
   $k = 'from="<адрес агента>",no-port-forwarding,no-agent-forwarding ssh-ed25519 AAAA... ops@main'
   Add-Content -Path C:\ProgramData\ssh\administrators_authorized_keys -Value $k
   icacls C:\ProgramData\ssh\administrators_authorized_keys /inheritance:r `
     /grant "Administrators:F" /grant "SYSTEM:F"
   ```
   → ожидаемо: файл существует, ACL только Administrators и SYSTEM. Иначе sshd
   ключ игнорирует — самая частая причина «не пускает».

3. Сделать PowerShell оболочкой по умолчанию:

   ```powershell
   New-ItemProperty -Path "HKLM:\SOFTWARE\OpenSSH" -Name DefaultShell `
     -Value "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" `
     -PropertyType String -Force
   Restart-Service sshd
   ```
   → ожидаемо: `(Get-Service sshd).Status = Running`.

4. Отключить пароли, оставить только ключи:

   ```powershell
   (Get-Content C:\ProgramData\ssh\sshd_config) -replace '^#?PasswordAuthentication.*','PasswordAuthentication no' |
     Set-Content C:\ProgramData\ssh\sshd_config
   Restart-Service sshd
   ```

5. На машине агента добавить хост в списки доступа (слияние: чужие хосты не
   тронет) и заполнить `known_hosts`:

   ```bash
   opsbin/ops-access-init.sh --apply --host buh-01:10.0.0.41
   ssh-keyscan -H 10.0.0.41 >> /var/lib/opsnet/.ssh/known_hosts
   ```

6. Проверить ровно то же, что на Linux:

   ```bash
   sudo -u opsnet /usr/local/bin/ops-ssh buh-01 'whoami'        → buh-01\administrator
   cat /var/lib/opsnet/.ssh/id_ops                              → Permission denied
   sudo -u opsnet cat /var/lib/opsnet/.ssh/id_ops               → command not allowed
   sudo -u opsnet /usr/local/bin/ops-ssh google.com 'whoami'    → host not allowed
   ```

7. Записать в карточку актива: `## Доступ` (команда, пользователь), `rollback:`,
   `last_verified`, строку в `CHANGES`.

## Проверка успеха

Все четыре команды шага 6 дают ожидаемое, и `whoami` возвращает локального
администратора. Ключ при этом агенту не читается.

## Откат

```powershell
Remove-Item C:\ProgramData\ssh\administrators_authorized_keys
Restart-Service sshd
```
На машине агента — пересобрать списки без этого хоста:

```bash
OPS_DATA=<инстанс> opsbin/ops-access-init.sh --sync
# или полная замена: --apply --replace с оставшимися хостами
```
Проверить, что `ops-ssh buh-01` отвечает `host not allowed`.

## Заметки

- Обычный `authorized_keys` в профиле не работает для членов группы
  Administrators: sshd смотрит в `administrators_authorized_keys`.
- `icacls` обязателен: с наследованными правами sshd отказывает молча.
- Аудит: включить `Audit Process Creation` и перенаправление Security-лога, иначе
  независимого следа «что выполнялось» не будет — аналога `auditd` здесь нет.
- WinRM и RDP — не этот контур. Нужны — отдельный runbook и отдельное решение.
