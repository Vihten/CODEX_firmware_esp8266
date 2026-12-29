@echo off
if not "%~1"=="" goto legacy
if not exist "%LOCALAPPDATA%\LED Forge\Codex LAN Agent\start_agent_supervisor.ps1" (
  echo Extract the complete archive and run install_codex_lan_agent.cmd first.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\LED Forge\Codex LAN Agent\start_agent_supervisor.ps1" -OpenOfficeChat
if errorlevel 1 (
  echo Office Chat failed to start. Check the installed agent.log.
  pause
  exit /b 1
)
exit /b 0
:legacy
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0codex_lan_agent.ps1" %*
