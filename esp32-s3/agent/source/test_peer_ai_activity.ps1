#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_chat_peer.ps1)
Initialize-ChatPeerWire
$base = Join-Path ([IO.Path]::GetTempPath()) ('lf-ai-'+[guid]::NewGuid().ToString('N'))
$keys = @()
$certs = @()
$peers = @()
$addresses = '127.0.0.2','127.0.0.3','127.0.0.4'
$ids = 'AAAAAAAA','BBBBBBBB','CCCCCCCC'
$names = 'Alice','Bob','Carol'
function Check($ok,$label) { if (!$ok) { throw $label } }
function Wait-State($label,[scriptblock]$check,[int]$seconds=7) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (!(& $check)) {
        if ($timer.Elapsed.TotalSeconds -gt $seconds) { throw "Timed out: $label" }
        Start-Sleep -Milliseconds 50
    }
}
function Capture([string]$kind) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 7) {
        if (!$tap.Client.Poll(100000,[Net.Sockets.SelectMode]::SelectRead)) { continue }
        $remote = [Net.IPEndPoint]::new([ipaddress]::Any,0)
        $bytes = $tap.Receive([ref]$remote)
        $fields = [Text.Encoding]::UTF8.GetString($bytes).Split('|')
        if ($fields[1] -cne $ids[0]) { continue }
        if (($kind -eq 'legacy' -and $fields.Count -eq 7) -or
            ($fields.Count -eq 9 -and $fields[6] -ceq 'AI1' -and $fields[7] -ceq $kind)) {
            $payload = [Text.Encoding]::UTF8.GetBytes(($fields[0..($fields.Count-2)] -join '|'))
            Check ($keys[0].VerifyData($payload,[Convert]::FromBase64String($fields[-1]),
                [Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)) 'Invalid captured signature'
            return ,$bytes
        }
    }
    throw "Missing $kind datagram"
}
function Replay([byte[]]$bytes,[int]$receiver=1) {
    $dest = [Net.IPEndPoint]::new([ipaddress]$addresses[$receiver],$port)
    [void]$tap.Send($bytes,$bytes.Length,$dest)
}
# Sign real discovery packets using the fixture peer's clock, independently of the OS clock.
function Send-ClockPacket($sender,$receiver,[long]$stamp,[string]$activity) {
    $fields = @('LFPEER1',$ids[$sender],[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($names[$sender])),
        '1234',"+$stamp",[Convert]::ToBase64String($certs[$sender].RawData))
    if ($activity) { $fields += 'AI1',$activity }
    $body = [Text.Encoding]::UTF8.GetBytes(($fields -join '|'))
    $sig = $keys[$sender].SignData($body,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    Replay ([Text.Encoding]::UTF8.GetBytes((($fields + [Convert]::ToBase64String($sig)) -join '|'))) $receiver
}
function PeerWorking($receiver,$sender) {
    ($peers[$receiver].Roster() | Where-Object id -ceq $ids[$sender]).ai_working
}
try {
    $tap = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]'127.0.0.5',0))
    $port = $tap.Client.LocalEndPoint.Port
    foreach ($i in 0..2) {
        $key = [Security.Cryptography.RSA]::Create(2048)
        $keys += $key
        $req = [Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$($names[$i])",$key,
            [Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $certs += $req.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1),[DateTimeOffset]::Now.AddDays(1))
        $dir = Join-Path $base $ids[$i]
        foreach ($sub in 'inbox','seen') { [void][IO.Directory]::CreateDirectory((Join-Path $dir $sub)) }
        $peers += [CodexLan.PeerWireV1]::new($dir,$ids[$i],$names[$i],$certs[$i],[ipaddress]$addresses[$i],
            [ipaddress]'127.0.0.5',$port,0,[string[]]@())
    }
    $alice,$bob,$carol = $peers
    $legacy = Capture legacy
    Replay $legacy
    Replay $legacy 2
    Wait-State 'legacy presence accepted as candidate' { @($bob.Candidates() | Where-Object id -ceq $ids[0]).Count -eq 1 }
    foreach ($i in 1,2) {
        $alice.Trust($ids[$i],$names[$i],$peers[$i].Pin)
        $alice.RestoreRoute($ids[$i],$peers[$i].Pin,$addresses[$i])
    }
    $alice.Trust('DDDDDDDD','Monitor',('D'*64))
    $alice.RestoreRoute('DDDDDDDD',('D'*64),'127.0.0.5')
    $bob.Trust($ids[0],$names[0],$alice.Pin)
    $alice.SetAiWorking($true)
    $active = Capture ACTIVE
    Wait-State 'active on trusted receiver' { $bob.Roster()[0].ai_working }
    $carol.Trust($ids[0],$names[0],$alice.Pin)
    Check (!$carol.Roster()[0].ai_working) 'Untrusted activity survived enrollment'
    Wait-State 'periodic renewal reaches second receiver' { $carol.Roster()[0].ai_working }
    $alice.SetAiWorking($false)
    $idle = Capture IDLE
    Wait-State 'idle at both trusted receivers' { !$bob.Roster()[0].ai_working -and !$carol.Roster()[0].ai_working }
    Replay $active
    Start-Sleep -Milliseconds 400
    Check (!$bob.Roster()[0].ai_working) 'Reordered active overrode newer idle'
    $forged = [Text.Encoding]::UTF8.GetString($idle).Split('|')
    $forged[4] = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds().ToString()
    $forged[7] = 'ACTIVE'
    Replay ([Text.Encoding]::UTF8.GetBytes(($forged -join '|')))
    Wait-State 'tampered activity rejected' { @($bob.Observations() | Where-Object reason -ceq 'bad-signature').Count -gt 0 }
    Check (!$bob.Roster()[0].ai_working) 'Forged activity accepted'
    $alice.SetAiWorking($true)
    $latest = Capture ACTIVE
    Wait-State 'active before sender disappears' { $bob.Roster()[0].ai_working -and $carol.Roster()[0].ai_working }
    $alice.Dispose()
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    while ($deadline.Elapsed.TotalSeconds -lt 13) {
        Replay $latest
        Start-Sleep -Milliseconds 200
    }
    Check (!$bob.Roster()[0].ai_working -and !$carol.Roster()[0].ai_working) 'Missing expiry or duplicate extended lease'
    $bob.Remove($ids[0])
    $bob.Trust($ids[0],$names[0],$alice.Pin)
    Replay $latest
    Start-Sleep -Milliseconds 400
    Check (!$bob.Roster()[0].ai_working) 'Expired packet accepted by fresh binding'
    # Each receiver sees a different remote clock. Both share the existing
    # five-minute discovery envelope, but age their activity in local elapsed time.
    $clockStart = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $drift = @(0,-30000,30000)
    foreach ($sender in 1,2) {
        $receiver = 3-$sender
        $peers[$receiver].Trust($ids[$sender],$names[$sender],$peers[$sender].Pin)
        $stamp = $clockStart+$drift[$sender]
        Send-ClockPacket $sender $receiver $stamp
        Send-ClockPacket $sender $receiver ($stamp+1) ACTIVE
        Wait-State "active at clock offset $($drift[$sender])" { PeerWorking $receiver $sender }
        Send-ClockPacket $sender $receiver ($stamp+5) IDLE
        Wait-State 'newer idle' { !(PeerWorking $receiver $sender) }
        # Previously unseen packets in increasing order, both older than the idle watermark.
        Send-ClockPacket $sender $receiver ($stamp+2) ACTIVE
        Send-ClockPacket $sender $receiver ($stamp+3) ACTIVE
        Send-ClockPacket $sender $receiver ($stamp+5) ACTIVE
        Start-Sleep -Milliseconds 300
        Check (!(PeerWorking $receiver $sender)) 'Ordered or equal-stamp replay replaced idle'
        Send-ClockPacket $sender $receiver ($stamp+6) ACTIVE
        Wait-State 'fresh activity after rejected replays' { PeerWorking $receiver $sender }
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 12.5) {
        foreach ($sender in 1,2) { Send-ClockPacket $sender (3-$sender) ($clockStart+$drift[$sender]+6) ACTIVE }
        Start-Sleep -Milliseconds 250
    }
    foreach ($sender in 1,2) {
        $receiver = 3-$sender
        Check (!(PeerWorking $receiver $sender)) 'Duplicate renewed drifted activity'
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()+$drift[$sender]
        Send-ClockPacket $sender $receiver ($clockStart+$drift[$sender]+7)
        # These unseen stamps clear the watermark but their signed lifetime is over.
        Send-ClockPacket $sender $receiver ($clockStart+$drift[$sender]+7) ACTIVE
        Send-ClockPacket $sender $receiver ($clockStart+$drift[$sender]+8) ACTIVE
        Start-Sleep -Milliseconds 300
        Check (!(PeerWorking $receiver $sender)) 'Delayed ordered replay revived expired activity'
        Send-ClockPacket $sender $receiver $now
        Send-ClockPacket $sender $receiver ($now+1) ACTIVE
        Wait-State 'renewal after expiry' { PeerWorking $receiver $sender }
    }
    'PASS: clock offsets -30s and +30s, local monotonic expiry, duplicate and ordered replay rejection.'
    'PASS: signed legacy presence, two trusted recipients, active and idle, late enrollment, tampering, replay and expiry over loopback UDP.'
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
