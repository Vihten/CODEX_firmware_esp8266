#requires -Version 5.1
# Isolated FILE2 receiver, loopback TLS, transient certificates and a private Downloads tree.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'agent_chat_peer.ps1')
Initialize-ChatPeerWire

function Assert-Fixture($Condition,[string]$Message) {
    if (!$Condition) { throw $Message }
}
function Wait-Fixture([scriptblock]$Condition,[string]$Label) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    while (!(& $Condition)) {
        Assert-Fixture ($timer.Elapsed.TotalSeconds -lt 10) "Timed out waiting for $Label"
        Start-Sleep -Milliseconds 20
    }
}
function New-FixtureCertificate([string]$Name) {
    $key=[Security.Cryptography.RSA]::Create(2048)
    try {
        $request=[Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$Name",$key,
            [Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $cert=$request.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1),[DateTimeOffset]::Now.AddDays(1))
        try { [Security.Cryptography.X509Certificates.X509Certificate2]::new($cert.Export('Pfx')) }
        finally { $cert.Dispose() }
    } finally { $key.Dispose() }
}
function Get-FixturePin($Certificate) {
    $hash=[Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($hash.ComputeHash($Certificate.GetRawCertData())).Replace('-','') }
    finally { $hash.Dispose() }
}
function Assert-Frame([string]$Expected) {
    $actual=$read.Invoke($null,@($tls)) -join '|'
    Assert-Fixture ($actual -ceq $Expected) "Expected $Expected, received $actual"
}
function Invoke-FixtureOffer([string]$Id,[long]$Length,[scriptblock]$Exchange) {
    $client=[Net.Sockets.TcpClient]::new([Net.IPEndPoint]::new($senderAddress,0))
    try {
        $client.Connect($receiverAddress,$peer.TcpPort)
        $tls=[Net.Security.SslStream]::new($client.GetStream(),$false,{
            param($sender,$remote,$chain,$errors)
            return (Get-FixturePin $remote) -ceq $peer.Pin
        },{ return $senderCert })
        try {
            $tls.ReadTimeout=6000
            $tls.WriteTimeout=6000
            $certs=[Security.Cryptography.X509Certificates.X509CertificateCollection]::new()
            [void]$certs.Add($senderCert)
            $tls.AuthenticateAsClient('fixture',$certs,[Security.Authentication.SslProtocols]::Tls12,$false)
            $bytes=[Text.Encoding]::UTF8.GetBytes('[{"name":"photo.png","size":'+$Length+',"directory":false}]')
            $fields=[string[]]@('LFPEER1','FILE2','AAAAAAAA','BBBBBBBB',$Id,'U2VuZGVy','',"$($bytes.Length)")
            $null=$write.Invoke($null,@($tls,$fields))
            $tls.Write($bytes,0,$bytes.Length)
            & $Exchange
        } finally { $tls.Dispose() }
    } finally { $client.Close() }
    Wait-Fixture { !$peer.File2Progress().Count } 'receiver release'
}

