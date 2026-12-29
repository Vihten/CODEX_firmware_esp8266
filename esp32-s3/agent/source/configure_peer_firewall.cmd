@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0configure_peer_firewall.ps1" -Action Setup
if errorlevel 1 (
  echo Could not confirm the firewall settings. Check the Windows permission prompt or contact your administrator.
  pause
  exit /b 1
)
pause
