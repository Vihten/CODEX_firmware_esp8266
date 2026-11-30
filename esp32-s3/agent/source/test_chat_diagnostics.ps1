#requires -Version 5.1
# Connectivity diagnostics: verdicts, warnings, transition logging, board roster and tray report.
param([string]$PreviewPath)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
function Check($condition,$label) { if (-not $condition) { throw $label } }
$root = Join-Path ([IO.Path]::GetTempPath()) ('chat-diagnostics-' + [guid]::NewGuid())
$proc = $null
try {
    Initialize-ChatMailbox $root

    # Verdicts, newest first by cause.
    function Peer($beacon,$board=$null,$online=$false,$trusted=$true) {
        [ordered]@{id='885277C6';name='Влад';trusted=$trusted;chat_online=$online;board_online=$board;last_beacon=$beacon;send=$null}
    }
    function Beacon($reason,$age=3,$skew=0,$detail='') { [ordered]@{address='10.0.80.12';reason=$reason;detail=$detail;skew_ms=$skew;age_s=$age;count=1} }
    Check ((Get-ChatPeerVerdict (Peer $null $true $true)) -ceq 'У мережі.') 'Online verdict'
    Check ((Get-ChatPeerVerdict (Peer (Beacon 'outside-lan') $true)) -like '*іншій підмережі (10.0.80.12)*') 'Subnet verdict'
    Check ((Get-ChatPeerVerdict (Peer (Beacon 'key-changed'))) -like 'Під цим ID оголошується інший ключ*OFFICE_CHAT.md*') 'Key verdict'
    Check ((Get-ChatPeerVerdict (Peer (Beacon 'name-changed' 3 0 "trusted as 'Vlad'"))) -like "*trusted as 'Vlad'*") 'Rename verdict'
    Check ((Get-ChatPeerVerdict (Peer (Beacon 'clock-skew' 3 -42000))) -like '*-42 с*') 'Clock verdict'
    Check ((Get-ChatPeerVerdict (Peer (Beacon 'outside-lan' 600) $true)) -like 'Табло бачить цей ПК*') 'Stale observation falls back to board presence'
    Check ((Get-ChatPeerVerdict (Peer $null $false)) -like 'Табло теж не бачить*') 'Board offline verdict'
    Check ((Get-ChatPeerVerdict (Peer (Beacon 'ok') $null $false $false)) -like 'Знайдено, але ще не підтверджено*') 'Candidate verdict'
    $sendFail = Peer $null $null $true
    $sendFail.send = [ordered]@{result='connect-failed';age_s=5}
    Check ((Get-ChatPeerVerdict $sendFail) -like '*доставка не вдалася (connect-failed)*') 'Delivery failure verdict'

    # Merged report from a context whose peer runtime failed, a board roster and a network check.
    Write-ChatObject (Join-Path $root 'network-check.json') ([ordered]@{
        checked_utc=[DateTimeOffset]::UtcNow.ToString('o')
        adapters=@([ordered]@{name='Wi-Fi';description='Fixture';physical=$true;ipv4=@('10.0.80.20/24')})
        profiles=@([ordered]@{adapter='Wi-Fi';category='Public'})
        firewall=[ordered]@{rules=@([ordered]@{name='Fixture block';action='Block';profile='Any';udp4214=$true;tcp4215=$false;program='Any'})}
        errors=@()
    })
    Write-ChatObject (Join-Path $root 'board-roster.json') ([ordered]@{checked_utc=[DateTimeOffset]::UtcNow.ToString('o');status='ok';agents=@(
        [ordered]@{id='885277C6';name='Влад';online=$true},
        [ordered]@{id='BD1A6B88';name='Микола';online=$false},
        [ordered]@{id='5708924E';name='Олексій';online=$true})})
    $log = Join-Path $root 'agent.log'
    $ctx = @{Client='5708924E';Name='Олексій';Root=$root;LogPath=$log;AgentVersion='20261130140000'
        PeerError='Only one usage of each socket address';PeerErrorUtc='2026-11-30T10:00:00Z'
        Bindings=@{'885277C6'=[pscustomobject]@{id='885277C6';name='Влад';fingerprint=('1'*64)}};Online=@{}}
    Publish-ChatDiagnostics $root $ctx -Force
    $report = [IO.File]::ReadAllText((Join-Path $root 'diagnostics.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json
    Check ($report.self_id -ceq '5708924E' -and -not $report.runtime.running -and $report.runtime.error -like 'Only one usage*') 'Runtime failure missing'
    $warnings = @($report.warnings) -join "`n"
    Check ($warnings -like '*Прямий чат не запущено*' -and $warnings -like '*блокує чат: Fixture block*' -and
        $warnings -like '*configure_peer_firewall.cmd*' -and $warnings -like '*«Wi-Fi»*Public*') "Expected warnings: $warnings"
    $ids = @($report.peers | ForEach-Object id)
    Check (($ids -join ',') -ceq '885277C6,BD1A6B88') "Self must be excluded and roster merged: $($ids -join ',')"
    $vlad = $report.peers | Where-Object id -ceq '885277C6'
    Check ($vlad.trusted -and $vlad.board_online -and -not $vlad.chat_online -and $vlad.verdict -like 'Табло бачить цей ПК*') 'Board-only peer verdict'
    Check (($report.peers | Where-Object id -ceq 'BD1A6B88').verdict -like 'Табло теж не бачить*') 'Offline peer verdict'

    # Only transitions are logged.
    Publish-ChatDiagnostics $root $ctx -Force
    $lines = @([IO.File]::ReadAllLines($log,[Text.Encoding]::UTF8))
    Check ($lines.Count -eq 2 -and $lines[0] -like '*Chat: peer 885277C6 (Влад) board-only*' -and $lines[1] -like '*Chat: warnings:*') "Unexpected log: $($lines -join ' / ')"
    $ctx.Online['885277C6'] = $true
    Publish-ChatDiagnostics $root $ctx -Force
    $lines = @([IO.File]::ReadAllLines($log,[Text.Encoding]::UTF8))
    Check ($lines.Count -eq 3 -and $lines[2] -like '*peer 885277C6 (Влад) online - У мережі.*') 'Recovery not logged once'
    # A stale board roster (only refreshed while the tray report is open) is ignored.
    $staleRoster = Read-ChatObject (Join-Path $root 'board-roster.json')
    $freshRoster = [IO.File]::ReadAllText((Join-Path $root 'board-roster.json'))
    $staleRoster.checked_utc = [DateTimeOffset]::UtcNow.AddMinutes(-20).ToString('o')
    Write-ChatObject (Join-Path $root 'board-roster.json') $staleRoster
    $staleCtx = @{Client='5708924E';Name='Олексій';Root=$root;Bindings=@{};Online=@{}}
    Publish-ChatDiagnostics $root $staleCtx -Force
    $staleReport = [IO.File]::ReadAllText((Join-Path $root 'diagnostics.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json
    Check (-not $staleReport.board -and -not @($staleReport.peers).Count) 'Stale board roster used'
    [IO.File]::WriteAllText((Join-Path $root 'board-roster.json'),$freshRoster)
    Publish-ChatDiagnostics $root $ctx -Force
    # Throttle: an unforced publish within 10 s does not rewrite the report.
    $before = [IO.File]::GetLastWriteTimeUtc((Join-Path $root 'diagnostics.json'))
    Start-Sleep -Milliseconds 50
    Publish-ChatDiagnostics $root $ctx
    Check ([IO.File]::GetLastWriteTimeUtc((Join-Path $root 'diagnostics.json')) -eq $before) 'Report not throttled'

    # Idle churn: with unchanged state and no open report, the file is not rewritten.
    function Elapsed($seconds) {
        $o = [pscustomobject]@{Elapsed=[TimeSpan]::FromSeconds($seconds)}
        $o | Add-Member ScriptMethod Restart { } -PassThru
    }
    Remove-Item -LiteralPath (Join-Path $root 'diagnostics-active') -ErrorAction SilentlyContinue
    $ctx.DiagnosticClock = Elapsed 100
    $before = [IO.File]::GetLastWriteTimeUtc((Join-Path $root 'diagnostics.json'))
    Start-Sleep -Milliseconds 50
    Publish-ChatDiagnostics $root $ctx
    Check ([IO.File]::GetLastWriteTimeUtc((Join-Path $root 'diagnostics.json')) -eq $before) 'Unchanged report rewritten while nobody watches'
    [IO.File]::WriteAllText((Join-Path $root 'diagnostics-active'),'')
    Publish-ChatDiagnostics $root $ctx
    Check ([IO.File]::GetLastWriteTimeUtc((Join-Path $root 'diagnostics.json')) -gt $before) 'Open report not refreshed'

    # Runtime-derived warnings with a fake peer runtime.
    function FakePeer($rows,$links,$known=$true) {
        $p = [pscustomobject]@{Pin=('2'*64);BindText='0.0.0.0';TcpPort=4215;DiscoveryPort=4214;LastReceiveError=$null;LanLinksKnown=$known;Rows=$rows;Links=$links}
        $p | Add-Member ScriptMethod Observations { $this.Rows }
        $p | Add-Member ScriptMethod SendErrors { @() }
        $p | Add-Member ScriptMethod LanLinkText { $this.Links } -PassThru
    }
    function Row($id,$reason,$skew) { [pscustomobject]@{id=$id;name='X';address='10.0.0.5';reason=$reason;detail=$null;skew_ms=$skew;age_ms=2000;count=1} }
    $wctx = @{Client='5708924E';Name='Олексій';Root=$root;Online=@{}
        Bindings=@{'ED84A688'=[pscustomobject]@{id='ED84A688';name='OLEG';fingerprint=('3'*64)}}}
    $wctx.Peer = FakePeer @((Row 'ED84A688' 'clock-skew' 41000),(Row '885277C6' 'clock-skew' 39000)) @('10.0.0.110/24')
    Publish-ChatDiagnostics $root $wctx -Force
    $w = (([IO.File]::ReadAllText((Join-Path $root 'diagnostics.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json).warnings) -join "`n"
    Check ($w -like '*Годинник цього ПК*приблизно на -39 с*') "Local clock warning: $w"
    foreach ($case in @(
            @{Rows=@((Row 'ED84A688' 'ok' 0),(Row '885277C6' 'clock-skew' 40000));Warn=$false},
            @{Rows=@((Row 'ED84A688' 'ok' 0),(Row '885277C6' 'clock-skew' -40000));Warn=$false},
            @{Rows=@((Row 'ED84A688' 'ok' 0),(Row '885277C6' 'clock-skew' 40000),(Row 'BD1A6B88' 'clock-skew' 42000));Warn=$true})) {
        $wctx.Peer = FakePeer $case.Rows @('10.0.0.110/24')
        Publish-ChatDiagnostics $root $wctx -Force
        $w = (([IO.File]::ReadAllText((Join-Path $root 'diagnostics.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json).warnings) -join "`n"
        Check (($w -like '*Годинник цього ПК*') -eq $case.Warn) "Clock majority rule ($($case.Rows.Count) rows): $w"
    }
    $wctx.Peer = FakePeer @() @() $false
    $wctx.DiagnosticClock = $null
    Publish-ChatDiagnostics $root $wctx -Force
    $w = (([IO.File]::ReadAllText((Join-Path $root 'diagnostics.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json).warnings) -join "`n"
    Check ($w -notlike '*адаптера*' -and $w -notlike '*не отримує жодних*' -and $w -notlike '*Годинник*') "Unrefreshed adapter snapshot must not warn: $w"
    $wctx.Peer = FakePeer @() @() $true
    Publish-ChatDiagnostics $root $wctx -Force
    $w = (([IO.File]::ReadAllText((Join-Path $root 'diagnostics.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json).warnings) -join "`n"
    Check ($w -like '*Немає жодного фізичного мережевого адаптера*') "Adapter warning: $w"
    $wctx.Peer = FakePeer @() @('10.0.0.110/24') $true
    $wctx.PeerSince = Elapsed 120
    Publish-ChatDiagnostics $root $wctx -Force
    $w = (([IO.File]::ReadAllText((Join-Path $root 'diagnostics.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json).warnings) -join "`n"
    Check ($w -like '*не отримує жодних оголошень*UDP 4214*') "Deaf PC warning: $w"
    # Restore the merged report used by the tray checks below.
    Publish-ChatDiagnostics $root $ctx -Force

    # Live network probe on this PC: must succeed without throwing and keep its shape.
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $network = Get-ChatNetworkCheck -Firewall
    Check ($network.checked_utc -and $network.Contains('adapters') -and $network.firewall -and $network.firewall.Contains('rules')) "Network check shape: $($network.errors -join '; ')"
    "INFO: network check took $([int]$clock.Elapsed.TotalMilliseconds) ms; adapters $(@($network.adapters).Count); firewall rules $(@($network.firewall.rules).Count)"

    # Board roster through the signed loopback relay fixture.
    $client = '01020304'
    $key = Get-ChatSecret $root '112233' $client -Create
    [IO.File]::WriteAllText("$root/fixture.key",[BitConverter]::ToString($key).Replace('-',''))
    [IO.File]::WriteAllText("$root/mode",'idle')
    $fixture = Join-Path $PSScriptRoot 'test_chat_relay_fixture.py'
    $proc = Start-Process python -ArgumentList ('"' + $fixture + '" "' + $root + '"') -WindowStyle Hidden -PassThru
    $deadline = [datetime]::UtcNow.AddSeconds(8)
    while (-not [IO.File]::Exists("$root/port")) {
        if ($proc.HasExited -or [datetime]::UtcNow -gt $deadline) { throw 'Fixture startup failed' }
        Start-Sleep -Milliseconds 30
    }
    $ep = "$root/endpoint.json"
    @{Host='127.0.0.1';HttpPort=[int][IO.File]::ReadAllText("$root/port");Account='53197668';Device='112233'} | ConvertTo-Json | Set-Content -Encoding UTF8 $ep
    $boardCtx = @{Client=$client;Seq=0L;Root=$root}
    $roster = Update-ChatBoardRoster $root $ep $boardCtx
    Check ($roster.status -ceq 'ok' -and (@($roster.agents).id -join ',') -ceq 'AABBCCDD') "Board roster: $($roster.status) $($roster.error)"
    $second = Update-ChatBoardRoster $root $ep $boardCtx
    Check ($second.status -ceq 'ok') 'Second roster request reused a sequence'
    [IO.File]::WriteAllText("$root/mode",'oversize')
    $broken = Update-ChatBoardRoster $root $ep $boardCtx
    Check ($broken.status -ceq 'unreachable' -and $broken.error) 'Roster failure not reported'
    $unpaired = Update-ChatBoardRoster $root $ep @{Client='0A0B0C0D';Seq=0L;Root=$root}
    Check ($unpaired.status -ceq 'not-paired') 'Unpaired PC must not contact the board'

    # Automatic board pairing. Fixed vector shared with tool/chat_relay_test.cpp (firmware).
    $vector = Get-ChatDerivedKey '47354d2124e3d4301cf7c6119a5fe3d988995f8641860145f9cfd0adae9d2d72' '00000001'
    Check (([BitConverter]::ToString($vector).Replace('-','').ToLowerInvariant()) -ceq '65fd4a1fc3435213f5d9e981e56e262add2db1b4c4d24bcad14cbd14b589a231') 'Derived chat key differs from firmware'
    Check ((Get-ChatMac $vector ("LFCHAT1-AUTO","0123456789abcdef","00000001" -join [char]10)) -ceq '9e4494f3817515ab3b809225119e43472f9968e376347cd4f62ddee525f14796') 'Auto-pairing proof differs from firmware'
    $auto = Join-Path $root 'auto'; Initialize-ChatMailbox $auto
    $agentDir = Join-Path $root 'agent-dir'; [void][IO.Directory]::CreateDirectory($agentDir)
    $secretHex = -join (1..32 | ForEach-Object { '{0:x2}' -f (Get-Random -Maximum 256) })
    [IO.File]::WriteAllText("$root/fixture.secret",$secretHex)
    $autoCtx = @{Client=$client;Seq=0L;Root=$auto;LogPath=(Join-Path $root 'auto.log')}
    function AutoState { (Read-ChatObject "$auto/board-auto.json").state }
    function CallCount { if ([IO.File]::Exists("$root/calls")) { @(Get-Content "$root/calls").Count } else { 0 } }
    # No update identity yet: nothing is sent.
    $before = CallCount
    Update-ChatBoardAutoPair $auto $ep $autoCtx $agentDir
    Check ((AutoState) -ceq 'no-update-identity' -and (CallCount) -eq $before) 'Pairing without update identity contacted the board'
    Write-ChatObject "$agentDir/agent-update-identity.json" @{device='112233';secret=$secretHex}
    $keyFile = "$auto/chat-key-112233-$client.bin"
    foreach ($case in @(@{Mode='autopending';State='pending'},@{Mode='autoforged';State='unreachable'},@{Mode='autoconflict';State='waiting-for-telemetry-or-binding'})) {
        [IO.File]::WriteAllText("$root/mode",$case.Mode); $autoCtx.AutoPairNext = $null
        Update-ChatBoardAutoPair $auto $ep $autoCtx $agentDir
        Check ((AutoState) -ceq $case.State -and -not [IO.File]::Exists($keyFile)) "Auto-pairing $($case.Mode): $(AutoState)"
    }
    Check ($autoCtx.AutoPairNext -gt [DateTime]::UtcNow -and $autoCtx.AutoPairNext -le [DateTime]::UtcNow.AddMinutes(1)) 'Missing telemetry needs a short, bounded retry'
    # A stale random key stays untouched until the board rejects it.
    Save-ChatSecret $auto '112233' $client ([byte[]](1..32))
    [IO.File]::WriteAllText("$root/mode",'idle'); $autoCtx.AutoPairNext = $null
    $before = CallCount
    Update-ChatBoardConnection $auto $ep $autoCtx $agentDir $false
    Check ((CallCount) -eq $before + 4) 'Expected state/roster rejection followed by state/auto-enroll'
    $stored = Get-ChatSecret $auto '112233' $client
    $expected = Get-ChatDerivedKey $secretHex $client
    Check ((AutoState) -ceq 'enrolled' -and -not $autoCtx.BoardRejected -and
        [Convert]::ToBase64String($stored) -ceq [Convert]::ToBase64String($expected)) 'Confirmed derived key not stored'
    $autoCtx.RosterClock = Elapsed 901
    $before = CallCount
    Update-ChatBoardConnection $auto $ep $autoCtx $agentDir $false
    Update-ChatBoardConnection $auto $ep $autoCtx $agentDir $false
    $paired = Read-ChatObject "$auto/board-roster.json"
    Check ($paired.status -ceq 'ok' -and (CallCount) -eq $before + 2) 'Periodic signed check failed or repeated on idle tick'
    $protected = [Convert]::ToBase64String([IO.File]::ReadAllBytes($keyFile))
    $proc.Kill(); $proc.WaitForExit()
    $autoCtx.RosterClock = Elapsed 901
    Update-ChatBoardConnection $auto $ep $autoCtx $agentDir $false
    $offline = Read-ChatObject "$auto/board-roster.json"
    Check ($offline.status -ceq 'unreachable' -and -not $autoCtx.BoardRejected -and
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($keyFile)) -ceq $protected) 'Offline board changed the protected key'
    Check ((Get-Content (Join-Path $root 'auto.log') -Raw) -like '*paired automatically*') 'Automatic pairing not logged'
} catch {
    if ([IO.Path]::GetFileName($root) -match '^chat-diagnostics-[0-9a-f-]{36}$') { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    throw
} finally {
    if ($proc) { if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }; $proc.Dispose() }
}
try {
    . (Join-Path $PSScriptRoot 'agent_chat_ui.ps1') -MailboxRoot $root
    $text = Format-ConnectionDiagnostics (([IO.File]::ReadAllText((Join-Path $root 'diagnostics.json'),[Text.Encoding]::UTF8)) | ConvertFrom-Json)
    foreach ($expected in 'Цей ПК: Олексій (5708924E)','[+] Влад (885277C6): У мережі.','[-] Микола (BD1A6B88): Табло теж не бачить',
            'Прямий чат: НЕ ПРАЦЮЄ','Брандмауер: «Fixture block» Block UDP 4214','Wi-Fi [фізичний, Public]: 10.0.80.20/24') {
        Check ($text.Contains($expected)) "Report text lacks '$expected':`n$text"
    }
    Check ((Format-ConnectionDiagnostics $null) -like 'Звіт ще не сформовано*') 'Empty report text'
    [Windows.Forms.Application]::EnableVisualStyles()
    Show-ConnectionDiagnostics
    Check ($script:diagnosticWindow -and $script:diagnosticView.Text -ceq $text) 'Window does not show the report'
    Check ([IO.File]::Exists((Join-Path $root 'diagnostics-active'))) 'Open report did not request fresh board presence'
    $first = $script:diagnosticWindow
    Show-ConnectionDiagnostics
    Check ([object]::ReferenceEquals($first,$script:diagnosticWindow)) 'Second open created another window'
    if ($PreviewPath) {
        [Windows.Forms.Application]::DoEvents()
        $bitmap = New-Object Drawing.Bitmap($first.Width,$first.Height)
        try { $first.DrawToBitmap($bitmap,[Drawing.Rectangle]::new(0,0,$bitmap.Width,$bitmap.Height)); $bitmap.Save($PreviewPath) } finally { $bitmap.Dispose() }
    }
    $first.Close(); $first.Dispose()
    Check (-not $script:diagnosticWindow) 'Window state not cleared on close'
    'PASS: diagnostic verdicts, merged report, warnings, transition-only logging, throttling, live network probe, signed board roster and tray report window'
} finally {
    if ([IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($root) -match '^chat-diagnostics-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}
