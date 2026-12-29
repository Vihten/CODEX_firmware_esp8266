#requires -Version 5.1
param([switch]$AirDropQueue)
$ErrorActionPreference='Stop'
$base=Join-Path ([IO.Path]::GetTempPath()) ('lf-png-'+[guid]::NewGuid().ToString('N'))
$MailboxRoot=Join-Path $base 'sender'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $MailboxRoot
. (Join-Path $PSScriptRoot wpf/Bridge.ps1)
function Check($ok,$label) { if (!$ok) { throw $label } }
function Action($name,[string[]]$values=@()) {
    $reply=Invoke-WpfChatAction $name $values | ConvertFrom-Json
    if (!$reply.ok) { throw "$name failed: $($reply.error)" }
    $reply.data
}
function UniqueId {
    do { $id=[guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant() }
    while (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id")
    $id
}
function Reject([scriptblock]$operation,$label) {
    try { $null=& $operation } catch { return }
    throw "Expected rejection: $label"
}
$aid=UniqueId
do { $bid=UniqueId } while ($aid -ceq $bid)
try {
    $remote=Join-Path $base receiver
    Initialize-ChatMailbox $MailboxRoot
    Initialize-ChatMailbox $remote
    $reservation=[Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]'127.0.0.2',0))
    $port=$reservation.Client.LocalEndPoint.Port
    $reservation.Close()
    $a=Start-ChatPeerRuntime $MailboxRoot $aid Sender '127.0.0.2' '127.0.0.3' $port 0 -DownloadsDirectory "$base\a-downloads"
    $b=Start-ChatPeerRuntime $remote $bid Alex '127.0.0.3' '127.0.0.2' $port 0 -DownloadsDirectory "$base\b-downloads"
    $a.Trust($bid,'Alex',$b.Pin)
    $b.Trust($aid,'Sender',$a.Pin)
    $peer=@{id=$bid;name='Alex';fingerprint=$b.Pin;online=$true;trusted=$true}
    Write-ChatObject "$MailboxRoot/trusted/$bid.json" $peer
    Write-ChatObject "$MailboxRoot/roster.json" @{self_id=$aid;self_fingerprint=$a.Pin;agents=@($peer);candidates=@()}
    $cache=[IO.Directory]::CreateDirectory("$MailboxRoot\clipboard-images").FullName
    $bytes=[Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNw/f8fAAPQAkSp54gAAAAAAElFTkSuQmCC')
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $digest=[BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') } finally { $sha.Dispose() }
    $name="Зображення-$digest.png"
    $path=Join-Path $cache $name
    [IO.File]::WriteAllBytes($path,$bytes)
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while (!$a.Roster()[0].online) { Check ($clock.Elapsed.TotalSeconds -lt 15) 'Discovery timeout'; Start-Sleep -Milliseconds 100 }
    if ($AirDropQueue) {
        $stop=[Threading.ManualResetEvent]::new($false)
        $ctx=@{Peer=$a;Client=$aid;Bindings=@{};Online=@{};Stop=$stop}
        $ctx.Bindings[$bid]=$peer
        $ctx.Online[$bid]=$true
        try {
            # Real desk-drop -> atomic rename -> worker -> TLS -> durable receipt.
            # No explicit Send-ChatOutbox poll is allowed in this test.
            foreach ($n in 1..3) {
                $selection=@{text='';conversation_id=$bid;recipients=@(@{id=$bid;fingerprint=$b.Pin;seat='Олексій'})
                    attachments=@(@{Path=$path;Name="test~$($n)final.png";Kind='file'})}
                $clock.Restart()
                $job=(Action desk-drop (ConvertTo-Json $selection -Depth 5 -Compress)).id
                Wait-ChatTransportCycle $MailboxRoot $ctx $stop $null
                $receipt=Get-WpfDelivery $job
                Check ($receipt.targets[0].state -ceq 'delivered') "No completion wake for $job"
                $final=Get-Item "$MailboxRoot/deliveries/$job.json"
                $elapsed=[int]($final.LastWriteTimeUtc-([datetime]::UtcNow-$clock.Elapsed)).TotalMilliseconds
                $incoming=Read-ChatObject "$remote/inbox/$job.json"
                Check ((Get-FileHash -LiteralPath $incoming.attachments[0].path).Hash -ceq $digest) 'Delivered data mismatch'
                "PASS: AirDrop to FILE2 receipt in $elapsed ms"
            }
            $blocked=(Action desk-drop (ConvertTo-Json $selection -Depth 5 -Compress)).id
            [IO.File]::Move("$MailboxRoot/trusted/$bid.json","$MailboxRoot/trusted/$bid.json.revoked")
            Wait-ChatTransportCycle $MailboxRoot $ctx $stop $null
            Check ((Get-WpfDelivery $blocked).targets[0].file_error -eq 'binding-changed') 'Fast path reused revoked trust'
            Check (![IO.File]::Exists("$remote/inbox/$blocked.json")) 'Revoked peer received data'
        } finally { $stop.Dispose() }
        return
    }
    $errors=@()
    foreach ($entry in 'desk','chat','retry') {
        try {
            $recipient=@{id=$bid;fingerprint=$b.Pin;seat=$null}
            if ($entry -eq 'desk') { $recipient.seat='Олексій' }
            $draft=@{text='';conversation_id=$(if ($entry -eq 'desk') {''} else {$bid});recipients=@($recipient)
                attachments=@(@{Path=$path;Name=$name;Kind='file'});delivery_id=$null;recovered_id=$null}
            $json=ConvertTo-Json $draft -Depth 5 -Compress
            $null=Action composer-save $json
            $previous=@([IO.Directory]::EnumerateFiles("$MailboxRoot/outbox",'*.json')).Count
            if ($entry -eq 'retry') {
                $staleId=[guid]::NewGuid().ToString()
                $snapshot=Read-ChatObject "$MailboxRoot/composer-draft.json"
                $snapshot.sending_id=$staleId
                Write-ChatObject "$MailboxRoot/composer-draft.json" $snapshot
                foreach ($dir in 'wpf-pending/outbox','outbox','deliveries','failed') {
                    Check (![IO.File]::Exists("$MailboxRoot/$dir/$staleId.json")) 'Unexpected old publication'
                }
            }
            $loaded=Action composer-load
            Check ($loaded.attachments.Count -eq 1 -and $loaded.attachments[0].Path -ceq $path) 'Saved attachment lost'
            if ($entry -eq 'retry') {
                Check (!$loaded.sending_id -and !$loaded.delivery_id -and $loaded.recipients[0].id -ceq $bid) 'Interrupted draft lost or marked delivered'
                $json=ConvertTo-Json $loaded -Depth 5 -Compress
                $null=Action composer-save $json
            }
            $msgId=(Action composer-send $json).id
            Check (@([IO.Directory]::EnumerateFiles("$MailboxRoot/outbox",'*.json')).Count -eq ($previous+1)) 'Duplicate queued envelope'
            Check (@([IO.Directory]::EnumerateFiles("$MailboxRoot/deliveries",'*.json')).Count -eq ($previous+1)) 'Duplicate delivery journal'
            Check (!(Action composer-load).attachments.Count) 'Committed draft still pending after reload'
            $msg=Read-ChatObject "$MailboxRoot/outbox/$msgId.json"
            $journal=Read-ChatObject "$MailboxRoot/deliveries/$msgId.json"
            Check ($msg.text -ceq '' -and $msg.sources -is [array] -and $msg.sources.Count -eq 1 -and $msg.sources[0].Path -ceq $path) 'Wrong queued sources'
            Check ($journal.targets.Count -eq 1 -and $journal.targets[0].pin -ceq $b.Pin -and $journal.items.Count -eq 1) 'Wrong delivery journal'
            Check ((Action ItemPath @("sent-$msgId",'0')).path -ceq $path) 'Singleton item path missing'
            $row=(Action ConversationSnapshot).messages | Where-Object id -ceq "sent-$msgId"
            Check ($row.items.Count -eq 1 -and $row.items[0].key -ceq '0') 'Singleton journal item missing'
            Write-ChatSourceManifest $MailboxRoot $msg $journal.digest
            $manifest=Read-ChatObject "$MailboxRoot/attempts/$msgId.manifest"
            $ack=$a.StartFile2($bid,$msgId,$manifest.manifest,'').GetAwaiter().GetResult()
            $received=Read-ChatObject "$remote/inbox/$msgId.json"
            Check ($ack -ceq $msgId -and $received.text -ceq '' -and $received.attachments.Count -eq 1 -and
                (Get-FileHash -LiteralPath $received.attachments[0].path).Hash -ceq $digest) 'File transfer mismatch'
        } catch { $errors+="$entry - $($_.Exception.Message)" }
    }
    if ($errors.Count) { throw ($errors -join [Environment]::NewLine) }
    function Get-WpfPreviewDownloads { "$base\b-downloads" }
    function ReceivedPreview($id,$key) {
        $MailboxRoot=$remote
        (Action ImagePreviewPath @($id,$key)).path
    }
    Check ((Action ImagePreviewPath @("sent-$msgId",'0')).path -ceq $path) 'FILE2 sender preview mismatch'
    Check ((ReceivedPreview $msgId '0') -ceq $received.attachments[0].path) 'FILE2 receiver preview mismatch'
    [IO.File]::Move("$remote/inbox/$msgId.json","$remote/seen/$msgId.json")
    Check ((ReceivedPreview $msgId '0') -ceq $received.attachments[0].path) 'Preview lost after move to seen'
    Reject { ReceivedPreview $msgId 'legacy' } 'FILE2 cannot fall back to FILE1'
    Reject { Action ImagePreviewPath @("sent-$msgId",'1') } 'Unknown FILE2 preview index'

    $plainImage=Join-Path $base 'ordinary.png'
    [IO.File]::WriteAllBytes($plainImage,$bytes)
    $album=[IO.Directory]::CreateDirectory("$base\album.png").FullName
    $draft.attachments=@(@{Path=$plainImage;Name='ordinary.png';Kind='file'},@{Path=$album;Name='album.png';Kind='folder'})
    $batchId=(Action composer-send (ConvertTo-Json $draft -Depth 5 -Compress)).id
    $batchMsg=Read-ChatObject "$MailboxRoot/outbox/$batchId.json"
    $batchJournal=Read-ChatObject "$MailboxRoot/deliveries/$batchId.json"
    Write-ChatSourceManifest $MailboxRoot $batchMsg $batchJournal.digest
    $batchManifest=Read-ChatObject "$MailboxRoot/attempts/$batchId.manifest"
    $null=$a.StartFile2($bid,$batchId,$batchManifest.manifest,'').GetAwaiter().GetResult()
    $batchReceipt=Read-ChatObject "$remote/inbox/$batchId.json"
    $receivedImage=@($batchReceipt.attachments.name).IndexOf('ordinary.png')
    $receivedFolder=@($batchReceipt.attachments.name).IndexOf('album.png')
    Check ((Action ImagePreviewPath @("sent-$batchId",'0')).path -ceq $plainImage) 'Ordinary sent image missing'
    Check ((ReceivedPreview $batchId ([string]$receivedImage)) -ceq $batchReceipt.attachments[$receivedImage].path) 'Multi-root received image missing'
    Reject { Action ImagePreviewPath @("sent-$batchId",'1') } 'Sent directory with an image suffix'
    Reject { ReceivedPreview $batchId ([string]$receivedFolder) } 'Received directory with an image suffix'
    $batchJournal.local_sources[0].Path=$path
    Write-ChatObject "$MailboxRoot/deliveries/$batchId.json" $batchJournal
    Reject { Action ImagePreviewPath @("sent-$batchId",'0') } 'Tampered local source journal'

    $legacyId=[guid]::NewGuid().ToString()
    $null=New-ChatAttachmentDraft $MailboxRoot @($bid) '' $path $name $legacyId
    $legacyMsg=Read-ChatObject "$MailboxRoot/outbox/$legacyId.json"
    $record=New-ChatDelivery @{Client=$aid;Bindings=@{$bid=$peer}} $legacyMsg $false
    Write-ChatObject "$MailboxRoot/deliveries/$legacyId.json" $record
    $staged=Get-ChatAttachmentPath $MailboxRoot $legacyId $legacyMsg.attachment
    $ack=Send-ChatPeerAttachment $a $bid $legacyId $staged $name $bytes.Length $digest.ToLowerInvariant() ''
    Check ($ack -ceq $legacyId) 'Missing FILE1 receipt'
    $legacyReceipt=Read-ChatObject "$remote/inbox/$legacyId.json"
    Check ((ReceivedPreview $legacyId 'legacy') -ceq $legacyReceipt.attachment.path) 'FILE1 receiver preview mismatch'
    Check ((Action ImagePreviewPath @("sent-$legacyId",'legacy')).path -ceq $staged) 'FILE1 sender preview mismatch'
    [IO.File]::Delete("$MailboxRoot/outbox/$legacyId.json")
    Check ((Action ImagePreviewPath @("sent-$legacyId",'legacy')).path -ceq $staged) 'Verified legacy journal did not recover staged bytes'
    $attributes=[IO.File]::GetAttributes($staged)
    try {
        [IO.File]::SetAttributes($staged,($attributes -bor [IO.FileAttributes]::Offline))
        & {
            $calls=@{hash=0}
            function Get-FileHash { $calls.hash++; throw 'Unexpected offline preview hash' }
            Reject { Action ImagePreviewPath @("sent-$legacyId",'legacy') } 'Offline staged file'
            Check ($calls.hash -eq 0) 'Offline preview reached hashing'
        }
    } finally { [IO.File]::SetAttributes($staged,$attributes) }
    $changed=[byte[]]$bytes.Clone()
    $changed[45]=$changed[45] -bxor 1
    [IO.File]::WriteAllBytes($staged,$changed)
    Reject { Action ImagePreviewPath @("sent-$legacyId",'legacy') } 'Tampered staged file'
    [IO.File]::WriteAllBytes($legacyReceipt.attachment.path,$changed)
    Check ((Get-FileHash (ReceivedPreview $legacyId 'legacy')).Hash -ieq $digest) 'Modified FILE1 should resolve verified cache'
    $wrong=Join-Path $base $name
    [IO.File]::WriteAllBytes($wrong,$bytes)
    $legacyReceipt.attachment.path=$wrong
    Write-ChatObject "$remote/inbox/$legacyId.json" $legacyReceipt
    Reject { ReceivedPreview $legacyId 'legacy' } 'Valid image outside Downloads'
    # Even a valid staged journal must never hash an oversized file.
    $big=[IO.File]::OpenWrite($staged)
    try { $big.SetLength(16MB+1) } finally { $big.Dispose() }
    & {
        $calls=@{hash=0}
        function Get-FileHash { $calls.hash++; throw 'Unexpected preview hash' }
        Reject { Action ImagePreviewPath @("sent-$legacyId",'legacy') } 'Oversize legacy preview'
        Check ($calls.hash -eq 0) 'Size cap applied after hashing'
    }
    $junction=Join-Path $base 'preview-junction'
    $null=New-Item -ItemType Junction -Path $junction -Target $cache
    try {
        $legacyReceipt.attachment.path=Join-Path $junction $name
        Write-ChatObject "$remote/inbox/$legacyId.json" $legacyReceipt
        Reject { ReceivedPreview $legacyId 'legacy' } 'Junction ancestor in received path'
    } finally { [IO.Directory]::Delete($junction) }
    Check (!(Test-WpfLocalPreviewPath '\\example.invalid\share\image.png')) 'UNC path passed local preview check'
    'PASS: actual FILE1 and FILE2 preview paths on sender and receiver, digest recovery, tamper, path and pre-hash size limits.'
    function Select-File($candidate) {
        New-ChatSourceReferences $MailboxRoot @(@{Path=$candidate;Name=[IO.Path]::GetFileName($candidate);Kind='file'})
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $library=[IO.Compression.ZipFile]::OpenRead("$PSScriptRoot/wpf/gif-library.zip")
    $gifPath=Join-Path $cache 'giphy-Fixture123.gif'
    try { [IO.Compression.ZipFileExtensions]::ExtractToFile($library.GetEntry('cat.gif'),$gifPath) }
    finally { $library.Dispose() }
    $gifHash=(Get-FileHash $gifPath).Hash
    $pinned=Join-Path $cache "GIF-$gifHash.gif"
    foreach ($alias in 'Noto-cat.gif','Commons-123.gif') {
        $other=Join-Path $cache $alias
        [IO.File]::Copy($gifPath,$other)
        Check ((Select-File $other).Path -ceq $pinned) 'Different GIF pin for identical bytes'
    }
    $gifDraft=@{text='';conversation_id=$bid;recipients=@(@{id=$bid;fingerprint=$b.Pin;seat=$null})
        attachments=@(@{Path=$gifPath;Name='giphy-Fixture123.gif';Kind='file'});delivery_id=$null;recovered_id=$null}
    $gifId=(Action composer-send (ConvertTo-Json $gifDraft -Depth 6 -Compress)).id
    $gifMessage=Read-ChatObject "$MailboxRoot/outbox/$gifId.json"
    $gifJournal=Read-ChatObject "$MailboxRoot/deliveries/$gifId.json"
    Write-ChatSourceManifest $MailboxRoot $gifMessage $gifJournal.digest
    $gifManifest=Read-ChatObject "$MailboxRoot/attempts/$gifId.manifest"
    $gifAck=$a.StartFile2($bid,$gifId,$gifManifest.manifest,'').GetAwaiter().GetResult()
    Check ($gifAck -ceq $gifId) 'No GIF acknowledgement'
    Check ((Action ImagePreviewPath @("sent-$gifId",'0')).path -ceq $pinned) 'Lost sender GIF preview'
    Check ((Get-FileHash (ReceivedPreview $gifId '0')).Hash -ceq $gifHash) 'GIF changed on delivery'
    $gifReceipt=Read-ChatObject "$remote/inbox/$gifId.json"
    $receivedGif=$gifReceipt.attachments[0].path
    $cachedGif=Join-Path $remote ("received-media/"+$gifHash.ToLowerInvariant()+'.gif')
    Check ([IO.File]::Exists($cachedGif)) 'GIF missing from receiver cache'
    $originalGif=[IO.File]::ReadAllBytes($receivedGif)
    $replacement=$originalGif.Clone()
    $replacement[0]=0
    foreach ($length in $originalGif.Length,1) {
        [IO.File]::WriteAllBytes($receivedGif,[byte[]]$replacement[0..($length-1)])
        Check ((ReceivedPreview $gifId '0') -ceq $cachedGif) 'Replaced GIF hid verified preview'
        & {
            function Get-ChatDownloadsDirectory { "$base\b-downloads" }
            $MailboxRoot=$remote
            Check ((Action ItemPath @($gifId,'0')).path -ceq $cachedGif) 'Replacement used for open or drag'
            Check ((Action FilePath @($gifId)).path -ceq $cachedGif) 'Replacement used for FilePath'
        }
    }
    [IO.File]::WriteAllBytes($receivedGif,$originalGif)
    $locked=[IO.File]::Open($receivedGif,'Open','ReadWrite','None')
    try {
        Check ((ReceivedPreview $gifId '0') -ceq $cachedGif) 'Exclusive lock hid GIF'
    } finally { $locked.Dispose() }
    [IO.File]::Move($receivedGif,"$base/moved.gif")
    [IO.File]::Move("$remote/inbox/$gifId.json","$remote/seen/$gifId.json")
    Check ((ReceivedPreview $gifId '0') -ceq $cachedGif) 'Moved GIF disappeared from history'
    function Resend-CachedMedia($file,$displayName,$expectedHash) {
        $returnId=[guid]::NewGuid().ToString()
        $refs=@(New-ChatSourceReferences $remote @(@{Path=$file;Name=$displayName;Kind='file'}))
        Write-ChatSourceManifest $remote @{id=$returnId;sources=$refs} 'fixture'
        $entry=Read-ChatObject "$remote/attempts/$returnId.manifest" 2MB
        $task=$b.StartFile2($aid,$returnId,$entry.manifest,'')
        Check ($task.GetAwaiter().GetResult() -ceq $returnId) 'Resend receipt missing'
        $back=Read-ChatObject "$MailboxRoot/inbox/$returnId.json"
        Check ($back.attachments[0].name -ceq $displayName -and (Get-FileHash -LiteralPath $back.attachments[0].path).Hash -ieq $expectedHash) 'Resent bytes or name changed'
    }
    Resend-CachedMedia $cachedGif 'forwarded.gif' $gifHash
    & {
        $MailboxRoot=$remote
        Check ((Action ItemPath @($gifId,'0')).path -ceq $cachedGif) 'Moved GIF cannot be opened or dragged'
    }
    [IO.File]::WriteAllBytes($cachedGif,$bytes)
    Reject { New-ChatSourceReferences $remote @(@{Path=$cachedGif;Name='test.gif';Kind='file'}) } 'Tampered history GIF was forwarded'
    Reject { ReceivedPreview $gifId '0' } 'Modified cache exposed to preview'
    $batchPhoto=$batchReceipt.attachments[$receivedImage]
    $cachedPhoto=Join-Path $remote ("received-media/"+$batchPhoto.sha256+'.png')
    [IO.File]::Delete($cachedPhoto)
    Check ((ReceivedPreview $batchId ([string]$receivedImage)) -ceq $batchPhoto.path) 'Old preview did not resolve'
    Check ([IO.File]::Exists($cachedPhoto)) 'Older photo did not backfill'
    [IO.File]::Move($batchPhoto.path,"$base/moved.png")
    Check ((ReceivedPreview $batchId ([string]$receivedImage)) -ceq $cachedPhoto) 'Moved batch PNG unavailable'
    Resend-CachedMedia $cachedPhoto 'photo~final.png' $batchPhoto.sha256
    'PASS: locked, moved, archived, backfilled and tampered receiver media'
    [IO.File]::WriteAllBytes($gifPath,$bytes)
    Reject { Select-File $gifPath } 'PNG with GIF name'
    $nested=[IO.Directory]::CreateDirectory("$cache/nested").FullName
    [IO.File]::Copy($pinned,(Join-Path $nested 'giphy-1.gif'))
    Reject { Select-File (Join-Path $nested 'giphy-1.gif') } 'Nested GIF'
    $altered=[IO.File]::ReadAllBytes($pinned)
    $altered[20]=$altered[20] -bxor 1
    [IO.File]::WriteAllBytes($pinned,$altered)
    Reject { Select-File $pinned } 'Modified cached GIF'
    'PASS: picker GIF queue, loopback delivery, previews, content pin and tamper rejection.'
    $badHash=Join-Path $cache ('Зображення-'+('0'*64)+'.png')
    [IO.File]::WriteAllBytes($badHash,$bytes)
    $notPng=[Text.Encoding]::UTF8.GetBytes('Not a PNG')
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $notPngName='Зображення-'+[BitConverter]::ToString($sha.ComputeHash($notPng)).Replace('-','')+'.png' } finally { $sha.Dispose() }
    $notPngPath=Join-Path $cache $notPngName
    [IO.File]::WriteAllBytes($notPngPath,$notPng)
    $wrongDir=Join-Path $nested $name
    [IO.File]::WriteAllBytes($wrongDir,$bytes)
    foreach ($invalid in $badHash,$notPngPath,$wrongDir,"$MailboxRoot\roster.json") {
        Reject { Select-File $invalid } $invalid
    }
    # A junction in place of the clipboard cache has the expected spelling and
    # points at the correct bytes. Remove only the fixture junction before cleanup.
    $moved="$base\moved-cache"
    [IO.Directory]::Move($cache,$moved)
    try {
        $null=New-Item -ItemType Junction -Path $cache -Target $moved
        Reject { Select-File $path } 'junction cache'
    } finally {
        if ([IO.Directory]::Exists($cache)) { [IO.Directory]::Delete($cache) }
        [IO.Directory]::Move($moved,$cache)
    }
    $privatePath=Join-Path $MailboxRoot 'roster.json'
    $privateManifest=ConvertTo-Json -InputObject @(@{name='roster.json';path=$privatePath;size=(Get-Item -LiteralPath $privatePath).Length;directory=$false})
    Reject { $a.StartFile2($bid,[guid]::NewGuid().ToString(),$privateManifest,'').GetAwaiter().GetResult() } 'Private mailbox file in transfer manifest'
    $stamp=[IO.File]::GetLastWriteTimeUtc($path)
    $bytes[45]=$bytes[45] -bxor 1
    [IO.File]::WriteAllBytes($path,$bytes)
    [IO.File]::SetLastWriteTimeUtc($path,$stamp)
    $invalidId=[guid]::NewGuid().ToString()
    Reject { $a.StartFile2($bid,$invalidId,$manifest.manifest,'').GetAwaiter().GetResult() } 'Changed bytes after queueing'
    Check (![IO.File]::Exists("$remote/inbox/$invalidId.json")) 'Tampered image published'
    'PASS: empty-caption desk and chat delivery, interrupted draft exactly-once retry, private source rejection and send-time digest verification.'
} finally {
    Stop-ChatPeerRuntime $a
    Stop-ChatPeerRuntime $b
    foreach ($id in $aid,$bid) {
        Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id" | ForEach-Object {Remove-Item -LiteralPath ("Cert:\CurrentUser\My\"+$_.Thumbprint) -DeleteKey -Force}
    }
    $full=[IO.Path]::GetFullPath($base)
    if ([IO.Path]::GetDirectoryName($full) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -match '^lf-png-[a-f0-9]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
