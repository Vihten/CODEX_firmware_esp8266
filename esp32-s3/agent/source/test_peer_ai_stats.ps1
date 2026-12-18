#requires -Version 5.1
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
    $alice.SetAiStats($first)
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
    Wait-State 'trusted stats' { $bob.Roster()[0].ai_stats -ceq $first } 22
    Check (!$alice.Roster()[0].ai_stats) 'Missing measurements became numbers'
    $alice.SetAiStats('-1,-1,-1,-1,-1,-1,-1,-1')
    $alice.SetAiStats($last)
    $alice.SetAiWorking($true)
    Wait-State 'activity while throttled' { $bob.Roster()[0].ai_working }
    Check ($bob.Roster()[0].ai_stats -ceq $first) 'Stats burst bypassed throttle'
    Check ($alice.AuthenticatedRelease($ids[1],$bob.Pin) -eq '-') 'INFO1 failed'
    Wait-State 'latest coalesced stats' { $bob.Roster()[0].ai_stats -ceq $last } 20
    $cap = $false
    while ($tap.Available) {
        $remote = [Net.IPEndPoint]::new([ipaddress]::Any,0)
        $packet = [Text.Encoding]::UTF8.GetString($tap.Receive([ref]$remote))
        Check ($packet -notmatch '12345678|987654321|17975988|AI_STATS1') 'Usage leaked over UDP'
        if ($packet -match '\|STATS1\|') { $cap = $true }
    }
    Check $cap 'No capability captured'
    Check (!$bob.LastReceiveError) $bob.LastReceiveError
    $bob.Remove($ids[0])
    $bob.Trust($ids[0],$names[0],$alice.Pin)
    Check (!$bob.Roster()[0].ai_stats) 'Stats survived removal'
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
