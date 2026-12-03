#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('wpf-conversation-' + [guid]::NewGuid())
$MailboxRoot = Join-Path $fixture 'mailbox'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $MailboxRoot
. (Join-Path $PSScriptRoot wpf/Bridge.ps1)
function Action([string]$name,[string[]]$parameters=@()) {
    $result = Invoke-WpfChatAction $name $parameters | ConvertFrom-Json
    if (!$result.ok) { throw "$name failed: $($result.error)" }
    $result.data
}
function Check($condition,$message) { if (!$condition) { throw $message } }
try {
    Initialize-ChatMailbox $MailboxRoot
    $peer = @{id='ABCD1234';name='Alex';fingerprint=('A'*64);online=$true;trusted=$true}
    $other = @{id='1234ABCD';name='Alex';fingerprint=('B'*64);online=$false;trusted=$true}
    $roster = @{self_id='FFFFFFFF';self_name='Me';self_fingerprint=('C'*64);agents=@($peer,$other);candidates=@()}
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    foreach ($r in $roster.agents) { Write-ChatObject "$MailboxRoot\trusted\$($r.id).json" $r }
    $fixtureSeats = (Action composer-roster).seats
    Check (@($fixtureSeats | Where-Object {$_.enabled -and $_.name -ceq 'Alex' -and $_.color -cmatch '^#[A-Fa-f0-9]{6}$'}).Count -eq 2) 'Dynamic roster lost two distinct bindings sharing a display name'
    Check ((Action ConversationEnsure '["ABCD1234"]').id -ceq $peer.id) 'Empty direct thread not persisted'
    Check ((Action ConversationEnsure 'all').id -ceq 'all') 'Group thread not persisted'
    $roster.agents=@($other)
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    Check ((Action ConversationSnapshot).conversations.id -ccontains $peer.id) 'Saved empty thread lost after roster change'
    $roster.agents=@($peer,$other)
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    $file = Join-Path $fixture 'test.txt'
    [IO.File]::WriteAllText($file,'contents')
    $folder = Join-Path $fixture 'tree'
    [void][IO.Directory]::CreateDirectory($folder)
    $draft=@{text='caption';conversation_id='all';recipients=@($peer);attachments=@(
        @{Path=$file;Name='test.txt';Kind='file'},@{Path=$folder;Name='tree';Kind='folder'})}
    $json = ConvertTo-Json $draft -Depth 5 -Compress
    $null = Action composer-save $json
    Check ((Action composer-load).conversation_id -ceq 'all') 'Draft lost group selection'
    $sent = (Action composer-send $json).id
    Check ($sent.Substring(14,4) -ceq '8a11') 'Group send missing UUID discriminator'
    [IO.File]::Delete("$MailboxRoot\outbox\$sent.json")
    $record = Read-ChatObject "$MailboxRoot\deliveries\$sent.json"
    $record.targets[0].state='delivered'
    Write-ChatObject "$MailboxRoot\deliveries\$sent.json" $record
    $incoming = @{id=$sent;sender_id=$peer.id;sender_name=$peer.name;text='broadcast'}
    Write-ChatObject "$MailboxRoot\inbox\$sent.json" $incoming
    Check ((Action InboxNext).message.conversation_id -ceq 'all') 'Toast misrouted broadcast'
    $null = Action InboxShown $sent
    $direct=[guid]::NewGuid().ToString()
    $incoming.id=$direct
    Write-ChatObject "$MailboxRoot\inbox\$direct.json" $incoming
    $snap = Action ConversationSnapshot
    $out = $snap.messages | Where-Object outgoing
    Check ($out.conversation_id -ceq 'all' -and $out.items.Count -eq 2 -and $out.targets[0].state -ceq 'delivered') 'Sent file history incomplete'
    $snapshotJson = $snap | ConvertTo-Json -Depth 12 -Compress
    Check (!$snapshotJson.Contains($fixture.Replace('\','\\')) -and $snapshotJson -notmatch '"(?:local_sources|path)"\s*:') 'Snapshot leaked local source paths'
    Check ((Action ItemPath @("sent-$sent",'0')).path -ceq $file) 'Durable outgoing file action failed'
    Check ((Action ItemPath @("sent-$sent",'1')).path -ceq $folder) 'Durable outgoing folder action failed'
    [IO.File]::AppendAllText($file,'changed')
    Check (!(Invoke-WpfChatAction ItemPath @("sent-$sent",'0') | ConvertFrom-Json).ok) 'Changed outgoing file accepted'
    Check (!(Invoke-WpfChatAction composer-retry @($sent,$peer.id) | ConvertFrom-Json).ok) 'Delivered target allowed retry'
    Check ($snap.unread_count -eq 2 -and ($snap.conversations | Where-Object id -ceq 'all').unread -eq 1) 'Group unread count incorrect'
    $null = Action MarkRead $sent
    $snap=Action ConversationSnapshot
    Check ($snap.unread_count -eq 1 -and ($snap.conversations | Where-Object id -ceq $peer.id).unread -eq 1) 'Mark read crossed a conversation'
    Check ((Action UnreadCount).count -eq 1) 'Tray unread count mismatch'
    $draft.attachments=@()
    $draft.conversation_id=$peer.id
    $directSent=(Action composer-send (ConvertTo-Json $draft -Depth 5 -Compress)).id
    Check ($directSent.Substring(14,1) -ceq '4') 'Direct send used broadcast discriminator'
    Write-ChatObject "$MailboxRoot\incoming-progress.json" @{transfers=@(@{id=$sent;sender_id=$peer.id})}
    Check ((Action IncomingProgress).transfers[0].conversation_id -ceq 'all') 'Incoming transfer lost its group'
    Check ((Get-WpfConversationId $directSent @('board',$peer.id)) -ceq $peer.id) 'Supplemental board changed direct thread'
    $path="$MailboxRoot\deliveries\$sent.json"
    $record.PSObject.Properties.Remove('local_sources')
    Write-ChatObject $path $record
    $oldRow=(Action ConversationSnapshot).messages | Where-Object id -ceq "sent-$sent"
    Check (!$oldRow.items[0].key -and !(Invoke-WpfChatAction ItemPath @("sent-$sent",'0') | ConvertFrom-Json).ok) 'Legacy outgoing item gained a path'
    $privateFile=Get-Item -LiteralPath "$MailboxRoot\roster.json"
    $sources=@(@{Path=$privateFile.FullName;Name='test.txt';Kind='file';size=$privateFile.Length;mtime=$privateFile.LastWriteTimeUtc.Ticks})
    $record | Add-Member NoteProperty local_sources $sources
    $record.items=@($record.items[0])
    $record.digest=Get-ChatDraftDigest @{sources=$sources;text=$record.text;recipient_ids=@($peer.id)}
    Write-ChatObject $path $record
    Check (!(Invoke-WpfChatAction ItemPath @("sent-$sent",'0') | ConvertFrom-Json).ok) 'Mailbox path accepted as an outgoing action'
    $legacy=[guid]::NewGuid().ToString()
    Write-ChatObject "$MailboxRoot\failed\$legacy.json" @{id=$legacy;text='old';recipient_ids=@($peer.id)}
    Check (((Action ConversationSnapshot).messages | Where-Object id -ceq "sent-$legacy").can_recover) 'Missing legacy recovery action'
    Check ((Action composer-recover-id $legacy).recovered_id -ceq $legacy) 'Recovered the wrong failed message'
    $null = Action composer-clear
    $board = @{id='board';fingerprint='';online=$true}
    $extra = @{id='12345678';name='Sasha';fingerprint=('D'*64);online=$true;trusted=$true}
    Write-ChatObject "$MailboxRoot/trusted/$($extra.id).json" $extra
    $roster.agents=@($peer,$other,$extra,$board)
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    $deskRoster = (Action composer-roster).map_seats
    Check ($deskRoster.Count -eq 8 -and !($deskRoster | Where-Object name -ceq 'Олексій').enabled) 'Ambiguous desk enabled'
    $other.name='Nestor'
    Write-ChatObject "$MailboxRoot/trusted/$($other.id).json" $other
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    $desks = (Action composer-roster).map_seats
    foreach ($entry in @(@('Олексій',$peer),@('Нестор',$other))) {
        $desk = $desks | Where-Object name -ceq $entry[0]
        Check ($desk.enabled -and $desk.id -ceq $entry[1].id -and $desk.fingerprint -ceq $entry[1].fingerprint) 'Incorrect desk alias binding'
    }
    function Get-WpfControllerEndpoint { @{Device='AABBCC'} }
    $alex = @{seat='Олексій';id=$peer.id;fingerprint=$peer.fingerprint}
    $nestor = @{seat='Нестор';id=$other.id;fingerprint=$other.fingerprint}
    foreach ($case in @(
        @{conversation_id='';recipients=@($alex,$nestor)}
        @{conversation_id='board';recipients=@($board)}
        @{conversation_id='';recipients=@($alex,$board)}
        @{conversation_id='all';recipients=@($alex,$nestor,$extra)}
    )) {
        $case.text='map selection'
        $json=ConvertTo-Json $case -Depth 5 -Compress
        $null=Action composer-save $json
        $loaded=Action composer-load
        Check (($loaded.recipients.id -join ',') -ceq ($case.recipients.id -join ',') -and
            $loaded.recipients[0].seat -ceq $case.recipients[0].seat) 'Draft lost selected bindings'
        $id=(Action composer-send $json).id
        $msg=Read-ChatObject "$MailboxRoot/outbox/$id.json"
        $delivery=Read-ChatObject "$MailboxRoot/deliveries/$id.json"
        Check (($msg.recipient_ids -join ',') -ceq ($case.recipients.id -join ',') -and
            ($delivery.targets.id -join ',') -ceq ($case.recipients.id -join ',')) 'Map send changed the recipient set'
        Check (($id.Substring(14,4) -ceq '8a11') -eq ($case.conversation_id -ceq 'all')) 'Wrong map broadcast discriminator'
        foreach ($target in $delivery.targets) {
            if ($target.id -ceq 'board') { Check ($target.device -ceq 'AABBCC') 'Board missing pinned device' }
            else { Check ($target.pin -ceq ($case.recipients | Where-Object id -ceq $target.id).fingerprint) 'Missing delivery pin' }
        }
    }
    $legacyDraft=@{version=1;text='old map';recipients=@($peer,$other)}
    Write-ChatObject "$MailboxRoot/composer-draft.json" $legacyDraft
    $loaded=Action composer-load
    Check (!$loaded.conversation_id -and ($loaded.recipients.id -join ',') -ceq ($legacyDraft.recipients.id -join ',')) 'Lost historical map draft'
    $before=@(Get-ChildItem "$MailboxRoot/outbox/*.json").Count
    $extra.name='Alex'
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    foreach ($bad in @(
        @{text='ambiguous after selection';recipients=@($alex)}
        @{text='stale pin';recipients=@(@{id=$other.id;fingerprint=$peer.fingerprint})}
        @{text='wrong direct draft';conversation_id=$peer.id;recipients=@($nestor)}
    )) {
        Check (!(Invoke-WpfChatAction composer-send @((ConvertTo-Json $bad -Depth 5 -Compress)) | ConvertFrom-Json).ok) 'Unsafe map send accepted'
    }
    Check (@(Get-ChildItem "$MailboxRoot/outbox/*.json").Count -eq $before) 'Rejected selection reached outbox'
    'PASS dynamic pinned roster, persistent direct/group history, unread, toast routing, local file actions and legacy recovery'
} finally {
    if ([IO.Directory]::Exists($fixture) -and [IO.Path]::GetDirectoryName($fixture) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($fixture) -match '^wpf-conversation-[0-9a-f-]{36}$') { [IO.Directory]::Delete($fixture,$true) }
}
