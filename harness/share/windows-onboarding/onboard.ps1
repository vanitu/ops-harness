#Requires -Version 5.1
<#
.SYNOPSIS
  Onboarding of a Windows machine for the ops agent.
.DESCRIPTION
  Idempotent. Steps: ssh (OpenSSH Server + local admin + agent public key + sshd_config),
  notify (ProgramData\ops + scheduled task that shows a message in the user session),
  inventory (facts.json).
  Rollback: -Uninstall.
.EXAMPLE
  .\onboard.ps1
.EXAMPLE
  .\onboard.ps1 -Doctor
.EXAMPLE
  .\onboard.ps1 -With ssh,notify -DryRun
#>
[CmdletBinding()]
param(
  [string]$With = '@@WITH@@',
  [switch]$Uninstall,
  [switch]$Doctor,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$HostId   = '@@HOST_ID@@'
$PubKey   = '@@PUBKEY@@'
$KitVer   = '@@KIT_VERSION@@'
$OpsUser  = 'svc_ops'
$DataDir  = Join-Path $env:ProgramData 'ops'
$NotifyFile = Join-Path $DataDir 'notify.txt'
$ResultFile = Join-Path $DataDir 'onboard-result.json'
$TaskName = 'ops-notify'
$steps    = $With -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }

$result = [ordered]@{
  host_id = $HostId; kit = $KitVer; when = (Get-Date).ToString('s')
  steps = @(); preflight = 'skip'; ssh = 'skip'; notify = 'skip'; inventory = 'skip'; warnings = @()
}

