# Direct peer chat on Windows

## Незалежні оновлення Windows-агента

Для переходу з попередньої версії один раз оновіть агент через вебсторінку
табло з перехідною прошивкою або розпакуйте [Windows-архів](https://github.com/Vihten/CODEX_firmware_esp8266/raw/refs/heads/main/windows/agent-v2/bootstrap.zip)
і запустіть `update_codex_lan_agent.cmd` під користувачем Windows, який
встановив агент.

Починаючи з версії `20261201130000`, агент, прив’язаний до табло, сам
перевіряє підписані оновлення в `windows/agent-v2/` на GitHub. Для цього ПК
потрібен доступ до GitHub через HTTPS. Кнопка на оновленому табло дозволяє
запросити позачергову перевірку. Після встановлення новий номер версії
з’явиться в картці агента, коли ПК знову зв’яжеться з табло.

## Перше встановлення і відновлення мережі

Розпакуйте весь архів. Запустіть install_codex_lan_agent.cmd від імені
звичайного користувача. Під час встановлення чи ручного оновлення Windows
попросить підтвердити створення правил чату, якщо їх немає. Лише ця дія
потребує прав адміністратора. За відмови встановлення продовжиться, але
вхідні повідомлення та AirDrop можуть бути недоступні. Для керованого
середовища можна виконати install_codex_lan_agent.cmd -SkipPeerFirewall.

Після успішного автооновлення агент запускає чат і один раз перевіряє
правила брандмауера. Якщо правил бракує, Windows попросить підтвердити
дію Windows PowerShell. Відмова не скасовує оновлення. Повторного запиту
для тієї самої версії не буде. Результат записується до agent.log.
Параметр -SkipPeerFirewall вимикає перевірку й для наступних автооновлень
до ручного встановлення без цього параметра.

Для повторної спроби запустіть configure_peer_firewall.cmd з розпакованого архіву.
Перевірте «Мережа і діагностика» → «Стан зв’язку». Для Public окрема пара
правил дозволяє Windows PowerShell приймати UDP 4214 і TCP 4215 лише від
адрес офісної підмережі 10.0.0.0/24. Для TCP локальна адреса також має бути
в цій підмережі. Збіг адрес в іншій мережі можливий, тому чат окремо
перевіряє ключі колег. Профіль Windows і заборонні правила не змінюються.
Якщо адміністратор заборонив локальні правила, зверніться до нього.

Під час автооновлення вже налаштовані ПК лише з Private/Domain не потребують
додаткового підтвердження. Якщо згодом мережу переведено в Public, перевірка
спрацює з наступним оновленням або під час запуску configure_peer_firewall.cmd.

## For PCs updated from the controller web page

After a successful update, the signed restart helper checks the rules automatically.
To retry after a refusal, run the following from the extracted bootstrap folder:

    .\configure_peer_firewall.cmd

Only the affected PC needs a manual retry.
The helper can run directly from the extracted folder. Running the manual
installer again is unnecessary. Administrative privileges apply to firewall
changes. Normal agent operation and peer chat run as the signed-in user.

The helper manages four inbound Windows PowerShell rules. Discovery uses
UDP 4214 and chat uses TCP 4215. Domain and Private use LocalSubnet. Public
uses separate rules with remote addresses restricted to 10.0.0.0/24 and
the same local scope on TCP. UDP also receives multicast and broadcast.
All four rules block edge traversal.
The peer protocol authenticates the connection separately. Preview the
operation in an ordinary terminal with:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\configure_peer_firewall.ps1 -Action Enable -WhatIf

To remove all four rules, use an Administrator terminal:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\configure_peer_firewall.ps1 -Action Remove

## Дистанційна діагностика чату

Відкрийте «Мережа і діагностика» й виберіть колегу. Після оновлення обох агентів
звіт показує профіль Windows, відповідність правил для UDP 4214 і TCP 4215,
кількість отриманих оголошень від різних ПК, довірених і видимих колег.
Збіг правила не гарантує проходження трафіку. Перевірте також пряме з’єднання.

Кожні 12 с агент надсилає в локальну мережу підписаний короткий звіт із кодами
та лічильниками. Він доступний навіть при недоступному вхідному TCP.
Звіт враховується тільки для відомого підпису та застаріває за 45 с.
Список ID видимих колег передається окремо тільки між довіреними агентами
через взаємно автентифікований TLS і застаріває за 75 с. Діагностика не
передає тексти повідомлень, файли, назви правил чи журнали Windows і не
надає доступу до команд на іншому ПК.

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
files. The restart helper embeds the same firewall code as manual setup.
The regular worker, chat and sign-in launch never request elevation.
