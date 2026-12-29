@echo off
setlocal
set "OFFICE_CHAT_SETUP_CONSOLE=1"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0install_codex_lan_agent.ps1" %*
if errorlevel 1 (
  pause
  exit /b 1
)
