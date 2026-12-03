#requires -Version 5.1
param([string]$LegacyPeerSource)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_chat_peer.ps1')
function Check($ok,$message) { if (-not $ok) { throw $message } }
function Reject([scriptblock]$action,$label) {
    try { $null = & $action } catch { return }
    throw "Expected rejection for $label"
}
function Expect-FileReason([scriptblock]$action,[string]$expected) {
    try { $null = & $action } catch {
        $errorRecord = $_.Exception
        Check (-not $errorRecord.ToString().Contains($root)) 'Attachment failure disclosed a local path'
        while ($errorRecord -and -not $errorRecord.Data['ChatFileReason']) { $errorRecord = $errorRecord.InnerException }
        Check ($errorRecord -and $errorRecord.Data['ChatFileReason'] -ceq $expected) "Wrong attachment error, expected $expected"
        $row = $a.SendErrors() | Where-Object id -ceq $bid
        Check ($row.reason -ceq $expected -and $row.detail -ceq $expected) 'Sender diagnostic mismatch'
        return
    }
    throw "Expected attachment error $expected"
}
function New-FixtureId {
    do {
        $id = [guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant()
    } while (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id")
    $id
}
function Send-File($uuid,$leaf,$digest=$sha,$length=$size,$caption='fixture caption') {
    Send-ChatPeerAttachment $a $bid $uuid $source $leaf $length $digest $caption
}
function Invoke-InterruptedUpload($uuid,$leaf,[bool]$blockInbox,[long]$offeredSize=$size,[switch]$WaitForIdle) {
    $client = [Net.Sockets.TcpClient]::new([Net.IPEndPoint]::new([ipaddress]'127.0.0.2',0))
    try {
        $client.Connect('127.0.0.3',$b.TcpPort)
        $cert = Get-ChatPeerCertificate $aid
        $tls = [Net.Security.SslStream]::new($client.GetStream(),$false,{
            param($sender,$remote,$chain,$errors)
            $hash=[Security.Cryptography.SHA256]::Create()
            try { return [BitConverter]::ToString($hash.ComputeHash($remote.GetRawCertData())).Replace('-','') -ceq $b.Pin }
            finally { $hash.Dispose() }
        },{ return $cert })
        try {
            $certs=[Security.Cryptography.X509Certificates.X509CertificateCollection]::new()
            [void]$certs.Add($cert)
            $tls.AuthenticateAsClient('fixture',$certs,
                [Security.Authentication.SslProtocols]::Tls12,$false)
            $fields='LFPEER1','FILE1',$aid,$bid,$uuid,'U2VuZGVy','',([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($leaf))),$offeredSize,$sha
            $header=[Text.Encoding]::UTF8.GetBytes(($fields -join '|'))
            $tls.WriteByte($header.Length -shr 8)
            $tls.WriteByte($header.Length -band 255)
            $tls.Write($header,0,$header.Length)
            $reader=[IO.BinaryReader]::new($tls)
            $n=256*$reader.ReadByte()+$reader.ReadByte()
            $reply=[Text.Encoding]::UTF8.GetString($reader.ReadBytes($n))
            if ($offeredSize -eq [long]::MaxValue) {
                Check ($reply -ceq "LFPEER1|FILE1_ERROR|$bid|$aid|$uuid|remote-space") 'Missing 64-bit disk space rejection'
                return
            }
            Check ($reply -ceq "LFPEER1|FILE1_READY|$bid|$aid|$uuid") 'Missing READY'
            if ($blockInbox) {
                # Make inbox publication fail after the receiver has promised READY.
                $inboxEntry = Join-Path $inbox "$uuid.json"
                [void][IO.Directory]::CreateDirectory($inboxEntry)
                try {
                    $tls.Write($data,0,$size)
                    $n=256*$reader.ReadByte()+$reader.ReadByte()
                    $errorFrame=[Text.Encoding]::UTF8.GetString($reader.ReadBytes($n))
                    Check ($errorFrame -ceq "LFPEER1|FILE1_ERROR|$bid|$aid|$uuid|remote-save-io") 'Incorrect post-READY error frame'
                } finally { [IO.Directory]::Delete($inboxEntry) }
                return
            }
            if ($WaitForIdle) {
                $tls.ReadTimeout=45000
                Start-Sleep -Seconds 8
                $tls.Write($data,0,12345)
                $idleClock=[Diagnostics.Stopwatch]::StartNew()
                try { Check ($tls.ReadByte() -eq -1) 'Unexpected reply to stalled upload' } catch [IO.IOException] { }
                Check ($idleClock.Elapsed.TotalSeconds -ge 27 -and $idleClock.Elapsed.TotalSeconds -lt 40) 'Idle deadline did not restart after data'
            } else { $tls.Write($data,0,12345) }
            Check (-not [IO.File]::Exists("$downloads\report.bin")) 'Partial file visible at final name'
            Check (-not [IO.File]::Exists("$inbox\$uuid.json")) 'Premature inbox publication'
        } finally { $tls.Dispose() }
    } finally { $client.Close() }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('lf-file-' + [guid]::NewGuid().ToString('N'))
$aid = New-FixtureId
$bid = New-FixtureId
$baseDownloads = Join-Path $root 'b-downloads'
$downloads = Join-Path $baseDownloads 'Офісний чат'
$redirect = Join-Path $root 'redirected Downloads'
$inbox = Join-Path $root 'b\inbox'
$seen = Join-Path $root 'b\seen'
$a=$null
$b=$null
try {
    foreach ($sub in 'a\inbox','a\seen','b\inbox','b\seen','b-downloads') {
        [void][IO.Directory]::CreateDirectory((Join-Path $root $sub))
    }
    $reserve = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]'127.0.0.2',0))
    $port = $reserve.Client.LocalEndPoint.Port
    $reserve.Close()
    $a = Start-ChatPeerRuntime "$root\a" $aid 'Sender' '127.0.0.2' '127.0.0.3' $port 0 -DownloadsDirectory "$root\a-downloads"
    if ($LegacyPeerSource) {
        $legacyJob=Start-Job -ArgumentList (Resolve-Path $LegacyPeerSource).Path,$root,$bid,$port,$aid,$a.Pin -ScriptBlock {
            param($scriptPath,$base,$peerId,$udpPort,$senderId,$senderPin)
            $ErrorActionPreference='Stop'
            . $scriptPath
            $runtime=Start-ChatPeerRuntime "$base\b" $peerId 'Receiver' '127.0.0.3' '127.0.0.2' $udpPort 0 -DownloadsDirectory "$base\b-downloads"
            try {
                [IO.File]::WriteAllText("$base\legacy-pin",$runtime.Pin)
                while (!(Test-Path "$base\trust-sender")) { Start-Sleep -Milliseconds 50 }
                $runtime.Trust($senderId,'Sender',$senderPin)
                [IO.File]::WriteAllText("$base\trusted",'')
                while (!(Test-Path "$base\stop-legacy")) { Start-Sleep -Milliseconds 100 }
            } finally { $runtime.Dispose() }
        }
        function Wait-Legacy($path) {
            $watch=[Diagnostics.Stopwatch]::StartNew()
            while (!(Test-Path $path)) {
                if ($legacyJob.State -ne 'Running') { Receive-Job $legacyJob; throw 'Archived receiver exited' }
                Check ($watch.Elapsed.TotalSeconds -lt 20) 'Archived receiver startup timed out'
                Start-Sleep -Milliseconds 50
            }
        }
        Wait-Legacy "$root\legacy-pin"
        $receiverPin=[IO.File]::ReadAllText("$root\legacy-pin")
    } else {
        $b = Start-ChatPeerRuntime "$root\b" $bid 'Receiver' '127.0.0.3' '127.0.0.2' $port 0 -DownloadsDirectory ($redirect + [IO.Path]::DirectorySeparatorChar)
        $receiverPin=$b.Pin
    }
    $a.Trust($bid,'Receiver',$receiverPin)
    $source = Join-Path $root 'staged.bin'
    $data = New-Object byte[] (2MB+73)
    [Random]::new(42).NextBytes($data)
    [IO.File]::WriteAllBytes($source,$data)
    $size = $data.Length
    $sha = (Get-FileHash -LiteralPath $source).Hash.ToLowerInvariant()
    $uuid = [guid]::NewGuid().ToString()
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not $a.Roster()[0].online) {
        Check ($clock.Elapsed.TotalSeconds -lt 12) 'Discovery timed out'
        Start-Sleep -Milliseconds 100
    }
    Reject { Send-File $uuid 'report.bin' } 'one-sided trust'
    if ($LegacyPeerSource) {
        [IO.File]::WriteAllText("$root\trust-sender",'')
        Wait-Legacy "$root\trusted"
        Check ((Send-File $uuid 'small.bin') -ceq $uuid) 'Legacy receiver failed on compatible file'
        $file=[IO.File]::OpenWrite($source)
        try { $file.SetLength(100MB+1) } finally { $file.Dispose() }
        $size=(Get-Item $source).Length
        $sha=(Get-FileHash -LiteralPath $source).Hash.ToLowerInvariant()
        $largeId=[guid]::NewGuid().ToString()
        Expect-FileReason { Send-File $largeId 'large.bin' } 'peer-update-required'
        $json=ConvertTo-Json -InputObject @(@{path=$source;name='large.bin';size=$size;directory=$false}) -Compress
        Expect-FileReason { $a.StartFile2($bid,$largeId,$json,'').GetAwaiter().GetResult() } 'peer-update-required'
        Check (!(Test-Path "$inbox\$largeId.json")) 'Legacy receiver published oversized file'
        'PASS archived FILE1 compatible delivery and large-file update status via both sender APIs'
        return
    }
    $b.Trust($aid,'Sender',$a.Pin)
    # Even a pinned peer can only return a known reason for this recipient and UUID.
    $readReply=$a.GetType().GetMethod('FileReply',[Reflection.BindingFlags]'Instance,NonPublic')
    function Check-FileReplyError($reason,[long]$offerSize,[bool]$beforeReady,$expected,$replyId=$uuid) {
        $frame="LFPEER1|FILE1_ERROR|$bid|$aid|$replyId|$reason"
        $bytes=[Text.Encoding]::UTF8.GetBytes($frame)
        $stream=[IO.MemoryStream]::new()
        $timer=[Threading.Timer]::new({ },$null,-1,-1)
        try {
            $stream.WriteByte($bytes.Length -shr 8)
            $stream.WriteByte($bytes.Length -band 255)
            $stream.Write($bytes,0,$bytes.Length)
            $stream.Position=0
            try { $null=$readReply.Invoke($a,@($stream,$bid,$uuid,$beforeReady,$offerSize,$timer,$false)); throw 'Unexpected success' }
            catch {
                $ex=$_.Exception.GetBaseException()
                Check ($ex.Data['ChatFileReason'] -ceq $expected -and $ex.Message -ceq $expected) "Wrong FILE1 reason, expected $expected"
            }
        } finally { $timer.Dispose(); $stream.Dispose() }
    }
    foreach ($preDiagnostics in $false,$true) {
        $stream=[IO.MemoryStream]::new()
        $timer=[Threading.Timer]::new({ },$null,-1,-1)
        try {
            try { $null=$readReply.Invoke($a,@($stream,$bid,$uuid,$true,[long](100MB+1),$timer,$preDiagnostics)); throw 'Unexpected success' }
            catch {
                $expected=if ($preDiagnostics) { 'peer-update-required' } else { 'connection-lost' }
                Check ($_.Exception.GetBaseException().Data['ChatFileReason'] -ceq $expected) 'Incorrect pre-READY EOF retryability'
            }
        } finally { $timer.Dispose(); $stream.Dispose() }
    }
    Check-FileReplyError $source $size $true 'invalid-receipt'
    Check-FileReplyError 'remote-rejected' (100MB+1) $true 'invalid-receipt' ([guid]::NewGuid().ToString())
    Check-FileReplyError 'remote-rejected' (100MB+1) $true 'peer-update-required'
    Check-FileReplyError 'remote-rejected' 100MB $true 'remote-rejected'
    Check-FileReplyError 'remote-rejected' (100MB+1) $false 'remote-rejected'
    Check-FileReplyError 'remote-space' (100MB+1) $true 'remote-space'
    [IO.File]::WriteAllText($redirect,'occupied')
    Expect-FileReason { Send-File $uuid 'report.bin' } 'remote-save-io'
    Check ($b.LastReceiveError -ceq 'remote-save-io') 'Receiver leaked native IO error'
    [IO.File]::Delete($redirect)
    $null = New-Item -ItemType Junction -Path $redirect -Target $baseDownloads
    Check ((Get-ChatDownloadsDirectory ("\\?\" + $redirect)) -ieq $baseDownloads) 'Extended Downloads path'
    Check ((Get-ChatDownloadsDirectory $redirect) -ieq $baseDownloads) 'Downloads junction target'
    Check ((Get-ChatDownloadsDirectory ([IO.Path]::GetPathRoot($root))) -eq [IO.Path]::GetPathRoot($root)) 'Drive root truncated'
    $originalSource=$source
    $source=Join-Path $root 'missing-private-file.bin'
    try { Expect-FileReason { Send-File $uuid 'report.bin' } 'local-source-io' }
    finally { $source=$originalSource }
    foreach ($n in 1..64) { [IO.File]::WriteAllText("$inbox\fixture-$n.json",'{}') }
    Expect-FileReason { Send-File $uuid 'report.bin' } 'remote-inbox-full'
    foreach ($n in 1..64) { [IO.File]::Delete("$inbox\fixture-$n.json") }
    foreach ($name in 'CON.txt','aux .txt','..\report','a/b','bad:name','bad.','bad ','LPT1',('X'*121)) {
        Reject { Send-File $uuid $name } "unsafe name $name"
    }
    Invoke-InterruptedUpload $uuid 'report.bin' $false ([long]::MaxValue)
    Invoke-InterruptedUpload $uuid 'report.bin' $false (100MB+1) -WaitForIdle
    $clock.Restart()
    while ([IO.File]::Exists("$root\b\file-$uuid.pending")) {
        Check ($clock.Elapsed.TotalSeconds -lt 5) 'Interrupted stream did not clean up'
        Start-Sleep -Milliseconds 20
    }
    Expect-FileReason { Send-File $uuid 'report.bin' ('0'*64) } 'remote-integrity'
    Expect-FileReason { Send-File $uuid 'report.bin' $sha (100MB+1) } 'local-source-io'
    Check (@(Get-ChildItem -Force $downloads).Count -eq 0) 'Failed stream left download bytes'
    Check (@(Get-ChildItem $inbox).Count -eq 0) 'Failed stream published a receipt'
    [IO.File]::WriteAllText("$downloads\report.bin",'original')
    $events = [Collections.Generic.List[string]]::new()
    $progress = { param($phase,$bytes) $events.Add("$phase/$bytes") }
    Check ((Send-ChatPeerAttachment $a $bid $uuid $source 'report.bin' $size $sha 'fixture caption' $progress) -ceq $uuid) 'Missing receipt'
    Check ($events[0] -ceq 'waiting/0' -and $events[1] -ceq 'sending/65536' -and
        $events[$events.Count-3] -ceq "sending/$size" -and $events[$events.Count-2] -ceq "saving/$size" -and
        $events[$events.Count-1] -ceq "receipt/$size") 'Incomplete or unordered live file progress'
    Check (($a.SendErrors() | Where-Object id -ceq $bid).reason -ceq 'ok') 'Successful retry left stale sender diagnostic'
    $record = Get-Content -LiteralPath "$inbox\$uuid.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    $saved = "$downloads\report (1).bin"
    Check ($record.attachment.path -ceq $saved -and $record.attachment.sha256 -ceq $sha -and
        $record.attachment.size -eq $size -and $record.text -ceq 'fixture caption') 'Incorrect inbox metadata'
    Check ((Get-FileHash -LiteralPath $saved).Hash -eq $sha) 'Incorrect file contents'
    Check ([IO.File]::ReadAllText("$downloads\report.bin") -ceq 'original') 'Original file overwritten'
    # Simulate a process exiting after the download rename, before inbox publication.
    $journal = Join-Path "$root\b" "file-$uuid.pending"
    $pending = @{receipt=$record;temp=(Join-Path $downloads ('.lf-'+[guid]::NewGuid().ToString('N')+'.partial'))}
    [IO.File]::WriteAllText($journal,($pending | ConvertTo-Json -Depth 5))
    [IO.File]::Delete("$inbox\$uuid.json")
    [IO.File]::WriteAllText($saved,'changed')
    Reject { Send-File $uuid 'report.bin' } 'pending destination replaced'
    Check (-not [IO.File]::Exists("$inbox\$uuid.json")) 'Changed destination published'
    [IO.File]::WriteAllBytes($saved,$data)
    Check ((Send-File $uuid 'report.bin') -ceq $uuid) 'Interrupted publication did not recover'
    [IO.File]::Move("$inbox\$uuid.json","$seen\$uuid.json")
    $events.Clear()
    Check ((Send-ChatPeerAttachment $a $bid $uuid $source 'report.bin' $size $sha 'fixture caption' $progress) -ceq $uuid) 'Retry after tray consumed receipt failed'
    Check (($events -join ',') -ceq "waiting/0,receipt/$size") 'Already saved file retransmitted bytes'
    Check (@(Get-ChildItem -Force $downloads).Count -eq 2) 'Retry duplicated download'
    Expect-FileReason { Send-File $uuid 'other.bin' } 'remote-conflict'
    Reject { Send-ChatPeerMessage $a $bid $uuid 'fixture caption' } 'text/file ID conflict'
    $textId = [guid]::NewGuid().ToString()
    $null = Send-ChatPeerMessage $a $bid $textId 'fixture caption'
    Reject { Send-File $textId 'report.bin' } 'file/text ID conflict'
    $recoverId = [guid]::NewGuid().ToString()
    Invoke-InterruptedUpload $recoverId 'recover.bin' $true
    Check ([IO.File]::Exists("$downloads\recover.bin")) 'Expected download rename before inbox failure'
    Check ((Send-File $recoverId 'recover.bin' $sha $size '') -ceq $recoverId) 'Post-READY save failure did not recover'
    Check (-not [IO.File]::Exists("$downloads\recover (1).bin")) 'Post-READY retry duplicated file'
    $legacyId = [guid]::NewGuid().ToString()
    $legacyPath = Join-Path $baseDownloads 'before-upgrade.bin'
    [IO.File]::WriteAllBytes($legacyPath,$data)
    $record.id = $legacyId
    $record.attachment.name = 'before-upgrade.bin'
    $record.attachment.path = $legacyPath
    $oldJournal = @{receipt=$record;temp=(Join-Path $baseDownloads ('.lf-'+[guid]::NewGuid().ToString('N')+'.partial'))}
    [IO.File]::WriteAllText("$root\b\file-$legacyId.pending",($oldJournal | ConvertTo-Json -Depth 5))
    Check ((Send-File $legacyId 'before-upgrade.bin') -ceq $legacyId) 'Pre-upgrade journal recovery failed'
    $oldReceipt = Get-Content "$inbox\$legacyId.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    Check ($oldReceipt.attachment.path -ceq $legacyPath -and !(Test-Path "$downloads\before-upgrade.bin")) 'Pre-upgrade file relocated'
    [IO.File]::WriteAllBytes($source,[byte[]]@())
    $emptyId = [guid]::NewGuid().ToString()
    $emptySha = (Get-FileHash -LiteralPath $source).Hash.ToLowerInvariant()
    Check ((Send-File $emptyId 'empty' $emptySha 0 '') -ceq $emptyId) 'Empty attachment failed'
    Check ((Get-Item -LiteralPath "$downloads\empty").Length -eq 0) 'Empty file length'
    $largeSize=100MB+1
    $file=[IO.File]::OpenWrite($source)
    try { $file.SetLength($largeSize) } finally { $file.Dispose() }
    $largeSha=(Get-FileHash -LiteralPath $source).Hash.ToLowerInvariant()
    $largeId=[guid]::NewGuid().ToString()
    $badRecord=Join-Path $inbox "$largeId.json"
    [IO.File]::WriteAllText($badRecord,'')
    try { Expect-FileReason { Send-File $largeId 'large.bin' $largeSha $largeSize } 'remote-save-io' }
    finally { [IO.File]::Delete($badRecord) }
    Check ((Send-File $largeId 'large.bin' $largeSha $largeSize) -ceq $largeId) 'Large FILE1 missing receipt'
    Check ((Get-FileHash -LiteralPath "$downloads\large.bin").Hash -eq $largeSha) 'Large FILE1 digest mismatch'
    'PASS authenticated FILE1 including >100 MiB, legacy receipt classification, disk checks, idle cleanup, SHA-256, collisions and durable retries'
} finally {
    if ($legacyJob) {
        [IO.File]::WriteAllText("$root\stop-legacy",'')
        $null=Wait-Job $legacyJob -Timeout 3
        Remove-Job $legacyJob -Force
    }
    Stop-ChatPeerRuntime $a
    Stop-ChatPeerRuntime $b
    foreach ($id in $aid,$bid) {
        Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id" | ForEach-Object {
            Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $_.Thumbprint) -DeleteKey -Force
        }
    }
    if ([IO.Directory]::Exists($redirect)) { [IO.Directory]::Delete($redirect) }
    $full = [IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($full) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -match '^lf-file-[a-f0-9]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