$root=Join-Path ([IO.Path]::GetTempPath()) ('file2-stage-'+[guid]::NewGuid().ToString('N'))
$mailbox="$root\mailbox"
$folder="$root\downloads\Офісний чат"
$senderAddress=[ipaddress]'127.0.0.2'
$receiverAddress=[ipaddress]'127.0.0.3'
$senderCert=$receiverCert=$peer=$null
$wire=[CodexLan.PeerWireV1]
$static=[Reflection.BindingFlags]'Static,NonPublic'
$instance=[Reflection.BindingFlags]'Instance,NonPublic'
$read=$wire.GetMethod('ReadFrame',$static)
$write=$wire.GetMethod('Frame',$static)
$sweep=$wire.GetMethod('SweepStages',$instance)
try {
    foreach ($dir in 'inbox','seen','outbox') { [void][IO.Directory]::CreateDirectory("$mailbox\$dir") }
    $senderCert=New-FixtureCertificate Sender
    $receiverCert=New-FixtureCertificate Receiver
    $probe=[Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new($receiverAddress,0))
    try { $port=$probe.Client.LocalEndPoint.Port } finally { $probe.Close() }
    $peer=[CodexLan.PeerWireV1]::new($mailbox,'BBBBBBBB','Receiver',$receiverCert,$receiverAddress,
        $senderAddress,$port,0,[string[]]@(),"$root\downloads")
    $peer.Trust('AAAAAAAA','Sender',(Get-FixturePin $senderCert))

    # A real volume query and synthetic size exercise the headroom without filling the disk.
    $available=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($root)).AvailableFreeSpace
    $rejected=[guid]::NewGuid().ToString()
    Invoke-FixtureOffer $rejected ($available-32MB) { Assert-Frame 'ERROR|remote-space' }
    Assert-Fixture (![IO.Directory]::Exists("$folder\.lf-$rejected") -and
        ![IO.File]::Exists("$mailbox\file2-$rejected.lease")) 'Rejected offer leaked a stage or lease'
    $published="$mailbox\file2-$rejected.published"
    [IO.File]::WriteAllText($published,'{"manifest":"different"}')
    Invoke-FixtureOffer $rejected 4 { Assert-Frame 'ERROR|remote-conflict' }
    Assert-Fixture (![IO.Directory]::Exists("$folder\.lf-$rejected") -and [IO.File]::Exists($published)) 'Conflicting recovery initialized a new stage'
    'PASS headroom, rejection cleanup and conflicting publication'

    $uuid=[guid]::NewGuid().ToString()
    $stage="$folder\.lf-$uuid"
    $lease="$mailbox\file2-$uuid.lease"
    Invoke-FixtureOffer $uuid 4 { Assert-Frame 'READY'; Assert-Frame 'OFFSET|0' }
    [IO.File]::WriteAllText("$stage\data\photo.png",'ab')
    $reservations=$wire.GetField('reservations',$instance).GetValue($peer)
    $other=[object]::new()
    $reservations.Add($other,[long]::MaxValue)
    try { Invoke-FixtureOffer $uuid 4 { Assert-Frame 'ERROR|remote-space' } }
    finally { [void]$reservations.Remove($other) }
    Assert-Fixture ([IO.File]::ReadAllText("$stage\data\photo.png") -ceq 'ab' -and [IO.File]::Exists($lease)) 'Disk pressure discarded resume bytes'

    [IO.Directory]::Move($stage,"$stage-original")
    [void][IO.Directory]::CreateDirectory("$stage\data")
    [IO.File]::Copy("$stage-original\state.json","$stage\state.json")
    [IO.File]::WriteAllText("$stage\data\photo.png",'keep')
    Invoke-FixtureOffer $uuid 4 { Assert-Frame 'ERROR|remote-conflict' }
    [IO.File]::SetLastWriteTimeUtc($lease,[datetime]::UtcNow.AddDays(-2))
    $null=$sweep.Invoke($peer,[object[]](,$null))
    Assert-Fixture ([IO.File]::ReadAllText("$stage\data\photo.png") -ceq 'keep' -and
        [IO.File]::Exists("$stage\state.json") -and [IO.File]::Exists($lease)) 'Sweep touched a replacement directory'
    [IO.Directory]::Move($stage,"$stage-foreign")
    [IO.Directory]::Move("$stage-original",$stage)
    $null=$sweep.Invoke($peer,[object[]](,$null))
    Assert-Fixture (![IO.Directory]::Exists($stage) -and ![IO.File]::Exists($lease)) 'Original expired stage was not reclaimed'
    'PASS partial retry under disk pressure, replaced stage and matching sweep'

    # Block the actual cache I/O lock. A synchronous receiver would time out before ACK.
    $mediaGate=$wire.GetField('mediaGate',$static).GetValue($null)
    $worker=$wire.GetField('mediaWorker',$static)
    $imageId=[guid]::NewGuid().ToString()
    $image=[Text.Encoding]::ASCII.GetBytes('test')
    $hash=[Security.Cryptography.SHA256]::Create()
    try { $digest=[BitConverter]::ToString($hash.ComputeHash($image)).Replace('-','').ToLowerInvariant() }
    finally { $hash.Dispose() }
    $cached="$mailbox\received-media\$digest.png"
    [Threading.Monitor]::Enter($mediaGate)
    try {
        Invoke-FixtureOffer $imageId 4 {
            Assert-Frame 'READY'
            Assert-Frame 'OFFSET|0'
            $tls.Write($image,0,$image.Length)
            $null=$write.Invoke($null,@($tls,[string[]]@('SHA',$digest)))
            Assert-Frame 'STORED'
            Assert-Frame "ACK|$imageId"
        }
        Assert-Fixture ([IO.File]::Exists("$mailbox\inbox\$imageId.json") -and
            [IO.File]::Exists("$folder\photo.png") -and ![IO.File]::Exists($cached)) 'ACK preceded publication or waited for cache'
        Assert-Fixture (![IO.Directory]::Exists("$folder\.lf-$imageId") -and
            ![IO.File]::Exists("$mailbox\file2-$imageId.lease")) 'Delivered stage leaked'
        Invoke-FixtureOffer $imageId 4 { Assert-Frame "ACK|$imageId" }
        $queue=$wire.GetField('mediaQueue',$static).GetValue($null)
        $limit=$wire.GetField('MediaQueueLimit',$static).GetRawConstantValue()
        $item=[CodexLan.PeerWireV1+BatchRoot]::new()
        $item.name='photo.png'; $item.path="$folder\photo.png"; $item.size=4; $item.sha256=$digest
        $many=[CodexLan.PeerWireV1+BatchRoot[]](@($item)*($limit+10))
        $null=$wire.GetMethod('QueueReceivedMedia',$static).Invoke($null,@($mailbox,$many))
        Assert-Fixture ($queue.Count -le $limit -and $queue.Count -ge ($limit-1)) 'Background queue did not enforce its bound'
    } finally { [Threading.Monitor]::Exit($mediaGate) }
    Wait-Fixture { !$worker.GetValue($null) } 'background cache drain'
    Assert-Fixture ((Get-FileHash -LiteralPath $cached).Hash -ieq $digest) 'Missing or incorrect cached media'
    'PASS durable ACK and replay while cache blocked, bounded worker and verified cache'

    # Simulate a crash between the no-replace rename and the durable receipt.
    # Sweep must retain the publication, and replay must verify the existing file.
    $retry=[guid]::NewGuid().ToString()
    $pending="$folder\.lf-$retry"
    $marker="$mailbox\file2-$retry.published"
    Invoke-FixtureOffer $retry 4 { Assert-Frame 'READY'; Assert-Frame 'OFFSET|0' }
    $journal=[IO.File]::ReadAllText("$pending\state.json") | ConvertFrom-Json
    $journal.destination="$folder\photo (1).png"
    $journal.hashes=@($digest)
    [IO.File]::WriteAllBytes("$pending\data\photo.png",$image)
    [IO.File]::WriteAllText("$pending\state.json",(ConvertTo-Json -InputObject $journal -Compress))
    [IO.File]::Move("$pending\data\photo.png",$journal.destination)
    [IO.File]::SetLastWriteTimeUtc("$mailbox\file2-$retry.lease",[datetime]::UtcNow.AddDays(-2))
    $null=$sweep.Invoke($peer,[object[]](,$null))
    Assert-Fixture ([IO.File]::Exists($marker) -and ![IO.Directory]::Exists($pending)) 'Sweep lost pending publication'
    $reservations.Add($other,[long]::MaxValue)
    try { Invoke-FixtureOffer $retry 4 { Assert-Frame 'ERROR|remote-space' } }
    finally { [void]$reservations.Remove($other) }
    Assert-Fixture ([IO.File]::Exists($marker) -and ![IO.Directory]::Exists($pending) -and
        ![IO.File]::Exists("$mailbox\file2-$retry.lease")) 'Rejected publication recovery leaked a stage'
    Invoke-FixtureOffer $retry 4 {
        Assert-Frame 'READY'
        Assert-Frame 'OFFSET|4'
        $null=$write.Invoke($null,@($tls,[string[]]@('PREFIX',$digest)))
        Assert-Frame 'MATCH'
        $null=$write.Invoke($null,@($tls,[string[]]@('SHA',$digest)))
        Assert-Frame 'STORED'
        Assert-Frame "ACK|$retry"
    }
    Wait-Fixture { !$worker.GetValue($null) } 'recovered cache drain'
    $receipt=[IO.File]::ReadAllText("$mailbox\inbox\$retry.json") | ConvertFrom-Json
    Assert-Fixture ($receipt.attachment.path -ceq $journal.destination -and ![IO.File]::Exists($marker) -and
        ![IO.File]::Exists("$folder\photo (2).png")) 'Retry duplicated the published file'
    'PASS post-rename recovery, rejected recovery cleanup and duplicate-free replay'
} finally {
    if ($peer) { $peer.Dispose() }
    if ($senderCert) { $senderCert.Dispose() }
    if ($receiverCert) { $receiverCert.Dispose() }
    $full=[IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($full) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -cmatch '^file2-stage-[a-f0-9]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