function Say($m)  { Write-Host "==> $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "  ! $m" -ForegroundColor Yellow; $result.warnings += $m }
function Act([string]$what, [scriptblock]$do) {
  if ($DryRun) { Write-Host "  [dry-run] $what" -ForegroundColor DarkGray; return }
  & $do
}

# ---------- preflight ----------
# Answers "will this run at all", not "which policy": the launcher always starts
# PowerShell with -ExecutionPolicy Bypass, so the policy list is informative only.
# The real question behind "window died silently" is whether the engine starts.
function Get-Preflight {
  $o = [ordered]@{ when = (Get-Date).ToString('s'); computer = $env:COMPUTERNAME
                   user = "$env:USERDOMAIN\$env:USERNAME" }

  $ps = Get-Command powershell.exe -ErrorAction SilentlyContinue
  if ($ps) { $o.powershell_path = $ps.Source } else { $o.powershell_path = 'NOT FOUND' }
  $o.powershell_version = $PSVersionTable.PSVersion.ToString()
  $probe = $null
  try {
    $probe = Start-Process -FilePath 'powershell.exe' -ArgumentList '-NoProfile','-Command','exit 0' `
      -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop
  } catch { }
  if ($probe) { $o.powershell_probe_exit = $probe.ExitCode } else { $o.powershell_probe_exit = -1 }

  # Membership by SID: on a localized OS the group is "Администраторы" and
  # Get-LocalGroupMember -Group Administrators fails with 1376.
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  $o.user_sid = $id.User.Value
  $sidGroups = @($id.Groups | ForEach-Object {
    try { $_.Translate([Security.Principal.SecurityIdentifier]).Value } catch { }
  })
  $o.admin_by_sid = ($sidGroups -contains 'S-1-5-32-544')
  $o.admin_by_role = (New-Object Security.Principal.WindowsPrincipal $id).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

  $o.execution_policy = (@(Get-ExecutionPolicy -List | ForEach-Object {
    "$($_.Scope)=$($_.ExecutionPolicy)" }) -join '; ')

  try {
    $d = Get-PSDrive -Name C -ErrorAction Stop
    $o.c_free_gb = [math]::Round($d.Free / 1GB, 1)
  } catch { $o.c_free_gb = 'unknown' }

  $o.programdata = $env:ProgramData
  $o.data_dir = $DataDir
  $o.programdata_writable = $false
  if ($env:ProgramData) {
    $probeFile = Join-Path $DataDir ('.preflight-{0}.tmp' -f $PID)
    try {
      if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory $DataDir -Force | Out-Null }
      'probe' | Set-Content -LiteralPath $probeFile -Encoding ASCII -ErrorAction Stop
      $o.programdata_writable = (Test-Path $probeFile)
      Remove-Item -LiteralPath $probeFile -Force -ErrorAction SilentlyContinue
    } catch { $o.programdata_writable = $false }
  }

  $sshd = Get-Service sshd -ErrorAction SilentlyContinue
  if ($sshd) { $o.sshd = $sshd.Status.ToString() } else { $o.sshd = 'absent' }
  try {
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
    $o.os = "$($os.Caption) build $($os.BuildNumber)"
  } catch { $o.os = 'unknown' }
  return $o
}

function Show-Preflight($pf) {
  foreach ($k in $pf.Keys) { Write-Host ("  {0,-26} {1}" -f $k, $pf[$k]) }
}

function Save-Preflight($pf) {
  $paths = @()
  if ($pf.programdata_writable) { $paths += (Join-Path $DataDir 'preflight.txt') }
  $paths += (Join-Path $env:TEMP 'ops-preflight.txt')
  foreach ($path in $paths) {
    try {
      ($pf.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) |
        Set-Content -LiteralPath $path -Encoding UTF8 -ErrorAction Stop
      return $path
    } catch { }
  }
  return $null
}

Say "host $HostId, kit $KitVer, steps: $($steps -join ',')"

$pf = Get-Preflight

if ($Doctor) {
  Say 'doctor: preflight only, nothing is changed'
  Show-Preflight $pf
  $saved = Save-Preflight $pf
  if ($saved) { Write-Host "preflight file: $saved" } else { Write-Host 'preflight file: NOT WRITTEN' -ForegroundColor Yellow }
  Write-Host ''
  Write-Host 'Doctor installs nothing. When the lines above look sane, run onboard.bat as administrator.'
  exit 0
}

Say 'preflight'
Show-Preflight $pf
$null = Save-Preflight $pf

if (-not $pf.admin_by_role) {
  throw 'preflight: not running as administrator (right-click onboard.bat -> Run as administrator).'
}
if ($pf.powershell_probe_exit -ne 0) {
  Warn "powershell.exe probe exit $($pf.powershell_probe_exit): the engine may be blocked by policy or AppLocker"
}
if (-not $Uninstall) {
  if (($steps -contains 'notify' -or $steps -contains 'inventory') -and -not $pf.programdata_writable) {
    throw "preflight: $DataDir is not writable — notify/inventory cannot write their files (closed ACL?). Fix the ACL or drop those steps."
  }
  if ($pf.c_free_gb -is [double] -and $pf.c_free_gb -lt 0.5) {
    throw "preflight: only $($pf.c_free_gb) GB free on C: — not enough for the OpenSSH MSI."
  }
}
$result.preflight = 'ok'

# ---------- uninstall ----------
if ($Uninstall) {
  Say 'uninstall'
  Act 'remove scheduled task' {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
      Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    }
  }
  Act 'remove agent key from administrators_authorized_keys' {
    $f = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    if (Test-Path $f) {
      $keep = Get-Content $f | Where-Object { $_ -notmatch [regex]::Escape($PubKey.Split(' ')[1]) -and $_.Trim() -ne '' }
      if ($keep) { Set-Content -Path $f -Value $keep -Encoding ASCII } else { Remove-Item $f -Force }
    }
  }
  Act 'remove svc_ops' {
    if (Get-LocalUser -Name $OpsUser -ErrorAction SilentlyContinue) { Remove-LocalUser -Name $OpsUser }
  }
  Act 'remove ProgramData\ops' {
    if (Test-Path $DataDir) { Remove-Item $DataDir -Recurse -Force }
  }
  Say 'uninstall done (sshd and OpenSSH left in place)'
  return
}

# ---------- ssh ----------
if ($steps -contains 'ssh') {
  Say 'ssh'
  # Порядок: положенный рядом MSI (быстро, без Windows Update) → Windows Update →
  # ошибка. Так задумано, потому что Add-WindowsCapability на медленном WU висит
  # десятки минут, а комплект с MSI ставится за минуту.
  if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) {
    $msi = Get-ChildItem -Path (Split-Path -Parent $PSCommandPath) -Filter 'OpenSSH-Win64-*.msi' -ErrorAction SilentlyContinue |
           Sort-Object Name -Descending | Select-Object -First 1
    if ($msi) {
      Say "installing OpenSSH from $($msi.Name) (local MSI, Windows Update not used)"
      Act "msiexec /i $($msi.Name) /qn" {
        Start-Process msiexec.exe -ArgumentList "/i `"$($msi.FullName)`" /qn /norestart" -Wait | Out-Null
      }
    }
  }
  if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) {
    $cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cap -and $cap.State -ne 'Installed') {
      Say "local MSI not found: installing $($cap.Name) from Windows Update (may take a while)"
      Act "install $($cap.Name)" { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
    }
  }
  if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) {
    Warn 'OpenSSH Server is not installed: put OpenSSH-Win64-*.msi next to onboard.bat and run again'
    $result.ssh = 'failed-no-openssh'
  }
  if (Get-Service sshd -ErrorAction SilentlyContinue) {
    Act 'sshd service: automatic + start' {
      Set-Service sshd -StartupType Automatic
      Start-Service sshd
      if (Get-Service ssh-agent -ErrorAction SilentlyContinue) {
        Set-Service ssh-agent -StartupType Automatic
        try { Start-Service ssh-agent } catch {}
      }
    }
    $rule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
    Act 'firewall 22' {
      if ($rule) { $rule | Enable-NetFirewallRule }
      else {
        New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' `
          -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
      }
    }
    Act "local admin $OpsUser" {
      if (-not (Get-LocalUser -Name $OpsUser -ErrorAction SilentlyContinue)) {
        $pw = -join (1..24 | ForEach-Object { [char]((48..57)+(65..90)+(97..122) | Get-Random) })
        New-LocalUser -Name $OpsUser -Password (ConvertTo-SecureString $pw -AsPlainText -Force) `
          -FullName 'Ops automation' -Description 'SSH account for the ops agent' `
          -PasswordNeverExpires -AccountNeverExpires | Out-Null
      }
      Add-LocalGroupMember -SID 'S-1-5-32-544' -Member "$env:COMPUTERNAME\$OpsUser" -ErrorAction SilentlyContinue
    }
    $keyFile = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    Act 'agent public key + ACL' {
      $dir = Split-Path -Parent $keyFile
      if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir -Force | Out-Null }
      $cur = if (Test-Path $keyFile) { Get-Content $keyFile -Raw } else { '' }
      if ($cur -notmatch [regex]::Escape($PubKey.Split(' ')[1])) {
        Add-Content -LiteralPath $keyFile -Value $PubKey -Encoding ASCII
      }
      icacls $keyFile /inheritance:r | Out-Null
      icacls $keyFile /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
    }
    $cfg = Join-Path $env:ProgramData 'ssh\sshd_config'
    Act 'sshd_config: keys yes, password no' {
      $c = Get-Content $cfg
      $c = $c -replace '^\s*#?\s*PubkeyAuthentication\s+.*','PubkeyAuthentication yes'
      $c = $c -replace '^\s*#?\s*PasswordAuthentication\s+.*','PasswordAuthentication no'
      if (-not (($c -join "`n") -match '(?m)^\s*PubkeyAuthentication')) { $c += 'PubkeyAuthentication yes' }
      Set-Content -Path $cfg -Value $c -Encoding ASCII
      if (-not (((Get-Content $cfg) -join "`n") -match '(?m)^Match Group administrators')) {
        Add-Content $cfg "`nMatch Group administrators`n       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys" -Encoding ASCII
      }
      Restart-Service sshd
    }
    if (-not $DryRun) { $result.ssh = 'ok' }
  }
}

