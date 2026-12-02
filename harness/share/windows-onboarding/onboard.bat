@echo off
rem onboard.bat - launcher: elevation check, run log from the first line, onboard.ps1.
rem Pure ASCII on purpose: the console code page on a Russian Windows is 866 and
rem Cyrillic here would turn into garbage in cmd.
setlocal

rem Elevation check via fltmc, not the Server-service-dependent tool: that one
rem returns an error when the service is stopped, so the launcher would think it
rem is not elevated and relaunch itself through UAC forever.
fltmc >nul 2>&1
if %errorlevel% neq 0 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
  exit /b 0
)

rem The log starts before PowerShell, in the elevated copy. A die before the
rem first Write-Host is exactly the case that used to leave nothing to read.
rem Second path is mandatory: a closed ACL on C:\ProgramData\ops is one of the
rem typical failures, and then the log cannot be created there.
set "LOG=%TEMP%\ops-onboard.log"
if defined ProgramData (
  if not exist "%ProgramData%\ops" mkdir "%ProgramData%\ops" 2>nul
  echo start %DATE% %TIME% >"%ProgramData%\ops\onboard-run.log" 2>nul
  if exist "%ProgramData%\ops\onboard-run.log" set "LOG=%ProgramData%\ops\onboard-run.log"
)
echo start %DATE% %TIME% >"%LOG%" 2>nul

echo log: %LOG%
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0onboard.ps1" %* >>"%LOG%" 2>&1
set "RC=%errorlevel%"
echo exit=%RC% >>"%LOG%" 2>nul

echo.
echo ===== log: %LOG% =====
if exist "%LOG%" type "%LOG%"
echo.
echo exit code: %RC%
echo log file: %LOG%
pause
