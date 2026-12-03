#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')

function Check($Condition,$Label) { if (-not $Condition) { throw $Label } }
function Reject([scriptblock]$Action) {
    try { $null = & $Action } catch { return }
    throw 'Expected attachment rejection'
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('chat-attachment-' + [guid]::NewGuid())
$source = Join-Path $root 'report [2].dat'
$downloads = Join-Path $root 'Downloads'
$first = '1234ABCD'
$second = '1234ABCE'
$ctx = @{Client='87654321';Peer=@{Pin='local'};Online=@{};Bindings=@{}}
$calls = @{}
$ctx.Bindings[$first] = @{fingerprint=('1'*64)}
$ctx.Bindings[$second] = @{fingerprint=('2'*64)}
function Send-ChatPeerAttachment($Runtime,$RecipientId,$Id,$Path,$FileName,$Size,$Sha256,$Text,$Progress) {
    $calls[$RecipientId] = @{id=$Id;file=$FileName;size=$Size;hash=$Sha256;text=$Text;bytes=[IO.File]::ReadAllBytes($Path)}
    foreach ($phase in 'waiting','sending','saving') {
        $bytesSent = if ($phase -eq 'waiting') { 0 } elseif ($phase -eq 'sending') { 2 } else { $Size }
        & $Progress $phase $bytesSent
        $live = (Read-ChatObject (Join-Path $root "deliveries/$Id.json")).targets | Where-Object id -ceq $RecipientId
        Check ($live.state -ceq 'pending' -and $live.file_phase -ceq $phase -and $live.file_bytes -eq $bytesSent -and
            $live.file_total -eq $Size) "Journal did not publish $phase before receipt"
    }
    if ($requirePeerUpdate) {
        $failure = [IO.IOException]::new('Incompatible peer')
        $failure.Data['ChatFileReason'] = 'peer-update-required'
        throw $failure
    }
    if ($RecipientId -ceq $second -and $loseAck) { return 'wrong UUID' }
    & $Progress 'receipt' $Size
    return $Id
}
function Test-PackagedAttachmentDelivery {
    . (Join-Path $PSScriptRoot 'agent_chat_package.ps1')
    $ipc = [Text.Encoding]::UTF8.GetString((Get-AgentChatIpcInstallBytes $PSScriptRoot)).TrimStart([char]0xfeff)
    . ([scriptblock]::Create($ipc))
    $peerRoots = @((Join-Path $root 'alpha'),(Join-Path $root 'bravo'))
    $ids = @()
    while ($ids.Count -lt 2) {
        $candidate = [guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant()
        if ($ids -notcontains $candidate -and -not (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$candidate")) {
            $ids += $candidate
        }
    }
    $addresses = '127.0.0.2','127.0.0.3'
    $probe = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]$addresses[0],0))
    try { $port = $probe.Client.LocalEndPoint.Port } finally { $probe.Close() }
    $peers = @()
    try {
        for ($i=0; $i -lt 2; $i++) {
            Initialize-ChatMailbox $peerRoots[$i]
            $peers += Start-ChatPeerRuntime $peerRoots[$i] $ids[$i] "Desk $i" -BindAddress $addresses[$i] -DiscoveryAddress $addresses[1-$i] -DiscoveryPort $port -TcpPort 0 -DownloadsDirectory $downloads
        }
        Set-ChatPeerTrust $peers[0] $ids[1] 'Desk 1' $peers[1].Pin
        Set-ChatPeerTrust $peers[1] $ids[0] 'Desk 0' $peers[0].Pin
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while (-not ((Get-ChatPeerRoster $peers[0]).online -and (Get-ChatPeerRoster $peers[1]).online)) {
            if ($clock.Elapsed.TotalSeconds -gt 20) { throw 'Fixture discovery timed out' }
            Start-Sleep -Milliseconds 100
        }
        $context = @{Peer=$peers[0];Client=$ids[0];Bindings=@{};Online=@{}}
        $context.Bindings[$ids[1]] = @{fingerprint=$peers[1].Pin}
        $context.Online[$ids[1]] = $true
        $size = 100MB + 1
        $payload = [IO.File]::Create($source)
        try {
            $payload.WriteByte(41)
            $payload.Position = $size - 1
            $payload.WriteByte(93)
        } finally { $payload.Dispose() }
        $expectedHash = (Get-FileHash -LiteralPath $source).Hash
        $id = New-ChatAttachmentDraft $peerRoots[0] @($ids[1]) 'from sender' $source
        [IO.File]::Delete($source)
        & {
            # Force the worker's cycle-start timestamp into the previous second.
            function Receive-ChatRetryRequests { Start-Sleep -Milliseconds 1100 }
            Send-ChatOutbox $peerRoots[0] $context
        }
        $record = Read-ChatObject (Join-Path $peerRoots[0] "deliveries/$id.json")
        Check ($record.targets[0].state -ceq 'delivered') "No transport receipt for staged attachment ($($record.targets[0].file_error), $($record.targets[0].file_phase))"
        Check ($record.targets[0].file_phase -ceq 'receipt' -and $record.targets[0].file_bytes -eq $size -and
            $record.targets[0].file_total -eq $size) 'Packaged progress hook lost receipt or bytes'
        $inbox = Join-Path $peerRoots[1] "inbox/$id.json"
        $seen = Join-Path $peerRoots[1] "seen/$id.json"
        [IO.File]::Move($inbox,$seen)
        $history = Read-ChatObject $seen
        $path = Join-Path (Join-Path $downloads 'Офісний чат') ([IO.Path]::GetFileName($source))
        Check ($history.id -ceq $id -and $history.sender_id -ceq $ids[0] -and $history.text -ceq 'from sender' -and
            $history.attachment.path -ceq $path -and $history.attachment.size -eq $size -and
            (Get-FileHash -LiteralPath $path).Hash -ceq $expectedHash) 'Received file or history metadata differed'
    } finally {
        foreach ($peer in $peers) { Stop-ChatPeerRuntime $peer }
        foreach ($id in $ids) {
            foreach ($cert in (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id")) {
                Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $cert.Thumbprint) -DeleteKey
            }
        }
    }
}
function Get-ChatDownloadsDirectory { return $downloads }
try {
    Initialize-ChatMailbox $root
    [void][IO.Directory]::CreateDirectory($downloads)
    $bytes = [byte[]]@(0,128,255,13,10)
    [IO.File]::WriteAllBytes($source,$bytes)
    Reject { New-ChatAttachmentDraft $root @($first,'board') '' $source }
    Reject { New-ChatAttachmentDraft $root @($first,$first) '' $source }
    Reject { New-ChatAttachmentDraft $root @($first) ('a'*513) $source }
    foreach ($name in '../bad','a:b','con.txt','a.','x\y',('x'*121)) {
        Reject { New-ChatAttachmentDraft $root @($first) '' $source $name }
    }
    $large = [IO.File]::Open((Join-Path $root 'large.bin'),'CreateNew','Write','None')
    try { $large.SetLength(100MB + 1) } finally { $large.Dispose() }
    Check (@([IO.Directory]::EnumerateFiles((Join-Path $root 'outgoing-attachments'))).Count -eq 0 -and
        @([IO.Directory]::EnumerateFiles((Join-Path $root 'outbox'))).Count -eq 0) 'Rejected draft left data behind'
    $largeId = New-ChatAttachmentDraft $root @($first) '' (Join-Path $root 'large.bin')
    $largeRecord = Join-Path $root "outbox/$largeId.json"
    $descriptor = (Read-ChatObject $largeRecord).attachment
    $staged = Get-ChatAttachmentPath $root $largeId $descriptor
    Check ($staged -and $descriptor.size -eq 100MB + 1) 'Large staged attachment lost its extent'
    $descriptor.size = [long]::MaxValue
    Check (Test-ChatAttachmentDescriptor $descriptor) '64-bit attachment size rejected'
    foreach ($invalid in -1,1.5,'100') {
        $descriptor.size = $invalid
        Check (!(Test-ChatAttachmentDescriptor $descriptor)) 'Invalid attachment size accepted'
    }
    [IO.File]::Delete($largeRecord)
    [IO.File]::Delete($staged)
    # Deterministically represent an append after length capture, across two reads.
    $logBytes = [byte[]]::new(65539)
    $logBytes[65536] = 171
    $inputLog = [IO.MemoryStream]::new($logBytes)
    $snapshot = [IO.MemoryStream]::new()
    try {
        Copy-ChatAttachmentPrefix $inputLog $snapshot 65537
        Check ($snapshot.Length -eq 65537 -and $snapshot.ToArray()[65536] -eq 171 -and
            $inputLog.Position -eq 65537) 'An append changed the staged extent'
        try {
            Copy-ChatAttachmentPrefix $inputLog $snapshot 3
            throw 'Truncated file accepted'
        } catch {
            Check ($_.Exception.Message -ceq 'Під час копіювання файл скоротився. Спробуйте ще раз.') 'Truncation reason lost'
        }
    } finally { $snapshot.Dispose(); $inputLog.Dispose() }
    $logFolder = [IO.Directory]::CreateDirectory((Join-Path $root 'log-files')).FullName
    $alias = Join-Path $root 'redirected-logs'
    $leaf = [IO.Path]::GetFileName($source)
    [IO.File]::Move($source,(Join-Path $logFolder $leaf))
    $source = Join-Path $logFolder $leaf
    [void](New-Item -ItemType Junction -Path $alias -Target $logFolder)
    try {
        $writer = [IO.File]::Open($source,'Append','Write','Read')
        try { $id = New-ChatAttachmentDraft $root @($first,$second) '' (Join-Path $alias $leaf) }
        finally { $writer.Dispose() }
    } finally { [IO.Directory]::Delete($alias) }
    $outbox = Join-Path $root "outbox/$id.json"
    $journal = Join-Path $root "deliveries/$id.json"
    $draft = Read-ChatObject $outbox
    $stage = Get-ChatAttachmentPath $root $id $draft.attachment
    $hash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash.ToLowerInvariant()
    Check ($stage -and $draft.attachment.sha256 -ceq $hash) 'Incorrect staged copy'
    [IO.File]::Delete($source)
    $ctx.Online[$first] = $true
    Send-ChatOutbox $root $ctx
    Check ($calls.Count -eq 1 -and $calls[$first].id -ceq $id -and $calls[$first].file -ceq 'report [2].dat' -and
        $calls[$first].size -eq 5 -and $calls[$first].hash -ceq $hash -and $calls[$first].text -ceq '' -and
        [Convert]::ToBase64String($calls[$first].bytes) -ceq [Convert]::ToBase64String($bytes)) 'Incorrect peer arguments'
    $ctx.Online[$second] = $true
    $loseAck = $true
    Send-ChatOutbox $root $ctx
    $record = Read-ChatObject $journal
    Check (($record.targets.state -join ',') -ceq 'delivered,pending' -and [IO.File]::Exists($stage)) 'Lost ACK discarded the snapshot'
    Check ($record.targets[1].file_error -ceq 'no-receipt') 'Missing per-recipient file error'
    $record.targets[1].started -= 600
    Write-ChatObject $journal $record
    Send-ChatOutbox $root $ctx
    Check ([IO.File]::Exists((Join-Path $root "failed/$id.json")) -and [IO.File]::Exists($stage)) 'Failed file lost retry data'
    Reject { Request-ChatRecipientRetry $root $id $first }
    Request-ChatRecipientRetry $root $id $second
    Request-ChatRecipientRetry $root $id $second
    $loseAck = $false
    $calls.Clear()
    Send-ChatOutbox $root $ctx
    Check (-not (Read-ChatObject $journal).targets[1].file_error) 'Successful retry retained a stale file error'
    Check ($calls.Count -eq 1 -and $calls[$second].id -ceq $id -and -not [IO.File]::Exists($stage) -and
        -not [IO.File]::Exists($outbox)) 'Retry or successful queue cleanup failed'

    [IO.File]::WriteAllBytes($source,$bytes)
    $updateId = New-ChatAttachmentDraft $root @($first) '' $source
    $requirePeerUpdate = $true
    try { Send-ChatOutbox $root $ctx } finally { $requirePeerUpdate = $false }
    $target = (Read-ChatObject (Join-Path $root "deliveries/$updateId.json")).targets[0]
    Check ($target.state -ceq 'failed' -and $target.file_error -ceq 'peer-update-required' -and
        [IO.File]::Exists((Join-Path $root "failed/$updateId.json"))) 'Incompatible peer did not produce a retryable failed draft'
    Request-ChatRecipientRetry $root $updateId $first
    Send-ChatOutbox $root $ctx
    Check ((Read-ChatObject (Join-Path $root "deliveries/$updateId.json")).targets[0].state -ceq 'delivered') 'Retry after peer update failed'

    $id = [guid]::NewGuid().ToString()
    $outbox = Join-Path $root "outbox/$id.json"
    $journal = Join-Path $root "deliveries/$id.json"
    Write-ChatObject $outbox @{id=$id;text='hello';recipient_ids=@($first,$second)}
    function Send-ChatPeerMessage($runtime,$recipient,$uuid,$body) {
        $calls[$recipient] = $uuid
        if ($recipient -ceq $second -and $loseAck) { throw 'Lost ACK' }
        $uuid
    }
    $loseAck = $true
    Send-ChatOutbox $root $ctx
    $record = Read-ChatObject $journal
    Check ($record.targets[1].state -ceq 'pending' -and $record.targets[1].text_error -ceq 'no-receipt') 'Missing text retry after ACK loss'
    Request-ChatRecipientRetry $root $id $second
    $loseAck = $false
    $calls.Clear()
    Send-ChatOutbox $root $ctx
    Check ($calls.Count -eq 1 -and $calls[$second] -ceq $id -and
        ((Read-ChatObject $journal).targets.state -join ',') -ceq 'delivered,delivered') 'Text retry changed UUID or replayed a receipt'

    [IO.File]::WriteAllBytes($source,[byte[]]@())
    $ctx.Online.Clear()
    $id = New-ChatAttachmentDraft $root @($first) 'caption' $source 'report.csv'
    $path = Join-Path $root "outbox/$id.json"
    Send-ChatOutbox $root $ctx
    $draft = Read-ChatObject $path
    $draft.attachment.name = 'changed.csv'
    Write-ChatObject $path $draft
    Send-ChatOutbox $root $ctx
    $failed = Join-Path $root "failed/$id.json"
    $stage = Get-ChatAttachmentPath $root $id $draft.attachment
    Check ([IO.File]::Exists($failed) -and $stage) 'Changed metadata bypassed journal or lost recovery bytes'
    [IO.File]::SetLastWriteTimeUtc($stage,[DateTime]::UtcNow.AddDays(-2))
    Remove-ChatOrphanAttachments $root $ctx
    Check ([IO.File]::Exists($stage)) 'Deleted staged bytes owned by failed draft'
    [IO.File]::Delete($failed)
    $ctx.NextAttachmentCleanup = $null
    Remove-ChatOrphanAttachments $root $ctx
    Check (-not [IO.File]::Exists($stage)) 'Orphaned bytes retained'

    $id = New-ChatAttachmentDraft $root @($first) '' $source
    $path = Join-Path $root "outbox/$id.json"
    $draft = Read-ChatObject $path
    $draft.recipient_ids = @($first,'board')
    Write-ChatObject $path $draft
    Send-ChatOutbox $root $ctx
    Check ([IO.File]::Exists((Join-Path $root "failed/$id.json")) -and
        -not [IO.File]::Exists((Join-Path $root "deliveries/$id.json"))) 'Mixed board attachment accepted'

    $receivedPath = Join-Path $downloads 'report (2).csv'
    [IO.File]::WriteAllBytes($receivedPath,[byte[]]@())
    $attachment = @{name='report.csv';size=0;sha256=$draft.attachment.sha256;path=$receivedPath}
    $inbox = Join-Path $root "inbox/$id.json"
    $seen = Join-Path $root "seen/$id.json"
    Write-ChatObject $inbox @{id=$id;sender_id=$first;sender_name='Desk';text='';attachment=$attachment}
    [IO.File]::Move($inbox,$seen)
    $message = Read-ChatObject $seen
    Check ((Get-ChatAttachmentPath $root $id $message.attachment -Received) -ceq $receivedPath) 'History lost Downloads path'
    $message.attachment.path = $source
    Check (-not (Get-ChatAttachmentPath $root $id $message.attachment -Received)) 'History accepted a foreign folder'
    $office = Join-Path $downloads 'Офісний чат'
    $null = [IO.Directory]::CreateDirectory($office)
    foreach ($leaf in 'report.csv','report (999).csv','report (0).csv','report (1000).csv','unrelated.csv') {
        $message.attachment.path = Join-Path $office $leaf
        [IO.File]::WriteAllBytes($message.attachment.path,[byte[]]@())
        $resolved = Get-ChatAttachmentPath $root $id $message.attachment -Received
        if ($leaf -in 'report.csv','report (999).csv') { Check ($resolved -ceq $message.attachment.path) "Rejected $leaf" }
        else { Check (!$resolved) "Accepted $leaf" }
    }
    $nested = [IO.Directory]::CreateDirectory((Join-Path $office 'nested')).FullName
    $message.attachment.path = Join-Path $nested 'report.csv'
    [IO.File]::WriteAllBytes($message.attachment.path,[byte[]]@())
    Check (!(Get-ChatAttachmentPath $root $id $message.attachment -Received)) 'Accepted a nested FILE1 path'
    $otherOffice = Join-Path $root 'real-office'
    [IO.Directory]::Move($office,$otherOffice)
    $null = New-Item -ItemType Junction -Path $office -Target $otherOffice
    try {
        $message.attachment.path = Join-Path $office 'report.csv'
        Check (!(Get-ChatAttachmentPath $root $id $message.attachment -Received)) 'Accepted a redirected office folder'
    } finally { [IO.Directory]::Delete($office); [IO.Directory]::Move($otherOffice,$office) }
    Test-PackagedAttachmentDelivery
    'PASS: packaged peer round trip, attachment stage, routing, retries, recovery, cleanup and history paths'
} finally {
    $expected = [IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($expected) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($expected) -match '^chat-attachment-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $expected -Recurse -Force
    }
}
