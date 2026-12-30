#requires -Version 5.1
# Two pinned loopback peers, transient keys and a disposable mailbox only.
param([switch]$Benchmark,[switch]$LargeManifest)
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
    $a.Trust($bid,'Receiver',$b.Pin)
    $b.Trust($aid,'Sender',$a.Pin)
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while (!$a.Roster()[0].online -or !$b.Roster()[0].online) { Check ($clock.Elapsed.TotalSeconds -lt 15) 'Discovery timeout'; Start-Sleep -Milliseconds 50 }
    while(!$a.Roster()[0].file3_capable) { Check ($clock.Elapsed.TotalSeconds -lt 25) 'FILE3 timeout'; Start-Sleep -Milliseconds 50 }
    $source="$root\src\original.bin"
    [byte[]]$random=New-Object byte[] (15MB+11)
    ([Random]::new(71)).NextBytes($random)
    [IO.File]::WriteAllBytes($source,$random)
    $packPath="$root\src\small.txt"
    [IO.File]::WriteAllText($packPath,('Пакет' * 600))
    $item=@((Entry $packPath 'resume/small.txt'),(Entry $source 'resume/original.bin'))
    $id=[guid]::NewGuid().ToString()
    [IO.File]::WriteAllText("$root\b\airdrop-dnd",'1')
    Failure (Send-Batch $id $item) 'remote-dnd'
    Check (![IO.File]::Exists("$root\b\file2-$id.lease")) 'DND held a lease'
    Remove-Item -LiteralPath "$root\b\airdrop-dnd"
    [IO.File]::WriteAllText("$root\a\airdrop-speed.txt",'4')
    $clock.Restart()
    $task=Send-Batch $id $item
    $stage="$folder\.lf-$id\data\resume\original.bin"
    do {
        Start-Sleep -Milliseconds 10
        if ($task.IsCompleted) { $null=$task.GetAwaiter().GetResult(); throw 'No resumable upload' }
        Check ($clock.Elapsed.TotalSeconds -lt 30) 'Upload timed out'
    } until (@($a.File2Progress() | Where-Object completed -gt 9MB).Count)
    Check ($clock.Elapsed.TotalSeconds -ge 1.9) 'Rate limiter ignored'
    $a.CancelFile2($id,$bid)
    Failure $task 'cancelled'
    while ($b.File2Progress().Count) { Check ($clock.Elapsed.TotalSeconds -lt 35) 'Cancel timed out'; Start-Sleep -Milliseconds 15 }
    Check ((Get-Item -Force -LiteralPath $stage).Length -ge 8MB) 'No checkpoint'
    Check (![IO.File]::Exists("$folder\resume\original.bin")) 'Exposed partial'
    $sentinel=[DateTime]::UtcNow.Date.AddDays(-1)
    [IO.File]::SetLastWriteTimeUtc("$folder\.lf-$id\data\resume\small.txt",$sentinel)
    # Damage only one of two retained blocks, then resume with the same UUID.
    $file=[IO.File]::OpenWrite($stage)
    try { $file.WriteByte($random[0] -bxor 255) } finally { $file.Dispose() }
    Remove-Item -LiteralPath "$root\a\airdrop-speed.txt"
    Start-Sleep -Milliseconds 600
    $task=Send-Batch $id $item
    $textId=[guid]::NewGuid().ToString()
    Check ($a.Send($bid,$textId,'fixture') -ceq $textId) 'Text blocked by transfer'
    Check ($task.GetAwaiter().GetResult() -ceq $id) 'Resume'
    Check ((Get-FileHash $source).Hash -eq (Get-FileHash "$folder\resume\original.bin").Hash) 'Published bytes differ'
    Check ((Send-Batch $id $item).GetAwaiter().GetResult() -ceq $id) 'Lost receipt retry'
    Check (![IO.Directory]::Exists("$folder\resume (1)")) 'Duplicate after retry'
    Check ([IO.File]::GetLastWriteTimeUtc("$folder\resume\small.txt") -eq $sentinel) 'Verified pack was rewritten'
    Check ($a.Roster()[0].transfer_status -ceq 'ready') 'Missing authenticated TCP readiness'
    $txt="$root\src\text.txt"
    [IO.File]::WriteAllText($txt,('тест' * 600000))
    $tiny="$root\src\tiny.md"
    [IO.File]::WriteAllText($tiny,('Абетка' * 180))
    $zero="$root\src\zero"
    [IO.File]::WriteAllBytes($zero,[byte[]]@())
    $entries=@((Entry $tiny 'mix/readme.md'),(Entry $zero 'mix/empty.txt'),
        (Entry $txt 'mix/test.txt'),(Entry "$root\src\empty" 'mix/blank' $true),(Entry $tiny 'mix/last.md'))
    $id=[guid]::NewGuid().ToString()
    Check ((Send-Batch $id $entries).GetAwaiter().GetResult() -ceq $id) 'Mixed file set'
    foreach($e in $entries) {
        Check (Test-Path -LiteralPath "$folder/$($e.name)") 'Missing entry'
        if(!$e.directory) { Check ((Get-FileHash $e.path).Hash -eq (Get-FileHash "$folder/$($e.name)").Hash) 'Wrong file SHA' }
    }
    'PASS FILE3 readiness, DND, throttling, cancel/resume, block repair, retained pack, concurrent text, replay, compressed mixed tree and SHA-256'
    # A redirected Windows Desktop must work end-to-end, even if its
    # junction is changed after selection. No other junctions are trusted.
    & {
        . (Join-Path $PSScriptRoot agent_update.ps1)
        . (Join-Path $PSScriptRoot agent_chat_ipc.ps1)
        $box="$root\a"
        $desk="$root\Desktop"
        $physical="$root\physical"
        $other="$root\Other"
        function Get-ChatDesktopDirectory { $desk }
        [void][IO.Directory]::CreateDirectory("$box\attempts")
        [void][IO.Directory]::CreateDirectory("$physical\Плани\empty")
        [void][IO.Directory]::CreateDirectory("$physical\Плани\підпапка")
        [void][IO.Directory]::CreateDirectory("$other\Плани")
        [IO.File]::WriteAllText("$physical\Плани\підпапка\plan.txt","first")
        [IO.File]::WriteAllText("$other\Плани\omit.txt","other")
        $id=[guid]::NewGuid().ToString()
        $selection=@{Path="$desk\Плани";Name='Плани';Kind='folder'}
        try {
            $null=New-Item -ItemType Junction -Path $desk -Target $physical
            $refs=@(New-ChatSourceReferences $box @($selection))
            Check ($refs.Count -eq 1 -and $refs[0].Path -ieq "$physical\Плани") 'Desktop path not pinned'
            $dup=$false
            try { $null=New-ChatSourceReferences $box @($selection,@{Path="$physical\Плани";Name='copy';Kind='folder'}) }
            catch { $dup=$true }
            Check $dup 'Duplicate physical source queued'
            [IO.Directory]::Delete($desk)
            $null=New-Item -ItemType Junction -Path $desk -Target $other
            Write-ChatSourceManifest $box @{id=$id;sources=$refs} 'fixture'
            $payload=(Read-ChatObject "$box\attempts\$id.manifest").manifest
            $sent=$a.StartFile2($bid,$id,$payload,'').GetAwaiter().GetResult()
            Check ($sent -ceq $id -and [IO.Directory]::Exists("$folder\Плани\empty") -and
                [IO.File]::ReadAllText("$folder\Плани\підпапка\plan.txt") -ceq 'first' -and
                ![IO.File]::Exists("$folder\Плани\omit.txt")) 'Redirected folder copy differs'
            $link="$physical\Плани\link"
            $null=New-Item -ItemType Junction -Path $link -Target $other
            try {
                $id=[guid]::NewGuid().ToString()
                $refs=@(New-ChatSourceReferences $box @(@{Path="$physical\Плани";Name='Плани';Kind='folder'}))
                $rejected=$false
                try { Write-ChatSourceManifest $box @{id=$id;sources=$refs} 'fixture' }
                catch { $rejected=$_.Exception.GetBaseException().Message -ceq 'unsafe-path' }
                Check ($rejected -and ![IO.File]::Exists("$box\attempts\$id.manifest")) 'Nested link entered manifest'
                $rejected=$false
                try { $null=New-ChatSourceReferences $box @(@{Path=$link;Name='link';Kind='folder'}) }
                catch { $rejected=$_.Exception.GetBaseException().Message -like 'Виберіть оригінал*' }
                Check $rejected 'Selected link accepted or raw Windows error shown'
            } finally { [IO.Directory]::Delete($link) }
            [IO.Directory]::Delete($desk)
            $null=New-Item -ItemType Junction -Path $desk -Target $box
            $rejected=$false
            try { $null=New-ChatSourceReferences $box @(@{Path="$desk\inbox";Name='inbox';Kind='folder'}) }
            catch { $rejected=$_.Exception.GetBaseException().Message -like 'Не можна додати дані*' }
            Check $rejected 'Desktop alias exposed mailbox'
        } finally { if ([IO.Directory]::Exists($desk)) {[IO.Directory]::Delete($desk)} }
        $policy=[CodexLan.PeerWireV1].GetMethod('LocalCloud',[Reflection.BindingFlags]'Static,NonPublic')
        foreach ($tag in '9000001A','9000F01A','A0000003','A000000C','80000017') {
            $value=[Convert]::ToUInt32($tag,16)
            Check ($policy.Invoke($null,@($value,[uint32]0x400)) -eq $tag.StartsWith('9')) "Unexpected cloud tag policy $tag"
            Check (!$policy.Invoke($null,@($value,[uint32]0x401400))) 'Online-only file accepted'
        }
        $cloud=[Convert]::ToUInt32('9000001A',16)
        Check (!$policy.Invoke($null,@($cloud,[uint32]0x40410))) 'Directory requiring recall on open accepted'
        Check ($policy.Invoke($null,@($cloud,[uint32]0x400410))) 'Hydrated folder with unloaded children rejected'
        'PASS AirDrop redirected Desktop, real folder transfer, empty directory, retargeting, link boundaries, cloud tag policy'
    }
    if($LargeManifest) {
        $id=[guid]::NewGuid().ToString()
        $files=@(foreach($i in 0..4096){Entry $tiny "paged/$i.txt"})
        $a.EnableFile3=$false
        Failure (Send-Batch $id $files) 'legacy-manifest'
        $a.EnableFile3=$true
        # A cold peer can also negotiate over the authenticated TCP channel.
        $bindings=$a.GetType().GetField('trust',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($a)
        $bindings[$bid].DropAt=-1
        Check ((Send-Batch $id $files).GetAwaiter().GetResult() -ceq $id) 'Paged manifest failed'
        Check (([IO.Directory]::GetFiles("$folder\paged")).Count -eq 4097) 'Manifest truncated'
        Check ((Get-FileHash "$folder\paged\4096.txt").Hash -eq (Get-FileHash $tiny).Hash) 'Last page damaged'
        'PASS 4097 files, old protocol refusal, multi-page manifest, last file SHA'
    }
    if($Benchmark) {
        # Same payload, alternating order, elapsed from StartFile2 until the durable receipt.
        $raw=New-Object byte[] (4MB)
        ([Random]::new(77)).NextBytes($raw)
        foreach($count in 1,128,1024) {
            $length=[int]($raw.Length/$count)
            $chunk=New-Object byte[] $length
            $entries=@(foreach($n in 0..($count-1)) {
                $path=Join-Path $root "src\part$n.bin"
                [Array]::Copy($raw,$n*$length,$chunk,0,$length)
                [IO.File]::WriteAllBytes($path,$chunk)
                if($count -eq 1){Entry $path 'bulk.bin'}else{Entry $path "folder/part$n.bin"}
            })
            $json=ConvertTo-Json -InputObject @($entries) -Compress
            $samples=@{FILE2=@();FILE3=@()}
            foreach($round in 1..3) {
                $modes=if($round % 2){'FILE2','FILE3'}else{'FILE3','FILE2'}
                foreach($mode in $modes) {
                    $uuid=[guid]::NewGuid().ToString()
                    $a.EnableFile3=$mode -eq 'FILE3'
                    Check ($a.Roster()[0].file3_capable -eq $a.EnableFile3) 'Capability lease expired'
                    $clock.Restart()
                    $receipt=$a.StartFile2($bid,$uuid,$json,'bench').GetAwaiter().GetResult()
                    $clock.Stop()
                    Check ($receipt -ceq $uuid -and [IO.File]::Exists("$root\b\inbox\$uuid.json")) 'Receipt'
                    $samples[$mode]+=$clock.ElapsedMilliseconds
                }
            }
            foreach($mode in 'FILE2','FILE3') {
                $times=$samples[$mode]
                "$mode n=$count bytes=4194304 samples_ms=$($times -join ',') median_ms=$(($times|Sort-Object)[1])"
            }
        }
    }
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
