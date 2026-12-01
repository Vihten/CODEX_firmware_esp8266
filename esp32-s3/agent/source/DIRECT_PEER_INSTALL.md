# Direct peer chat on Windows

## Незалежні оновлення Windows-агента

Для переходу з попередньої версії один раз оновіть агент через вебсторінку
табло з перехідною прошивкою або розпакуйте [Windows-архів](https://github.com/Vihten/CODEX_firmware_esp8266/raw/refs/heads/main/windows/agent/bootstrap.zip)
і запустіть `update_codex_lan_agent.cmd` під користувачем Windows, який
встановив агент.

Починаючи з версії `20261201130000`, агент, прив’язаний до табло, сам
перевіряє підписані оновлення в `windows/agent/` на GitHub. Для цього ПК
потрібен доступ до GitHub через HTTPS. Кнопка на оновленому табло дозволяє
запросити позачергову перевірку. Після встановлення новий номер версії
з’явиться в картці агента, коли ПК знову зв’яжеться з табло.

## For PCs updated from the controller web page

Download the matching published agent bootstrap archive and extract it. In an
Administrator terminal opened in the extracted folder, run one command:

    .\configure_peer_firewall.cmd

Run this on each participating PC that should accept incoming peer traffic.
The helper can run directly from the extracted folder. Running the manual
installer again is unnecessary. Administrative privileges apply to firewall
changes. Normal agent operation and peer chat run as the signed-in user.

The helper configures two inbound Windows PowerShell rules. Discovery uses
UDP 4214 and chat uses TCP 4215. Both rules apply only to Domain and Private
profiles, limit remote addresses to LocalSubnet, and block edge traversal.
The peer protocol authenticates the connection separately. Preview the
operation in an ordinary terminal with:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\configure_peer_firewall.ps1 -Action Enable -WhatIf

To remove the two rules, use an Administrator terminal:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\configure_peer_firewall.ps1 -Action Remove

## Manual installation

Extract the complete bootstrap. Run install_codex_lan_agent.cmd for a new
installation or update_codex_lan_agent.cmd for an existing installation with
saved connection settings. Both launch Windows PowerShell. From PowerShell,
the corresponding .ps1 scripts also work directly. Run these as the regular
Windows user who will run the agent.

The editable source has a separate agent_chat_peer.ps1 beside
agent_chat_ipc.ps1. Keep both when running directly from source. The release
builder and source installer embed the peer functions into agent_chat_ipc.ps1
for installed use. The existing signed web updater still verifies exactly ten
files. Firewall setup is a separate, explicit operation.
