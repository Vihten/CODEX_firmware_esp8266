#requires -Version 5.1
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
    function Select-File($candidate) {
        New-ChatSourceReferences $MailboxRoot @(@{Path=$candidate;Name=[IO.Path]::GetFileName($candidate);Kind='file'})
    }
    $badHash=Join-Path $cache ('Зображення-'+('0'*64)+'.png')
    [IO.File]::WriteAllBytes($badHash,$bytes)
    $notPng=[Text.Encoding]::UTF8.GetBytes('Not a PNG')
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $notPngName='Зображення-'+[BitConverter]::ToString($sha.ComputeHash($notPng)).Replace('-','')+'.png' } finally { $sha.Dispose() }
    $notPngPath=Join-Path $cache $notPngName
    [IO.File]::WriteAllBytes($notPngPath,$notPng)
    $nested=[IO.Directory]::CreateDirectory("$cache/nested").FullName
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
