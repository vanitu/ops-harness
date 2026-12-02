#Requires -Version 5.1
<#
  notify.ps1 - shows the message that the agent left in ProgramData\ops\notify.txt.
  Runs as a scheduled task in the logged-on user's session (TASK_LOGON_INTERACTIVE_TOKEN),
  so the window really appears on his desktop. No installs, no credentials.
#>
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:ProgramData 'ops'
$f   = Join-Path $dir 'notify.txt'
$log = Join-Path $dir 'notify.log'

if (-not (Test-Path $f)) { exit 0 }

try {
    $msg = (Get-Content -LiteralPath $f -Raw -Encoding UTF8).Trim()
    Remove-Item -LiteralPath $f -Force
    if (-not $msg) { exit 0 }

    Add-Type -AssemblyName PresentationFramework
    [System.Windows.MessageBox]::Show($msg, 'IT / admin', 'OK', 'Information') | Out-Null

    "$(Get-Date -Format s) shown: $($msg.Length) chars" | Add-Content -Path $log -Encoding UTF8
} catch {
    "$(Get-Date -Format s) error: $($_.Exception.Message)" | Add-Content -Path $log -Encoding UTF8
    exit 1
}