# ---------- notify ----------
if ($steps -contains 'notify') {
  Say 'notify'
  Act 'ProgramData\ops + ACL' {
    if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory $DataDir -Force | Out-Null }
    icacls $DataDir /inheritance:r | Out-Null
    icacls $DataDir /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
  }
  $notifyPs = Join-Path $PSScriptRoot 'notify.ps1'
  $currentUser = "$env:USERDOMAIN\$env:USERNAME"
  Act "scheduled task $TaskName (interactive, user $currentUser)" {
    # Register-ScheduledTask, а не консольная утилита планировщика: у неё
    # /SC ONCE /ST 00:00 означает время «00:00», которое уже прошло, и она
    # отказывается создавать задачу.
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' `
      -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$notifyPs`""
    $pr  = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Highest
    $trg = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
    Register-ScheduledTask -TaskName $TaskName -Action $act -Principal $pr -Trigger $trg `
      -Description 'ops agent message box' -Force | Out-Null
  }
  Act 'write test message' {
    'This machine is now managed by the ops agent. This is a test message.' |
      Set-Content -Path $NotifyFile -Encoding UTF8
  }
  if (-not $DryRun) { $result.notify = "ok:task:$TaskName;user:$currentUser" }
}

# ---------- inventory ----------
if ($steps -contains 'inventory') {
  Say 'inventory'
  Act 'collect facts.json' {
    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    $facts = [ordered]@{
      collected = (Get-Date).ToString('s')
      computer  = $env:COMPUTERNAME
      os        = $os.Caption
      build     = $os.BuildNumber
      ram_gb    = [math]::Round($cs.TotalPhysicalMemory/1GB,1)
      firmware  = $env:firmware_type
      disks     = @(Get-Disk | Select-Object Number,PartitionStyle,@{n='GB';e={[math]::Round($_.Size/1GB)}})
      volumes   = @(Get-Volume | Select-Object DriveLetter,FileSystemType,@{n='GB';e={[math]::Round($_.Size/1GB)}},@{n='FreeGB';e={[math]::Round($_.SizeRemaining/1GB)}})
    }
    ($facts | ConvertTo-Json -Depth 4) | Set-Content -Path (Join-Path $DataDir 'facts.json') -Encoding UTF8
  }
  if (-not $DryRun) { $result.inventory = 'ok' }
}

# ---------- result ----------
Write-Host ''
Write-Host '--- RESULT ---' -ForegroundColor Green
$result | ConvertTo-Json -Depth 4 | Write-Host
if (-not $DryRun) {
  (@{ host = $env:COMPUTERNAME; when = (Get-Date).ToString('s'); steps = $result.steps;
      preflight = $result.preflight;
      ssh = $result.ssh; notify = $result.notify; inventory = $result.inventory;
      warnings = $result.warnings } | ConvertTo-Json -Depth 4) |
    Set-Content -Path $ResultFile -Encoding UTF8
  Write-Host "result file: $ResultFile"
}
Write-Host "IP: " + ((Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' } | Select-Object -First 3).IPAddress -join ', ')
