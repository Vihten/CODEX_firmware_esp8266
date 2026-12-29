#requires -Version 5.1
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'agent_chat_peer.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ui.ps1')
function Check($ok,[string]$message) { if (!$ok) { throw $message } }
# Schannel uses transient PFX keys. Never install or remove a user certificate.
function New-FixtureCertificate($name) {
    $key=[Security.Cryptography.RSA]::Create(2048)
    try {
        $req=[Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$name",$key,
            [Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $tmp=$req.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1),[DateTimeOffset]::Now.AddDays(1))
        try { [Security.Cryptography.X509Certificates.X509Certificate2]::new($tmp.Export('Pfx')) }
        finally { $tmp.Dispose() }
    } finally { $key.Dispose() }
}
$root=Join-Path ([IO.Path]::GetTempPath()) ('office-report-'+[guid]::NewGuid().ToString('N'))
$aid='AAAAAAAA'
$bid='BBBBBBBB'
$senderCert=$receiverCert=$null
$a=$null
$b=$null
try {
    foreach ($sub in 'a\inbox','a\seen','b\inbox','b\seen','downloads','src\empty') {
        [void][IO.Directory]::CreateDirectory((Join-Path $root $sub))
    }
    $downloads=Join-Path $root 'downloads'
    $folder=Join-Path $downloads 'Офісний чат'
    $reserve=[Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]'127.0.0.2',0))
    $port=$reserve.Client.LocalEndPoint.Port
    $reserve.Close()
    Initialize-ChatPeerWire
    $senderCert=New-FixtureCertificate Sender
    $receiverCert=New-FixtureCertificate Receiver
    $a=[CodexLan.PeerWireV1]::new("$root\a",$aid,'Sender',$senderCert,[ipaddress]'127.0.0.2',[ipaddress]'127.0.0.3',$port,0,[string[]]@(),"$root\a-downloads")
    $b=[CodexLan.PeerWireV1]::new("$root\b",$bid,'Receiver',$receiverCert,[ipaddress]'127.0.0.3',[ipaddress]'127.0.0.2',$port,0,[string[]]@(),$downloads)
    $a.Trust($bid,'Receiver',$b.Pin)
    $b.Trust($aid,'Sender',$a.Pin)
    $a.SetNetworkPolicy('211')
    $b.SetNetworkPolicy('423')
    $flags=[Reflection.BindingFlags]'Instance,NonPublic'
    $accept=$a.GetType().GetMethod('AcceptBeacon',$flags)
    $sign=$b.GetType().GetMethod('SignedBeacon',$flags)
    $src=[Net.IPEndPoint]::new([ipaddress]'127.0.0.3',$port)
    function Push-Report([byte[]]$packet) {
        $null=$accept.Invoke($a,[object[]]@($packet,$packet.Length,$src))
    }
    $packet=$sign.Invoke($b,@($false,'|NET1|423,0,1,0'))
    $a.Remove($bid)
    Push-Report $packet
    $a.Trust($bid,'Receiver',$b.Pin)
    Check (!$a.Roster()[0].network_report) 'Untrusted report persisted'
    Push-Report $packet
    Check ($a.Roster()[0].network_report -ceq '423,0,1,0') 'Missing signed one-way health'
    $bad=$sign.Invoke($b,@($false,'|NET1|211,2,1,2'))
    Push-Report $bad
    $bad=$sign.Invoke($b,@($false,'|NET1|211,0,1,0'))
    $bad[$bad.Length-8]=0
    Push-Report $bad
    Check ($a.Roster()[0].network_report -ceq '423,0,1,0') 'Accepted tampered or impossible report'
    Start-Sleep -Milliseconds 25
    $next=$sign.Invoke($b,@($false,'|NET1|211,1,1,1'))
    Push-Report $next
    Push-Report $packet
    Check ($a.Roster()[0].network_report -ceq '211,1,1,1') 'Accepted replay'
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Milliseconds 200
        $row=$a.Roster()[0]
        if ($clock.Elapsed.TotalSeconds -gt 32) { throw "Visibility exchange timeout: $($row.network_report), $($row.visible_peers), $($b.Roster()[0].visible_peers)" }
    } until ($row.network_report -ceq '423,1,1,1' -and $row.visible_peers -eq $aid -and $b.Roster()[0].visible_peers -eq $bid)
    $sample=@{checked_utc=[DateTimeOffset]::UtcNow.ToString('o');firewall=@{current_profiles='Private,Public';rules=@(
        @{action='Allow';udp4214=$true;tcp4215=$true;applies=$true},
        @{action='Block';tcp4215=$true;applies=$true},
        @{action='Block';udp4214=$true;applies=$false}
    )}}
    Check ((Get-ChatPolicyCode $sample) -ceq '613') 'Combined profiles / block precedence'
    $sample.checked_utc=[DateTimeOffset]::UtcNow.AddSeconds(-221).ToString('o')
    Check ((Get-ChatPolicyCode $sample) -ceq '000') 'Stale local policy'
    $ctx=@{Peer=$a;Client=$aid;Name='Sender';Bindings=@{};Online=@{}}
    $ctx.Bindings[$bid]=@{fingerprint=$b.Pin;name='Receiver'}
    $ctx.Online[$bid]=$true
    Publish-ChatDiagnostics "$root\a" $ctx -Force
    $report=Read-ChatDiagnosticFile "$root\a\diagnostics.json"
    $h=$report.peers[0].remote_health
    Check ($h.tcp -ceq 'block' -and $h.udp -ceq 'missing' -and $h.visible_ids[0] -ceq $aid -and $h.profiles[0] -eq 'Public') 'Report did not reach local diagnostics'
    $text=Format-SeatDiagnostics @{id=$bid;name='Receiver';pin=$b.Pin} $report $null
    Check ($text -like '*Бачить: ви*' -and $text -like '*TCP 4215 — є заборона*') 'Seat diagnostics text'
    $h.udp='allow'
    $h.tcp='allow'
    $text=Format-SeatDiagnostics @{id=$bid;name='Receiver';pin=$b.Pin} $report $null
    Check ($text -notlike '*правила чату не діють*' -and $text -notlike '*Перевірте дозвіл Windows*') 'False Public alarm'
    $h.tcp='missing'
    Check ((Format-RemoteChatHealth $report.peers[0] $report) -like '*10.0.0.0/24*') 'Missing Public repair hint'
    $net=@{adapters=@(@{name='vpn';physical=$false;ipv4=@('10.1.1.2/24')},@{name='eth';physical=$true;ipv4=@('10.0.0.12/24')})
        profiles=@(@{adapter='vpn';category='Private'},@{adapter='eth';category='Public'})}
    $scope=Get-ChatOfficeProfile $net 6
    Check ($scope.mask -eq 4 -and $scope.attached) 'Private VPN concealed Public office profile'
    $net.adapters[1].ipv4=@('192.168.0.12/24')
    Check (!(Get-ChatOfficeProfile $net 4).attached) 'Offsite network treated as office'
    $h.received_utc=[DateTimeOffset]::UtcNow.AddMinutes(-2).ToString('o')
    $text=Format-SeatDiagnostics @{id=$bid;name='Receiver';pin=$b.Pin} $report $null
    Check ($text -like '*застарів*' -and $text -notlike '*Бачить: ви*') 'Stale report visible'
    $a.Remove($bid)
    $a.Trust($bid,'Receiver',$b.Pin)
    Check (!$a.Roster()[0].visible_peers) 'View survived trust removal'
    'PASS NET1 signed one-way report, tampering, replay, pinned TLS views, expiry, policy, persisted diagnostics and Ukrainian text'
} finally {
    foreach ($peer in $a,$b) { if ($peer) { $peer.Dispose() } }
    foreach ($cert in $senderCert,$receiverCert) { if ($cert) { $cert.Dispose() } }
    $path=[IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($path) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($path) -match '^office-report-[a-f0-9]{32}$' -and [IO.Directory]::Exists($path)) {
        [IO.Directory]::Delete($path,$true)
    }
}
