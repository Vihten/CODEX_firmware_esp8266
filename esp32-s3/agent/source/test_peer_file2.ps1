#requires -Version 5.1
param([switch]$VerifyOver4GiB)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'agent_chat_peer.ps1')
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
function Entry($path,$name,[bool]$directory=$false) {
    $length=if ($directory) { 0L } else { [IO.FileInfo]::new($path).Length }
    @{path=$path;name=$name;directory=$directory;size=$length}
}
function Send-Batch($uuid,$entries) {
    $json=ConvertTo-Json -InputObject @($entries) -Compress
    $a.StartFile2($bid,$uuid,$json,'fixture')
}
function Failure($task,$reason) {
    try { $null=$task.GetAwaiter().GetResult() } catch {
        $ex=$_.Exception.GetBaseException()
        Check ($ex.Data['ChatFileReason'] -ceq $reason) "Expected $reason, got $ex"
        return
    }
    throw "Expected $reason failure"
}
$root=Join-Path ([IO.Path]::GetTempPath()) ('lf-file2-'+[guid]::NewGuid().ToString('N'))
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
    # Exercise the original protocol even against a modern receiver.
    $a.EnableFile3=$false
    $a.Trust($bid,'Receiver',$b.Pin)
    $b.Trust($aid,'Sender',$a.Pin)
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while (!$a.Roster()[0].online) { Check ($clock.Elapsed.TotalSeconds -lt 15) 'Discovery timeout'; Start-Sleep -Milliseconds 50 }
    if ($VerifyOver4GiB) {
        $largePath=Join-Path $root 'src\large.bin'
        $largeSize=4GB+17L
        $stream=[IO.File]::Create($largePath)
        try {
            $stream.SetLength($largeSize)
            $stream.Position=4GB
            $stream.WriteByte(173)
        } finally { $stream.Dispose() }
        $largeId=[guid]::NewGuid().ToString()
        $sent=Send-Batch $largeId @((Entry $largePath 'large.bin'))
        Check ($sent.GetAwaiter().GetResult() -ceq $largeId) 'Over-4-GiB receipt missing'
        $received=Join-Path $folder 'large.bin'
        Check ((Get-Item -LiteralPath $received).Length -eq $largeSize) 'Over-4-GiB output truncated'
        Check ((Get-FileHash -LiteralPath $received).Hash -ceq (Get-FileHash -LiteralPath $largePath).Hash) 'Over-4-GiB digest mismatch'
        Write-Output "PASS FILE2 over 4 GiB: $largeSize bytes, SHA-256 matched"
    }
    $source=Join-Path $root 'src\source.bin'
    $f=[IO.File]::Create($source)
    try { $f.SetLength(103MB+17); $f.Position=103MB; $f.WriteByte(237) } finally { $f.Dispose() }
    $entry=Entry $source 'tree/data.bin'
    $entries=@($entry;(Entry "$root\src\empty" 'tree/empty' $true);(Entry "$root\src\empty" 'blank' $true))
    $uuid=[guid]::NewGuid().ToString()
    $task=Send-Batch $uuid $entries
    $clock.Restart()
    do {
        $row=@($b.File2Progress() | Where-Object { $_.id -eq $uuid -and $_.completed -ge 65536 })
        if ($row.Count) { break }
        if ($task.IsCompleted) { $null=$task.GetAwaiter().GetResult(); throw 'Missed cancellable upload' }
        Check ($clock.Elapsed.TotalSeconds -lt 30) 'Upload did not start'
        Start-Sleep -Milliseconds 1
    } while ($true)
    $a.CancelFile2($uuid,$bid)
    Failure $task 'cancelled'
    while ($b.File2Progress().Count) { Check ($clock.Elapsed.TotalSeconds -lt 35) 'Receiver did not release upload'; Start-Sleep -Milliseconds 10 }
    $stage=Join-Path $folder ".lf-$uuid\data\tree\data.bin"
    Check ((Get-Item -Force $stage).Length -gt 0) 'Resume prefix missing'
    Check (!(Test-Path "$folder\Transfer $uuid") -and !(Test-Path "$root\b\inbox\$uuid.json")) 'Partial batch visible'
    $sweep=$b.GetType().GetMethod('SweepStages',[Reflection.BindingFlags]'Instance,NonPublic')
    $lease="$root\b\file2-$uuid.lease"
    $null=$sweep.Invoke($b,[object[]](,$null))
    Check (Test-Path -LiteralPath $stage) 'Fresh resume prefix reclaimed'
    # Corrupt a durable prefix. The retry must detect the mismatch before appending.
    $f=[IO.File]::OpenWrite($stage)
    try { $f.WriteByte(99) } finally { $f.Dispose() }
    Failure (Send-Batch $uuid $entries) 'remote-integrity'
    Check ((Get-Item -Force $stage).Length -eq 0) 'Rejected prefix was not invalidated'
    $task=Send-Batch $uuid $entries
    $msg=[guid]::NewGuid().ToString()
    Check ($a.Send($bid,$msg,'during file transfer') -ceq $msg) 'Text receipt missing'
    Check ($task.GetAwaiter().GetResult() -ceq $uuid) 'Transfer receipt missing'
    $dest=Join-Path $folder "Transfer $uuid"
    Check ((Get-FileHash $source).Hash -eq (Get-FileHash "$dest\tree\data.bin").Hash) 'Published data mismatch'
    Check ((Test-Path "$dest\tree\empty" -PathType Container) -and (Test-Path "$dest\blank" -PathType Container)) 'Empty directory lost'
    $record=Get-Content "$root\b\inbox\$uuid.json" -Encoding UTF8 -Raw | ConvertFrom-Json
    Check ($record.attachments.Count -eq 2 -and $record.attachment.size -eq (103MB+17)) 'Root receipt mismatch'
    Check ((Send-Batch $uuid $entries).GetAwaiter().GetResult() -ceq $uuid) 'Receipt replay failed'
    $small=Join-Path $root 'src\small'
    [IO.File]::WriteAllText($small,'contents')
    [IO.File]::WriteAllText("$folder\report.txt",'existing')
    $uuid=[guid]::NewGuid().ToString()
    Check ((Send-Batch $uuid (Entry $small 'report.txt')).GetAwaiter().GetResult() -ceq $uuid) 'Single file failed'
    Check ([IO.File]::ReadAllText("$folder\report.txt") -ceq 'existing' -and [IO.File]::ReadAllText("$folder\report (1).txt") -ceq 'contents') 'Collision handling failed'
    foreach ($bad in 'CON.txt','tree/../report','bad.','bad ','other:stream','X\Y') {
        Failure (Send-Batch ([guid]::NewGuid().ToString()) (Entry $small $bad)) 'invalid-attachment'
    }
    Failure (Send-Batch ([guid]::NewGuid().ToString()) @((Entry $small 'Root/x');(Entry $small 'root/y'))) 'invalid-attachment'
    Check ($a.File2SendLimit -eq 12) 'Unexpected outgoing concurrency'
    # Exercise a stale journal with an unexpected junction. Only the peer-owned
    # regular files may be removed; the junction target must survive.
    $orphan=[guid]::NewGuid().ToString()
    $orphanStage="$folder\.lf-$orphan"
    [void][IO.Directory]::CreateDirectory("$orphanStage\data")
    [IO.File]::WriteAllText("$orphanStage\data\partial",'abandoned')
    [void][IO.Directory]::CreateDirectory("$root\outside")
    [IO.File]::WriteAllText("$root\outside\keep",'sentinel')
    $junction="$orphanStage\data\linked"
    [void](New-Item -ItemType Junction -Path $junction -Target "$root\outside")
    try {
        $lease="$root\b\file2-$orphan.lease"
        [IO.File]::WriteAllText($lease,(ConvertTo-Json @{folder=$folder;names=@('partial','linked/keep')} -Compress))
        [IO.File]::SetLastWriteTimeUtc($lease,[datetime]::UtcNow.AddDays(-2))
        $null=$sweep.Invoke($b,[object[]](,$null))
        Check (!(Test-Path $lease) -and !(Test-Path "$orphanStage\data\partial")) 'Stale slot or bytes retained'
        Check ([IO.File]::ReadAllText("$root\outside\keep") -ceq 'sentinel') 'Cleanup traversed junction'
    } finally { if ([IO.Directory]::Exists($junction)) { [IO.Directory]::Delete($junction) } }

    function Raw-Offer([long]$length,[scriptblock]$verify,[string]$rawId=[guid]::NewGuid().ToString()) {
        $client=[Net.Sockets.TcpClient]::new([Net.IPEndPoint]::new([ipaddress]'127.0.0.2',0))
        try {
            $client.Connect('127.0.0.3',$b.TcpPort)
            $cert=$senderCert
            $tls=[Net.Security.SslStream]::new($client.GetStream(),$false,{
                param($sender,$remote,$chain,$errors)
                $h=[Security.Cryptography.SHA256]::Create()
                try { [BitConverter]::ToString($h.ComputeHash($remote.GetRawCertData())).Replace('-','') -ceq $b.Pin }
                finally { $h.Dispose() }
            },{ return $cert })
            try {
                $certs=[Security.Cryptography.X509Certificates.X509CertificateCollection]::new()
                [void]$certs.Add($cert)
                $tls.AuthenticateAsClient('fixture',$certs,[Security.Authentication.SslProtocols]::Tls12,$false)
                $tls.ReadTimeout=40000
                $manifest=[Text.Encoding]::UTF8.GetBytes('[{"name":"raw","size":'+$length+',"directory":false}]')
                $frame=[Text.Encoding]::UTF8.GetBytes("LFPEER1|FILE2|$aid|$bid|$rawId|U2VuZGVy||"+$manifest.Length)
                $tls.WriteByte($frame.Length -shr 8)
                $tls.WriteByte($frame.Length -band 255)
                $tls.Write($frame,0,$frame.Length)
                $tls.Write($manifest,0,$manifest.Length)
                $read=$b.GetType().GetMethod('ReadFrame',[Reflection.BindingFlags]'Static,NonPublic')
                & $verify
            } finally { $tls.Dispose() }
        } finally { $client.Dispose() }
    }
    Raw-Offer ([long]::MaxValue) {
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq 'ERROR|remote-space') '64-bit free-space rejection'
    }
    # Leave the real receiver's lease and directory in the pre-state.json layout.
    $interrupted=[guid]::NewGuid().ToString()
    $initial="$folder\.lf-$interrupted"
    $initialLease="$root\b\file2-$interrupted.lease"
    Raw-Offer 0 {
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq 'READY') 'Missing initial READY'
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq 'OFFSET|0') 'Missing initial offset'
    } $interrupted
    function Wait-Release {
        $timer=[Diagnostics.Stopwatch]::StartNew()
        while ($b.File2Progress().Count) {
            Check ($timer.Elapsed.TotalSeconds -lt 5) 'Receiver did not release fixture'
            Start-Sleep -Milliseconds 10
        }
    }
    Wait-Release
    [IO.File]::Delete("$initial\data\raw")
    [IO.Directory]::Delete("$initial\data")
    [IO.File]::Delete("$initial\state.json")
    $conflict={
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq 'ERROR|remote-conflict') 'Unverified stage accepted'
        Check (![IO.File]::Exists("$initial\state.json")) 'Rejected offer initialized a journal'
    }
    Raw-Offer 1 $conflict $interrupted
    Wait-Release
    [IO.File]::WriteAllText("$initial\keep",'foreign')
    Raw-Offer 0 $conflict $interrupted
    Wait-Release
    Check ([IO.File]::ReadAllText("$initial\keep") -ceq 'foreign') 'Foreign data changed'
    [IO.File]::Delete("$initial\keep")
    [IO.Directory]::Move($initial,"$initial-saved")
    [void][IO.Directory]::CreateDirectory($initial)
    Raw-Offer 0 $conflict $interrupted
    Wait-Release
    [IO.Directory]::Delete($initial)
    [IO.Directory]::Move("$initial-saved",$initial)
    $savedLease=[IO.File]::ReadAllBytes($initialLease)
    [IO.File]::WriteAllText($initialLease,(ConvertTo-Json @{folder=$folder;names=@('raw')} -Compress))
    Raw-Offer 0 $conflict $interrupted
    Wait-Release
    [IO.File]::WriteAllBytes($initialLease,$savedLease)
    Raw-Offer (3GB+19) {
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq 'READY') 'Large file not accepted'
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq 'OFFSET|0') 'Large file offset'
        $lease="$root\b\file2-$rawId.lease"
        [IO.File]::SetLastWriteTimeUtc($lease,[datetime]::UtcNow.AddDays(-2))
        $null=$sweep.Invoke($b,[object[]](,$null))
        Check (Test-Path $lease) 'Active transfer reclaimed'
        $clock.Restart()
        try { $null=$tls.ReadByte() } catch [IO.IOException] { }
        Check ($clock.Elapsed.TotalSeconds -ge 27 -and $clock.Elapsed.TotalSeconds -lt 36) '30 second idle disconnect'
        Check (!(Test-Path "$root\b\inbox\$rawId.json") -and !(Test-Path "$folder\raw")) 'Idle transfer published'
    }
    Raw-Offer 0 {
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq 'READY') 'No READY for empty file'
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq 'OFFSET|0') 'No empty offset'
        # Make final staging cleanup fail without changing the published payload.
        $extra="$folder\.lf-$rawId\keep"
        [IO.File]::WriteAllText($extra,'fixture')
        $sha=[Text.Encoding]::ASCII.GetBytes('SHA|e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')
        $tls.WriteByte(0)
        $tls.WriteByte($sha.Length)
        $tls.Write($sha,0,$sha.Length)
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq 'STORED') 'No empty file storage'
        Check (($read.Invoke($null,@($tls)) -join '|') -ceq "ACK|$rawId") 'Cleanup hid successful publication'
        Check ([IO.File]::Exists("$root\b\inbox\$rawId.json") -and [IO.File]::Exists($extra)) 'Receipt or foreign file lost'
    } $interrupted
    'PASS FILE2 interrupted initialization, changed manifest, foreign content, replaced directory and unbound lease'
    'PASS FILE2 103 MiB, atomic trees, SHA, cancelled prefix integrity, concurrent text, receipts and collisions'
} finally {
    Stop-ChatPeerRuntime $a
    Stop-ChatPeerRuntime $b
    if ($senderCert) { $senderCert.Dispose() }
    if ($receiverCert) { $receiverCert.Dispose() }
    $full=[IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($full) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -match '^lf-file2-[a-f0-9]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
