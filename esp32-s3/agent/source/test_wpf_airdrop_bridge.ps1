#requires -Version 5.1
# Isolated mailbox only. No peer, network, worker or production chat process.
$ErrorActionPreference = 'Stop'
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('wpf-airdrop-' + [guid]::NewGuid())
$MailboxRoot = Join-Path $fixture 'mailbox'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $MailboxRoot
. (Join-Path $PSScriptRoot wpf/Bridge.ps1)
function Check($condition,$message) { if (!$condition) { throw $message } }
function Action([string]$name,[string[]]$parameters=@()) {
    $reply = Invoke-WpfChatAction $name $parameters | ConvertFrom-Json
    if (!$reply.ok) { throw "$name failed: $($reply.error)" }
    $reply.data
}
function Reject([string]$name,[string[]]$parameters) {
    $reply = Invoke-WpfChatAction $name $parameters | ConvertFrom-Json
    Check (!$reply.ok) "Unexpected success for $name"
}
function SelectionJson { ConvertTo-Json -InputObject $drop -Depth 6 -Compress }
function SaveRoster { Write-ChatObject "$MailboxRoot/roster.json" $roster }
try {
    Initialize-ChatMailbox $MailboxRoot
    $a = @{id='ABCD1234';name='Vlad';fingerprint=('A'*64);trusted=$true;online=$true;transfer_status='ready'}
    $b = @{id='1234ABCD';name='Mykola';fingerprint=('B'*64);trusted=$true;online=$false;transfer_status='ready'}
    $roster = @{self_id='FFFFFFFF';self_name='Alex';self_fingerprint=('C'*64);agents=@($a,$b);candidates=@()}
    foreach ($peer in $roster.agents) { Write-ChatObject "$MailboxRoot/trusted/$($peer.id).json" $peer }
    SaveRoster
    $view = Action composer-roster
    foreach ($list in $view.seats,$view.map_seats) {
        Check (($list | Where-Object id -ceq $a.id).transfer_status -ceq 'ready') 'Ready status lost'
        Check (($list | Where-Object id -ceq $b.id).transfer_status -ceq 'offline') 'Offline status lost'
    }
    $source = Join-Path $fixture 'plan.txt'
    [IO.File]::WriteAllText($source,'abc')
    $copy = Join-Path $fixture 'other.txt'
    [IO.File]::WriteAllText($copy,'12345')
    $draft = "$MailboxRoot/composer-draft.json"
    Write-ChatObject $draft @{text='unsent';recipients=@();recovered_id=[guid]::NewGuid().ToString()}
    $before = (Get-FileHash $draft).Hash
    $drop = @{text='';conversation_id=$a.id;recipients=@(
        @{id=$a.id;fingerprint=$a.fingerprint;seat='Влад'}
        @{id=$b.id;fingerprint=$b.fingerprint;seat='Микола'})
        attachments=@(@{Path=$source;Name='plan.txt';Kind='file'},@{Path=$copy;Name='other.txt';Kind='file'})}
    Reject desk-drop (SelectionJson)
    foreach ($bad in 'false',1,$false) {
        $drop.queue_offline = $bad
        Reject desk-drop (SelectionJson)
    }
    $drop.queue_offline = $true
    Reject desk-drop (SelectionJson)
    $drop.offline_ids = $b.id
    Reject desk-drop (SelectionJson)
    $drop.offline_ids = @($b.id,$b.id)
    Reject desk-drop (SelectionJson)
    $drop.offline_ids = @($a.id,$b.id)
    Reject desk-drop (SelectionJson)
    $drop.offline_ids = @($b.id)
    $drop.queue_offline = $false
    Reject desk-drop (SelectionJson)
    $drop.queue_offline = $true
    # Another peer goes offline after confirmation, then the two swap presence.
    $a.online = $false
    SaveRoster
    Reject desk-drop (SelectionJson)
    $b.online = $true
    SaveRoster
    Reject desk-drop (SelectionJson)
    $a.online = $true
    SaveRoster
    Reject desk-drop (SelectionJson)
    $drop.offline_ids = @()
    $drop.queue_offline = $false
    $b.transfer_status = 'blocked'
    SaveRoster
    Reject desk-drop (SelectionJson)
    $b.online = $false
    $drop.offline_ids = @($b.id)
    $drop.queue_offline = $true
    $b.transfer_status = 'ready'
    SaveRoster
    $drop.recipients[1].fingerprint = $a.fingerprint
    Reject desk-drop (SelectionJson)
    $drop.recipients[1].fingerprint = $b.fingerprint
    $drop.recipients[1].seat = 'Влад'
    Reject desk-drop (SelectionJson)
    $drop.recipients[1].seat = 'Микола'
    $drop.conversation_id = $b.id
    Reject desk-drop (SelectionJson)
    $drop.conversation_id = $a.id
    [IO.File]::SetLastWriteTimeUtc("$MailboxRoot/roster.json",[datetime]::UtcNow.AddMinutes(-1))
    Reject desk-drop (SelectionJson)
    Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Rejected group queued a partial send'
    $a.Remove('transfer_status')
    SaveRoster
    Check (((Action composer-roster).map_seats | Where-Object id -ceq $a.id).transfer_status -ceq 'unknown') 'Legacy peer incompatible'
    $id = (Action desk-drop (SelectionJson)).id
    Check ($id.Substring(14,4) -ceq '8ad0') 'Missing AirDrop UUID marker for received media'
    $journal = "$MailboxRoot/deliveries/$id.json"
    $record = Read-ChatObject $journal
    Check (($record.targets.id -join ',') -ceq "$($a.id),$($b.id)" -and $record.items.Count -eq 2 -and
        $record.targets[1].pin -ceq $b.fingerprint -and $record.targets[0].pin -ceq $a.fingerprint) 'Incorrect group or pins'
    Check ((Get-FileHash $draft).Hash -ceq $before) 'Desk transfer changed the active draft'
    $snapshot = Action ConversationSnapshot
    $bubble = $snapshot.messages | Where-Object id -ceq "sent-$id"
    Check ($bubble.outgoing -and $bubble.conversation_id -ceq 'all' -and $bubble.targets.Count -eq 2 -and
        ($bubble.items.name -join ',') -ceq 'plan.txt,other.txt' -and $bubble.targets[0].file_total -eq 8 -and
        $bubble.targets[0].can_cancel -and $bubble.targets[0].can_pause) 'Missing group bubble, files or actions'
    Check ((ConvertTo-Json $bubble -Depth 6) -notmatch 'local_sources|fingerprint|sha256|\\Users\\') 'Private data leaked'
    $marker = "$MailboxRoot/airdrop-pause-$id-$($a.id)"
    Reject airdrop-pause @($id,'FFFFFFFF')
    Reject airdrop-resume @($id,'../bad')
    Reject airdrop-pause @("sent-$id",$a.id)
    foreach ($n in 1..2) { $null = Action airdrop-pause @($id,$a.id) }
    Check ([IO.File]::Exists($marker) -and (Get-Item $marker).Length -eq 0) 'Missing pause marker'
    Check ((Action composer-delivery $id).targets[0].file_phase -ceq 'paused') 'Composer did not see pause'
    $changes = Action ConversationChanges $snapshot.revision
    $targets = ($changes.messages | Where-Object id -ceq "sent-$id").targets
    Check ($changes.delta -and $targets.Count -eq 2 -and $targets[0].id -ceq $a.id -and
        $targets[0].file_phase -ceq 'paused' -and $targets[0].state -ceq 'pending' -and !$targets[0].can_retry -and
        $targets[0].can_cancel -and !$targets[0].can_pause -and $targets[1].id -ceq $b.id -and
        $targets[1].file_phase -ceq 'waiting') 'Pause missing from chat delta or leaked across targets'
    $record.targets[0].file_phase = 'paused'
    $record.targets[0] | Add-Member NoteProperty file_bytes 4
    $record.targets[0] | Add-Member NoteProperty bytes_per_second 9.5
    Write-ChatObject $journal $record
    $paused = ((Action Journal).messages | Where-Object id -ceq "sent-$id").targets[0]
    Check ($paused.bytes_per_second -eq 0 -and $paused.file_bytes -eq 4 -and $paused.file_total -eq 8) 'Paused progress lost'
    $snapshot = Action ConversationSnapshot
    foreach ($n in 1..2) { $null = Action airdrop-resume @($id,$a.id) }
    $changes = Action ConversationChanges $snapshot.revision
    $resumed = ($changes.messages | Where-Object id -ceq "sent-$id").targets[0]
    Check (![IO.File]::Exists($marker) -and $resumed.can_pause -and $resumed.file_phase -ceq 'waiting') 'Resume failed'
    $record.targets[0].state = 'delivered'
    $record.targets[0].file_phase = 'receipt'
    $record.targets[0].file_bytes = 8
    $record.targets[0].bytes_per_second = 0
    $record.targets[1].state = 'pending'
    $record.targets[1] | Add-Member NoteProperty file_error 'remote-dnd'
    Write-ChatObject $journal $record
    Reject airdrop-pause @($id,$a.id)
    $changes = Action ConversationChanges $changes.revision
    $targets = ($changes.messages | Where-Object id -ceq "sent-$id").targets
    Check ($targets[0].state -ceq 'delivered' -and !$targets[0].can_cancel -and !$targets[0].can_pause -and
        $targets[0].file_bytes -eq 8 -and $targets[1].can_retry -and $targets[1].file_error -ceq 'remote-dnd') 'Receipt or DND failure lost'
    $record.targets[1].state = 'failed'
    $record.targets[1].file_error = 'legacy-manifest'
    $record.targets[1] | Add-Member NoteProperty requires_reselection $true
    Write-ChatObject $journal $record
    $failed = ((Action ConversationSnapshot).messages | Where-Object id -ceq "sent-$id").targets[1]
    Check (!$failed.can_retry -and !$failed.can_cancel -and $failed.file_error -ceq 'legacy-manifest') 'Legacy manifest error lost'

    $activeId = [guid]::NewGuid().ToString()
    $progress = @{id=$activeId;sender_id=$a.id;sender_name='Vlad';file_bytes=7;file_total=17;bytes_per_second=5
        phase='receiving';filename='Звіт за квартал.xlsx'}
    $invalid = $progress.Clone()
    $invalid.sender_id = 'BAD00000'
    $invalid.id = [guid]::NewGuid().ToString()
    Write-ChatObject "$MailboxRoot/incoming-progress.json" @{transfers=@($invalid,$progress)}
    $live = (Action IncomingProgress).transfers
    Check ($live.Count -eq 1 -and $live[0].id -ceq $activeId -and $live[0].conversation_id -ceq $a.id -and
        $live[0].filename -ceq $progress.filename -and $live[0].file_name -ceq $progress.filename -and
        $live[0].file_bytes -eq 7 -and $live[0].file_total -eq 17 -and $live[0].bytes_per_second -eq 5) 'Incoming chat filename or progress missing'
    # Run the actual IPC projection with a synthetic wire progress event.
    $wire = [pscustomobject]@{sample=@{direction='incoming';id=$activeId;sender_id=$a.id;phase='receiving'
        filename=$progress.filename;completed=7L;total=17L;bytes_per_second=5.0;anonymous=$false}}
    $wire | Add-Member ScriptMethod File2Progress { $this.sample }
    $ctx = @{Peer=$wire;Bindings=@{}}
    $ctx.Bindings[$a.id] = $a
    Update-ChatFileProgress $MailboxRoot $ctx
    $projected = (Action IncomingProgress).transfers[0]
    Check ($projected.filename -ceq $progress.filename -and $projected.file_name -ceq $progress.filename -and
        $projected.conversation_id -ceq $a.id) 'IPC projection lost the real filename'
    $progress.filename = 'C:\private\document.txt'
    Write-ChatObject "$MailboxRoot/incoming-progress.json" @{transfers=@($progress)}
    $live = (Action IncomingProgress).transfers[0]
    Check (!$live.filename -and !$live.file_name) 'Incoming progress exposed a path'
    [IO.File]::SetLastWriteTimeUtc("$MailboxRoot/incoming-progress.json",[datetime]::UtcNow.AddMinutes(-1))
    Check (!(Action IncomingProgress).transfers.Count) 'Stale incoming progress'
    $message = @{id=$activeId;sender_id=$a.id;sender_name='Vlad';text='';attachments=@(@{name='Звіт за квартал.xlsx';size=17;directory=$false})}
    Write-ChatObject "$MailboxRoot/inbox/$activeId.json" $message
    $received = (Action ConversationSnapshot).messages | Where-Object id -ceq $activeId
    Check (!$received.outgoing -and $received.items[0].name -ceq $message.attachments[0].name -and
        $received.items[0].size -eq 17 -and !$received.targets.Count) 'Incoming bubble missed completed file'

    # A legacy single-desk request has no offline_ids field.
    $single = $drop.Clone()
    $single.Remove('offline_ids')
    $single.recipients = @($drop.recipients[1])
    $single.conversation_id = $b.id
    $singleId = (Action desk-drop (ConvertTo-Json $single -Depth 6 -Compress)).id
    Check ((Action composer-delivery $singleId).targets[0].id -ceq $b.id -and
        (Get-FileHash $draft).Hash -ceq $before) 'Legacy single-desk consent or draft preservation failed'

    $ordinary = @{text='regular file';conversation_id=$a.id;recipients=@(@{id=$a.id;fingerprint=$a.fingerprint})
        attachments=@($drop.attachments[0])}
    $ordinaryId = (Action composer-send (ConvertTo-Json $ordinary -Depth 5 -Compress)).id
    $ordinaryPath = "$MailboxRoot/deliveries/$ordinaryId.json"
    $sent = Read-ChatObject $ordinaryPath
    $sent.targets[0].file_phase = 'sending'
    $sent.targets[0] | Add-Member NoteProperty file_bytes 2
    $sent.targets[0] | Add-Member NoteProperty bytes_per_second 1.5
    Write-ChatObject $ordinaryPath $sent
    $live = ((Action ConversationSnapshot).messages | Where-Object id -ceq "sent-$ordinaryId").targets[0]
    Check ($live.file_phase -ceq 'sending' -and $live.file_bytes -eq 2 -and $live.file_total -eq 3 -and
        $live.bytes_per_second -eq 1.5 -and !$live.file_error) 'Ordinary file progress missing'
    foreach ($phase in 'saving','receipt') {
        $sent.targets[0].file_phase = $phase
        Write-ChatObject $ordinaryPath $sent
        Reject airdrop-pause @($ordinaryId,$a.id)
        Check (!(Action composer-delivery $ordinaryId).targets[0].can_pause) 'Pause available after upload'
    }
    $sent.targets[0].file_phase = 'sending'
    Write-ChatObject $ordinaryPath $sent
    $null = Action composer-cancel @($ordinaryId,$a.id)
    Check ([IO.File]::Exists("$MailboxRoot/attempts/$ordinaryId.$($a.id).0.cancel")) 'Cancel did not target the recipient'
    $sent.targets[0].state = 'cancelled'
    Write-ChatObject $ordinaryPath $sent
    $cancelled = ((Action Journal).messages | Where-Object id -ceq "sent-$ordinaryId").targets[0]
    Check ($cancelled.state -ceq 'cancelled' -and $cancelled.can_retry -and !$cancelled.can_cancel) 'Cancelled upload missing'
    $null = Action composer-retry @($ordinaryId,$a.id)
    Check ([IO.File]::Exists("$MailboxRoot/attempts/$ordinaryId.$($a.id).0.retry")) 'Retry lost original UUID'
    $legacyId = [guid]::NewGuid().ToString()
    Write-ChatObject "$MailboxRoot/deliveries/$legacyId.json" @{id=$legacyId;attachment_name='legacy.txt';attachment_size=8
        targets=@(@{id=$a.id;name=$a.name;state='pending';file_total=8})}
    $legacy = (Action composer-delivery $legacyId).targets[0]
    Check (!$legacy.can_cancel -and !$legacy.can_pause) 'Legacy staged attachment exposed unsupported controls'
    Reject airdrop-pause @($legacyId,$a.id)
    Reject composer-cancel @($legacyId,$a.id)
    $ordinary.attachments = @()
    $textId = (Action composer-send (ConvertTo-Json $ordinary -Depth 5 -Compress)).id
    $plain = (Action composer-delivery $textId).targets[0]
    Check (!$plain.can_cancel -and !$plain.can_pause) 'Text message exposed file actions'
    Reject airdrop-pause @($textId,$a.id)
    'PASS: AirDrop chat bubbles, group consent, pins, pause/resume, filenames, progress and recipient actions'
} finally {
    $path = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($path) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($path) -cmatch '^wpf-airdrop-[0-9a-f-]{36}$' -and [IO.Directory]::Exists($path)) {
        [IO.Directory]::Delete($path,$true)
    }
}
