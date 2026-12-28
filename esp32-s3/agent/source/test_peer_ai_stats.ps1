#requires -Version 5.1
param([switch]$Election)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_chat_peer.ps1)
Initialize-ChatPeerWire
$base = Join-Path ([IO.Path]::GetTempPath()) ('lf-ai-'+[guid]::NewGuid().ToString('N'))
$keys = @()
$certs = @()
$peers = @()
$addresses = '127.0.0.2','127.0.0.3'
$ids = 'AAAAAAAA','BBBBBBBB'
$names = 'Alice','Bob'
function Check($ok,$label) { if (!$ok) { throw $label } }
function Wait-State($label,[scriptblock]$check,[int]$seconds=7) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (!(& $check)) {
        if ($timer.Elapsed.TotalSeconds -gt $seconds) { throw "Timed out: $label" }
        Start-Sleep -Milliseconds 50
    }
}
try {
    $tap = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]'127.0.0.5',0))
    $port = $tap.Client.LocalEndPoint.Port
    foreach ($i in 0..1) {
        $key = [Security.Cryptography.RSA]::Create(2048)
        $keys += $key
        $req = [Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$($names[$i])",$key,
            [Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $fixture = $req.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1),[DateTimeOffset]::Now.AddDays(1))
        # Schannel needs a key container. Reimport in memory without PersistKeySet or a store entry.
        try {
            $certs += [Security.Cryptography.X509Certificates.X509Certificate2]::new(
                $fixture.Export([Security.Cryptography.X509Certificates.X509ContentType]::Pfx))
        } finally { $fixture.Dispose() }
        $dir = Join-Path $base $ids[$i]
        foreach ($sub in 'inbox','seen') { [void][IO.Directory]::CreateDirectory((Join-Path $dir $sub)) }
        $peers += [CodexLan.PeerWireV1]::new($dir,$ids[$i],$names[$i],$certs[$i],[ipaddress]$addresses[$i],
            [ipaddress]$addresses[1-$i],$port,0,[string[]]@())
    }

    $alice,$bob = $peers
    $first = '20261214,123456789,-1,9876543210,0,100,-1,1797598800'
    $last = '20261214,123456790,4,9876543211,4,99,0,1797598815'
    if ($Election) {
        # Real signed discovery and two-way TLS on loopback. Replace only the API result.
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'codex_lan_agent.ps1'),[ref]$null,[ref]$null)
        foreach ($fnName in 'Get-AccountFingerprint','Test-ClaudeQuotaFresh','New-ClaudeQuotaPoller','Update-ClaudeElection') {
            $fn=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName},$true)
            . ([scriptblock]::Create($fn.Extent.Text))
        }
        function Write-AgentStatus($msg) { Write-Host $msg }
        $a=New-ClaudeQuotaPoller; $b=New-ClaudeQuotaPoller
        $a.Configured=$b.Configured=$true
        $alice.Trust($ids[1],$names[1],$bob.Pin)
        $bob.Trust($ids[0],$names[0],$alice.Pin)
        $alice.SetAiStats($first)
        $bob.SetAiStats($last)
        Wait-State 'single elected poller and quota delivered' {
            $now=[DateTimeOffset]::UtcNow
            Update-ClaudeElection $a $alice $ids[0] '53197668' $now
            Update-ClaudeElection $b $bob $ids[1] '53197668' $now
            Check $b.Passive 'Second agent tried to poll during discovery'
            if (!$a.Passive -and !$a.Quota) {
                $a.Quota=@{Remaining=47;Fingerprint='53197668';FetchedAt=$now;ResetAt=$now.AddDays(2)}
            }
            $null -ne $b.Remote -and $b.Remote.Remaining -eq 47 -and
                $alice.ClaudeStates()[0].EndsWith(',AAAAAAAA')
        } 55
        Check ($a.Quota.FetchedAt.ToUnixTimeSeconds() -eq $b.Remote.FetchedAt.ToUnixTimeSeconds()) 'Wrong sample date'
        $alice.Dispose()
        $peers=@($bob)
        Wait-State 'leader takeover' {
            Update-ClaudeElection $b $bob $ids[1] '53197668' ([DateTimeOffset]::UtcNow)
            !$b.Passive -and $b.Leader -eq $ids[1] -and !$b.Remote
        } 50
        'PASS loopback election, TLS delivery and leader exit'
        return
    }
    $stamp=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $claim="53197668,2,47,$stamp,$($stamp+3600),0,$stamp,AAAAAAAA"
    $alice.SetClaudeState($claim)
    $bob.SetClaudeState("53197668,1,-1,0,0,0,$stamp,-")
    foreach ($invalid in @("53197668,1,47,$stamp,$($stamp+3600),0,$stamp,AAAAAAAA","53197668,2,101,$stamp,$($stamp+3600),0,$stamp,AAAAAAAA","$claim|extra")) {
        $rejected=$false
        try { $alice.SetClaudeState($invalid) } catch [IO.InvalidDataException] { $rejected=$true }
        Check $rejected 'Invalid Claude payload accepted'
    }
    [IO.File]::WriteAllText((Join-Path $alice.MailboxRoot 'taskbar-state.txt'),'compact')
    $alice.SetAiStats($first)
    $alice.SeedAiStats($last)
    foreach ($bad in '20261215,1,2,3,4,5,6,7','20260230,1,2,3,4,5,6,7',
            '20261214,-2,2,3,4,5,6,7','20261214,1,2,3,4,101,6,7',
            '20261214,1,2,3,4,5,6','20261214,1,2,3,4,5,6,9223372036854775808',
            "$first|extra","$first`n",("20261214,1,2,3,4,5,6,"+[char]0x0661)) {
        $rejected = $false
        try { $alice.SetAiStats($bad) } catch [IO.InvalidDataException] { $rejected = $true }
        Check $rejected 'Invalid payload accepted'
    }
    $alice.Trust($ids[1],$names[1],$bob.Pin)
    $alice.Trust('DDDDDDDD','Monitor',('D'*64))
    $alice.RestoreRoute('DDDDDDDD',('D'*64),'127.0.0.5')
    Wait-State 'untrusted discovery' { $bob.Candidates().Count -gt 0 }
    Check (!$bob.Candidates()[0].ai_stats) 'Candidate exposed usage'
    $bob.Trust($ids[0],$names[0],$alice.Pin)
    Wait-State 'trusted stats' {
        $alice.SetClaudeState($claim)
        $bob.SetClaudeState("53197668,1,-1,0,0,0,$stamp,-")
        $bob.Roster()[0].ai_stats -ceq $first -and $bob.ClaudeStates().Count -eq 1 -and $alice.ClaudeStates().Count -eq 1
    } 28
    Wait-State 'taskbar state from trusted peer' { $bob.Roster()[0].widget -ceq 'compact' } 20
    Check ($bob.ClaudeStates()[0] -ceq "AAAAAAAA,$claim") 'Quota did not follow the pinned sender'
    Check (!$alice.Roster()[0].ai_stats) 'Missing measurements became numbers'
    $alice.SetAiStats('-1,-1,-1,-1,-1,-1,-1,-1')
    $alice.SetAiStats($last)
    $alice.SetAiWorking($true)
    Wait-State 'activity while throttled' { $bob.Roster()[0].ai_working }
    Check ($bob.Roster()[0].ai_stats -in @($first,$last)) 'Intermediate counters escaped coalescing'
    Check ($alice.AuthenticatedRelease($ids[1],$bob.Pin) -eq '-') 'INFO1 failed'
    Wait-State 'latest coalesced stats' { $bob.Roster()[0].ai_stats -ceq $last } 3
    # Negotiate event frames after an ordinary v2 exchange.
    $stamp=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $events="$stamp,0,1,AAAAAAAA,$stamp,$($stamp+600),42,$($stamp-300)"
    $alice.SetUsageState($events)
    $bob.SetUsageState("0,$stamp,0,AAAAAAAA,0,0,-1,0")
    $bob.SetAiStats($first)
    Wait-State 'trusted events and idle sample' {
        $sent=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $alice.SetClaudeState("53197668,2,47,$($stamp-300),$($stamp+3600),0,$sent,AAAAAAAA")
        $bob.SetClaudeState("53197668,1,-1,0,0,0,$sent,AAAAAAAA")
        $bob.UsageStates().Count -gt 0 -and $bob.UsageStates()[0] -ceq "AAAAAAAA,53197668,$events" -and
            $bob.ClaudeStates()[0].Contains(",47,$($stamp-300),") -and $alice.UsageStates().Count -gt 0
    } 36
    # A later event in the same wire second must survive an earlier ACK.
    Wait-State 'v4 negotiation' {
        $sent=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $alice.SetClaudeState("53197668,2,47,$($stamp-300),$($stamp+3600),0,$sent,AAAAAAAA")
        $bob.SetClaudeState("53197668,1,-1,0,0,0,$sent,AAAAAAAA")
        [bool]$bob.Roster()[0].stats_links_ms
    } 30
    $sent=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $new="53197668,2,42,$sent,$($stamp+3600),0,$sent,AAAAAAAA"
    $alice.SetClaudeState($new)
    $alice.SetAiStats("20261214,0,66,9876543212,70,42,42,$sent")
    Wait-State 'immediate Claude and token updates' {
        $bob.ClaudeStates()[0] -ceq "AAAAAAAA,$new" -and
        $bob.Roster()[0].ai_stats -ceq "20261214,0,66,9876543212,70,42,42,$sent"
    } 3
    $newEvents="$sent,0,1,AAAAAAAA,$sent,$($sent+600),39,$sent"
    $alice.SetUsageState($newEvents)
    Wait-State 'same-second Codex and Claude receipts' {
        $bob.UsageStates()[0] -ceq "AAAAAAAA,53197668,$newEvents"
    } 3
    Check ($alice.Roster()[0].stats_ack_ms -ge 0) 'No transport receipt'
    $before=$bob.Roster()[0].ai_stats
    $alice.SetAiStats("20261214,0,66,9876543212,70,42,42,$($sent+1)")
    Start-Sleep -Milliseconds 1300
    Check ($bob.Roster()[0].ai_stats -ceq $before) 'Timestamp-only update caused fan-out'
    $cap = $false
    while ($tap.Available) {
        $remote = [Net.IPEndPoint]::new([ipaddress]::Any,0)
        $packet = [Text.Encoding]::UTF8.GetString($tap.Receive([ref]$remote))
        Check ($packet -notmatch '12345678|987654321|17975988|AI_STATS[1234]|53197668,2,47|,42,') 'Usage leaked over UDP'
        if ($packet -match '\|STATS1\|') { $cap = $true }
    }
    Check $cap 'No capability captured'
    Check (!$bob.LastReceiveError) $bob.LastReceiveError
    $bob.Remove($ids[0])
    $bob.Trust($ids[0],$names[0],$alice.Pin)
    Check (!$bob.Roster()[0].ai_stats) 'Stats survived removal'
    Check ($bob.UsageStates().Count -eq 0) 'Usage state survived removal'
    Check ($bob.ClaudeStates().Count -eq 0) 'Claude state survived trust removal'
    'PASS: trusted stats, validation, throttle, UDP privacy, activity, INFO1 and removal'
} finally {
    foreach ($p in $peers) { $p.Dispose() }
    if ($tap) { $tap.Dispose() }
    foreach ($c in $certs) { $c.Dispose() }
    foreach ($k in $keys) { $k.Dispose() }
    $full = [IO.Path]::GetFullPath($base)
    if ([IO.Path]::GetDirectoryName($full) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -match '^lf-ai-[0-9a-f]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
