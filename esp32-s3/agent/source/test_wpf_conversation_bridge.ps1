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
    & {
        $MailboxRoot = Join-Path $fixture 'startup'
        Initialize-ChatMailbox $MailboxRoot
        $stage = Join-Path $MailboxRoot 'wpf-pending'
        [void][IO.Directory]::CreateDirectory("$stage/outbox")
        $ctx = @{Client='FFFFFFFF';Bindings=@{ABCD1234=@{name='Alex';fingerprint=('A'*64)}}}
        $ids = @{}
        foreach ($case in 'invalid','conflict','failed','draft','ready','journal') {
            $id = $ids[$case] = [guid]::NewGuid().ToString()
            $msg = @{id=$id;recipient_ids=@('ABCD1234');text=$case}
            Write-ChatObject "$stage/outbox/$id.json" $msg
            if ($case -eq 'draft') {
                Write-ChatObject "$MailboxRoot/composer-draft.json" @{text='unsent';sending_id=$id}
                continue
            }
            $record = New-ChatDelivery $ctx $msg $false
            if ($case -eq 'invalid') { $record.digest='wrong' }
            Write-ChatObject "$stage/$id.ready" $record
            if ($case -eq 'failed') { Write-ChatObject "$MailboxRoot/failed/$id.json" $msg }
            if ($case -eq 'conflict') { $record.targets[0].pin='B'*64 }
            if ($case -in 'conflict','journal') { Write-ChatObject "$MailboxRoot/deliveries/$id.json" $record }
        }
        $draftHash = (Get-FileHash "$MailboxRoot/composer-draft.json").Hash
        $busy = [IO.File]::Open("$stage/writer.lock",'OpenOrCreate','ReadWrite','None')
        try { . (Join-Path $PSScriptRoot wpf/Bridge.ps1) } finally { $busy.Dispose() }
        Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Startup ignored writer lock'
        . (Join-Path $PSScriptRoot wpf/Bridge.ps1)
        foreach ($case in 'ready','journal') {
            $id = $ids[$case]
            Check ((Read-ChatObject "$MailboxRoot/outbox/$id.json").text -ceq $case -and
                (Read-ChatObject "$MailboxRoot/deliveries/$id.json").targets[0].pin -ceq ('A'*64) -and
                ![IO.File]::Exists("$stage/$id.ready")) 'Committed publication was not finished at bridge load'
        }
        Check (@(Get-ChildItem "$MailboxRoot/outbox").Count -eq 2) 'Uncommitted or conflicting publication escaped staging'
        [IO.File]::Delete("$MailboxRoot/outbox/$($ids.ready).json")
        . (Join-Path $PSScriptRoot wpf/Bridge.ps1)
        Check (@(Get-ChildItem "$MailboxRoot/outbox").Count -eq 1 -and
            [IO.File]::Exists("$stage/outbox/$($ids.draft).json") -and
            (Get-FileHash "$MailboxRoot/composer-draft.json").Hash -ceq $draftHash) 'Startup retried a delivery or touched the draft'
        $lock = Open-WpfWriterLock $stage
        try { Sync-WpfPublications $stage } finally { $lock.Dispose() }
        foreach ($case in 'invalid','conflict','failed') {
            Check ([IO.File]::Exists("$stage/outbox/$($ids[$case]).json") -and
                ![IO.File]::Exists("$MailboxRoot/outbox/$($ids[$case]).json")) 'Unresolved message deleted or published'
        }
    }
    Initialize-ChatMailbox $MailboxRoot
    $acl = [IO.Directory]::GetAccessControl($MailboxRoot)
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    Check ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Equals($sid) -and $acl.AreAccessRulesProtected) 'Mailbox is not private to the installing user'
    $marker = Join-Path $MailboxRoot 'reinstall-test.txt'
    [IO.File]::WriteAllText($marker,'preserved')
    Initialize-ChatMailbox $MailboxRoot
    Check ([IO.File]::ReadAllText($marker) -ceq 'preserved') 'Mailbox initialization changed existing user data'
    foreach ($actionName in 'composer-roster','edge-roster') {
        $cold = Action $actionName
        Check (!$cold.ready -and !@($cold.seats | Where-Object enabled).Count -and $cold.map_seats.Count -gt 0) 'First launch must tolerate a missing roster without enabling recipients'
    }
    & {
        $endpointFile=Join-Path $fixture 'controller-endpoint.json'
        function Get-WpfControllerEndpoint { Get-ChatEndpoint $endpointFile }
        Check (!(Invoke-WpfChatAction 'board-url' | ConvertFrom-Json).ok) 'Missing controller accepted'
        foreach ($port in 80,8080) {
            $ip=if ($port -eq 80) {'192.168.1.20'} else {'192.168.1.30'}
            Write-ChatObject $endpointFile @{Host=$ip;HttpPort=$port;Device='AABBCC';Account='53197668'}
            $page=Action 'board-url'
            Check ($page.url -ceq "http://${ip}:$port/" -and @($page.psobject.Properties).Count -eq 1) 'Unexpected board URL or fields'
        }
        Write-ChatObject $endpointFile @{Host='other.invalid';HttpPort=80;Device='AABBCC';Account='53197668'}
        Check (!(Invoke-WpfChatAction 'board-url' | ConvertFrom-Json).ok) 'Invalid host accepted'
    }
    $peer = @{id='ABCD1234';name='Alex';fingerprint=('A'*64);online=$true;trusted=$true}
    $other = @{id='1234ABCD';name='Alex';fingerprint=('B'*64);online=$false;trusted=$true}
    $roster = @{self_id='FFFFFFFF';self_name='Me';self_fingerprint=('C'*64);agents=@($peer,$other);candidates=@()}
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    foreach ($r in $roster.agents) { Write-ChatObject "$MailboxRoot\trusted\$($r.id).json" $r }
    $separator = [string][char]0x2063
    $anon = $separator + '⟦a⟧' + $separator
    $urgent = $separator + '⟦u⟧' + $separator
    foreach ($withFile in $false,$true) {
        $id = [guid]::NewGuid().ToString()
        $message = @{id=$id;sender_id=$peer.id;sender_name=$peer.name;sender_fingerprint=$peer.fingerprint;text=$urgent+'Hello'}
        if ($withFile) { $message.attachments=@(@{name='notes.txt';size=1;directory=$false}) }
        Write-ChatObject "$MailboxRoot/inbox/$id.json" $message
        Check ((Action InboxNext).message.can_reply) 'Trusted urgent popup lost reply'
        $message.text = $urgent + $anon + 'Hello'
        Write-ChatObject "$MailboxRoot/inbox/$id.json" $message
        Check (!(Action InboxNext).message.can_reply) 'Anonymous popup offered reply'
        $null = Action InboxShown $id
        $result = Invoke-WpfChatAction Reply @($id,'reply') | ConvertFrom-Json
        Check (!$result.ok -and !(Get-ChildItem "$MailboxRoot/outbox") -and !(Get-ChildItem "$MailboxRoot/deliveries")) 'Stale anonymous reply escaped'
        $message.text = 'Literal marker in body ' + $anon
        Write-ChatObject "$MailboxRoot/seen/$id.json" $message
        $replyId = (Action Reply @($id,'reply')).id
        $queued = Read-ChatObject "$MailboxRoot/outbox/$replyId.json"
        Check ($queued.text -ceq 'reply' -and $queued.recipient_ids.Count -eq 1 -and $queued.recipient_ids[0] -ceq $peer.id) 'Normal reply lost its destination'
        foreach ($path in "seen/$id","unread/$id","outbox/$replyId","deliveries/$replyId") { [IO.File]::Delete("$MailboxRoot/$path.json") }
    }
    $roster.self_ai_working=$true
    $peer.ai_working=$true
    $other.ai_working=$true
    $other.name='Nestor'
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    $activity=Action composer-roster
    Check ($activity.self_ai_working -and ($activity.seats | Where-Object id -ceq $peer.id).ai_working -and
        ($activity.map_seats | Where-Object id -ceq $peer.id).ai_working -and !($activity.seats | Where-Object id -ceq $other.id).ai_working) 'Active peer missing or offline peer marked active'
    [IO.File]::SetLastWriteTimeUtc("$MailboxRoot/roster.json",[datetime]::UtcNow.AddSeconds(-31))
    $activity=Action composer-roster
    Check (!$activity.self_ai_working -and !$activity.activity_expires_ms -and !($activity.seats | Where-Object ai_working)) 'Stale roster still advertises activity'
    foreach ($change in 'untrusted','conflict','nonboolean','absent') {
        $peer.trusted=$change -ne 'untrusted'
        $roster.candidates=if ($change -eq 'conflict') {@(@{id=$peer.id;fingerprint=$other.fingerprint})} else {@()}
        $peer.ai_working=if ($change -eq 'nonboolean') {'true'} else {$true}
        if ($change -eq 'absent') {$peer.Remove('ai_working')}
        Write-ChatObject "$MailboxRoot/roster.json" $roster
        $activity=Action composer-roster
        Check (!($activity.seats | Where-Object ai_working) -and !($activity.map_seats | Where-Object ai_working)) "Invalid activity accepted for $change"
    }
    $roster.Remove('self_ai_working'); $other.Remove('ai_working'); $other.name='Alex'
    $roster.candidates=@()
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    Check ($null -eq (Action composer-roster).self_ai_working) 'Legacy roster falsely claims self telemetry'
    $pulseArgs=@($peer.id,$peer.fingerprint)
    $null=Action TypingStart $pulseArgs
    $pulse=Read-ChatObject "$MailboxRoot/typing-outgoing.json"
    Check ($pulse.id -ceq $peer.id -and $pulse.fingerprint -ceq $peer.fingerprint) 'Typing pulse lost its destination binding'
    $null=Action TypingStart @($other.id,$peer.fingerprint)
    Check ((Read-ChatObject "$MailboxRoot/typing-outgoing.json").token -ceq $pulse.token) 'Mismatched typing pin accepted'
    $null=[IO.Directory]::CreateDirectory("$MailboxRoot/typing")
    $pulsePath="$MailboxRoot/typing/$($peer.id).json"
    $expiry=[DateTimeOffset]::UtcNow.AddSeconds(4).ToUnixTimeMilliseconds()
    Write-ChatObject $pulsePath @{id=$peer.id;fingerprint=$peer.fingerprint;expires_ms=$expiry}
    Check ((Action TypingSnapshot $pulseArgs).expires_ms -eq $expiry) 'Missing typing expiry'
    Check (!(Action TypingSnapshot @($other.id,$other.fingerprint)).active) 'Typing leaked across peers'
    foreach ($badExpiry in 0,[DateTimeOffset]::UtcNow.AddMinutes(1).ToUnixTimeMilliseconds()) {
        Write-ChatObject $pulsePath @{id=$peer.id;fingerprint=$peer.fingerprint;expires_ms=$badExpiry}
        Check (!(Action TypingSnapshot $pulseArgs).active) 'Invalid typing window accepted'
    }
    # Give the map an unambiguous desk. The offline peer also has a matching pulse.
    $other.name='Nestor'
    Write-ChatObject "$MailboxRoot/trusted/$($other.id).json" $other
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    $expiry=[DateTimeOffset]::UtcNow.AddSeconds(5).ToUnixTimeMilliseconds()
    foreach ($sender in $peer,$other,@{id=$roster.self_id;fingerprint=$roster.self_fingerprint},@{id='all';fingerprint=$peer.fingerprint}) {
        Write-ChatObject "$MailboxRoot/typing/$($sender.id).json" @{id=$sender.id;fingerprint=$sender.fingerprint;expires_ms=$expiry}
    }
    # An unchanged roster can be old while fresh authenticated typing still arrives.
    [IO.File]::SetLastWriteTimeUtc("$MailboxRoot/roster.json",[datetime]::UtcNow.AddMinutes(-2))
    & {
        $reads=@{roster=0}
        function Get-TrustRoster { $reads.roster++; Read-ChatJson (Join-Path $MailboxRoot 'roster.json') }
        $view=Action composer-roster
        Check ($reads.roster -eq 1) 'Typing lookup reread the roster'
        foreach ($rows in $view.seats,$view.map_seats) {
            $typing=@($rows | Where-Object typing_expires_ms)
            Check ($typing.Count -eq 1 -and $typing[0].id -ceq $peer.id -and $typing[0].typing_expires_ms -eq $expiry) 'Wrong typing expiry or identity in roster'
            Check (!@($rows | Where-Object { $null -eq $_.typing_expires_ms }).Count) 'Missing idle expiry'
        }
    }
    Check (!(Action TypingSnapshot @($other.id,$other.fingerprint)).active) 'Offline peer showed typing'
    Check (!(Action TypingSnapshot @('all',$peer.fingerprint)).active) 'Group showed typing'
    foreach ($invalid in @(@{id=$other.id;fingerprint=$peer.fingerprint},@{id=$peer.id;fingerprint=$other.fingerprint})) {
        $invalid.expires_ms=[DateTimeOffset]::UtcNow.AddSeconds(4).ToUnixTimeMilliseconds()
        Write-ChatObject $pulsePath $invalid
        $view=Action composer-roster
        Check (!($view.seats | Where-Object typing_expires_ms) -and !($view.map_seats | Where-Object typing_expires_ms)) 'Mismatched typing pulse accepted'
    }
    $other.name='Alex'
    Write-ChatObject "$MailboxRoot/trusted/$($other.id).json" $other
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    Write-ChatObject $pulsePath @{id=$peer.id;fingerprint=$peer.fingerprint;expires_ms=[DateTimeOffset]::UtcNow.AddSeconds(4).ToUnixTimeMilliseconds()}
    $view=Action composer-roster
    Check (($view.seats | Where-Object id -ceq $peer.id).typing_expires_ms -and !($view.map_seats | Where-Object typing_expires_ms)) 'Ambiguous map desk inherited a typing pulse'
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
    Check (($record.queued_ms -is [long]) -and ([DateTimeOffset]::FromUnixTimeMilliseconds($record.queued_ms).ToUnixTimeSeconds() -eq $record.queued)) 'New delivery lost millisecond queue time'
    $record.queued=1700000000
    $record.queued_ms=1700000000789L
    Write-ChatObject "$MailboxRoot/deliveries/$sent.json" $record
    $full = Action ConversationSnapshot
    $same = Action ConversationChanges $full.revision
    Check ($same.delta -and !$same.messages.Count -and !$same.removed.Count) 'Unchanged history was resent'
    $record.text='Updated'
    Write-ChatObject "$MailboxRoot/deliveries/$sent.json" $record
    $changed = Action ConversationChanges $same.revision
    Check ($changed.delta -and $changed.messages.Count -eq 1 -and $changed.messages[0].text -ceq 'Updated') 'Edited row missing'
    $fallback = Action ConversationChanges $same.revision
    Check (!$fallback.delta -and $fallback.messages.Count -eq $full.messages.Count) 'Stale token must resync'
    [IO.File]::Delete("$MailboxRoot/deliveries/$sent.json")
    $gone = Action ConversationChanges $fallback.revision
    Check ($gone.delta -and $gone.removed[0].id -ceq "sent-$sent") 'Deleted row survived'
    $record.text=($full.messages | Where-Object id -ceq "sent-$sent").text
    Write-ChatObject "$MailboxRoot/deliveries/$sent.json" $record
    $incoming = @{id=$sent;sender_id=$peer.id;sender_name=$peer.name;text='broadcast'}
    Write-ChatObject "$MailboxRoot\inbox\$sent.json" $incoming
    [IO.File]::SetLastWriteTimeUtc("$MailboxRoot/inbox/$sent.json",[DateTimeOffset]::FromUnixTimeMilliseconds(1699999999123L).UtcDateTime)
    Check ((Action InboxNext).message.conversation_id -ceq 'all') 'Toast misrouted broadcast'
    $null = Action InboxShown $sent
    $direct=[guid]::NewGuid().ToString()
    $incoming.id=$direct
    $incoming.attachments=@(@{name='empty.txt';directory=$false;size=0},@{name='folder';directory=$true;size=5000000000L},@{name='older.txt'})
    Write-ChatObject "$MailboxRoot/inbox/$direct.json" $incoming
    [IO.File]::SetLastWriteTimeUtc("$MailboxRoot/inbox/$direct.json",[DateTimeOffset]::FromUnixTimeMilliseconds(1700000000456L).UtcDateTime)
    $toastItems=(Action InboxNext).message.items
    Check (($toastItems[0].size -is [int] -or $toastItems[0].size -is [long]) -and $toastItems[0].size -eq 0 -and $toastItems[1].size -eq 5000000000L -and
        $null -eq $toastItems[2].size) 'Received metadata lost zero, large or unknown byte counts'
    $snap = Action ConversationSnapshot
    $out = $snap.messages | Where-Object outgoing
    Check ($out.conversation_id -ceq 'all' -and $out.items.Count -eq 2 -and $out.targets[0].state -ceq 'delivered') 'Sent file history incomplete'
    Check (($snap.conversations.id -join ',') -ceq "all,$($peer.id),$($other.id),board" -and
        $snap.conversations[0].last_message -is [long] -and $snap.conversations[0].last_message -eq 1700000000789L -and
        $snap.conversations[1].last_message -eq 1700000000456L -and $snap.conversations[2].last_message -eq 0) 'Mixed incoming and outgoing recency ordering incorrect'
    Check (($snap.messages | Where-Object id -ceq $direct).items[1].size -eq 5000000000L) 'Snapshot lost received size'
    Check ($out.items[0].size -eq 8 -and $null -eq $out.items[1].size) 'Outgoing file size or unprepared folder size incorrect'
    $sources=$record.local_sources
    Write-ChatSourceManifest $MailboxRoot @{id=$sent;sources=$sources} $record.digest
    $manifest=Read-ChatObject "$MailboxRoot\attempts\$sent.manifest" 2MB
    Check (($manifest.root_sizes -join ',') -ceq '8,0') 'Manifest lost known empty folder size'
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
    Check (!(Test-Path "$MailboxRoot/read-outgoing/$sent.json")) 'Legacy unpinned sender received a read intent'
    $incoming.sender_fingerprint=$peer.fingerprint
    Write-ChatObject "$MailboxRoot/inbox/$direct.json" $incoming
    $null=Action MarkRead $direct
    $intent=Read-ChatObject "$MailboxRoot/read-outgoing/$direct.json"
    Check ($intent.messageId -ceq $direct -and $intent.senderId -ceq $peer.id -and $intent.senderPin -ceq $peer.fingerprint) 'Read intent lost sender binding'
    [IO.File]::Delete("$MailboxRoot/read-outgoing/$direct.json")
    $null=Action MarkRead $direct
    Check (!(Test-Path "$MailboxRoot/read-outgoing/$direct.json")) 'Repeated visible read recreated consumed intent'
    $null=[IO.Directory]::CreateDirectory("$MailboxRoot/peer-read/$sent")
    $receiptPath="$MailboxRoot/peer-read/$sent/$($peer.id).json"
    $receipt=@{messageId=$sent;readerId=$peer.id;readerPin=$peer.fingerprint;readAtUtc=[datetime]::UtcNow.ToString('o')}
    Write-ChatObject $receiptPath $receipt
    Check ((Action ConversationSnapshot).messages.Where({$_.id -ceq "sent-$sent"})[0].targets[0].read) 'Pinned reader acknowledgement missing'
    foreach ($field in 'messageId','readerId','readerPin','readAtUtc') {
        $bad=$receipt.Clone(); $bad[$field]='invalid'
        Write-ChatObject $receiptPath $bad
        Check (!(Action ConversationSnapshot).messages.Where({$_.id -ceq "sent-$sent"})[0].targets[0].read) "Invalid $field promoted target to read"
    }
    [IO.File]::SetLastWriteTimeUtc("$MailboxRoot/inbox/$direct.json",[DateTimeOffset]::FromUnixTimeMilliseconds(1700000000456L).UtcDateTime)
    $draft.attachments=@()
    $draft.conversation_id=$peer.id
    $directSent=(Action composer-send (ConvertTo-Json $draft -Depth 5 -Compress)).id
    Check ($directSent.Substring(14,1) -ceq '4') 'Direct send used broadcast discriminator'
    Write-ChatObject "$MailboxRoot\incoming-progress.json" @{transfers=@(@{id=$sent;sender_id=$peer.id})}
    Check ((Action IncomingProgress).transfers[0].conversation_id -ceq 'all') 'Incoming transfer lost its group'
    # Anonymous mail is filed under Усі, never under (or counted against) its real sender.
    $anonMark = "$([char]0x2063)$([char]0x27E6)a$([char]0x27E7)$([char]0x2063)"
    $anonId = [guid]::NewGuid().ToString()
    $before = ((Action ConversationSnapshot).conversations | Where-Object id -ceq $peer.id).unread
    Write-ChatObject "$MailboxRoot/inbox/$anonId.json" @{id=$anonId;sender_id=$peer.id;sender_name=$peer.name;sender_fingerprint=$peer.fingerprint;text="${anonMark}secret"}
    $anonSnap = Action ConversationSnapshot
    Check (($anonSnap.messages | Where-Object id -ceq $anonId).conversation_id -ceq 'anon') 'Anonymous message filed under its sender'
    Check (($anonSnap.conversations | Where-Object id -ceq $peer.id).unread -eq $before) 'Anonymous message counted against its sender'
    $anonRow = $anonSnap.conversations | Where-Object id -ceq 'anon'
    Check ($anonRow.unread -eq 1 -and $anonRow.name -ceq 'Анонімні повідомлення' -and $anonRow.kind -ceq 'anonymous') 'Anonymous thread missing'
    Check (!(Invoke-WpfChatAction composer-send (ConvertTo-Json @{text='x';conversation_id='anon';recipients=@();attachments=@()} -Compress) | ConvertFrom-Json).ok) 'Anonymous thread accepted a send'
    Check ((Get-WpfSeatRoster -WithUnread).seats.Where({$_.id -ceq $peer.id})[0].unread -eq $before) 'Anonymous message raised the sender badge'
    [IO.File]::Delete("$MailboxRoot/inbox/$anonId.json")
    Write-ChatObject "$MailboxRoot\incoming-progress.json" @{transfers=@(@{id=$directSent;sender_id=$peer.id;sender_name=$peer.name;anonymous=$true})}
    $anonTransfer = (Action IncomingProgress).transfers[0]
    Check ($anonTransfer.conversation_id -ceq 'anon' -and $anonTransfer.sender_name -ceq 'Анонім') 'Anonymous transfer revealed its sender'
    Check ((Get-WpfConversationId $directSent @('board',$peer.id)) -ceq $peer.id) 'Supplemental board changed direct thread'
    $oldDelivery=Read-ChatObject "$MailboxRoot/deliveries/$directSent.json"
    $oldDelivery.PSObject.Properties.Remove('queued_ms')
    $oldDelivery.queued=1700000002
    Write-ChatObject "$MailboxRoot/deliveries/$directSent.json" $oldDelivery
    $legacyReceipt=[guid]::NewGuid().ToString()
    $descriptor=@{name='old.bin';size=42;sha256=('a'*64)}
    Write-ChatObject "$MailboxRoot/inbox/$legacyReceipt.json" @{id=$legacyReceipt;sender_id=$other.id;sender_name='Another';text='';attachment=$descriptor}
    [IO.File]::SetLastWriteTimeUtc("$MailboxRoot/inbox/$legacyReceipt.json",[DateTimeOffset]::FromUnixTimeSeconds(1700000002).UtcDateTime)
    $ordered=Action ConversationSnapshot
    Check (($ordered.conversations.id -join ',') -ceq "$($other.id),$($peer.id),all,board" -and
        $ordered.conversations[1].last_message -eq 1700000002000L) 'Legacy second-precision timestamp or ID tie ordering incorrect'
    Check (((Action ConversationSnapshot).conversations.id -join ',') -ceq ($ordered.conversations.id -join ',')) 'Equal-time order changed between refreshes'
    Check (($ordered.messages | Where-Object id -ceq $legacyReceipt).attachment_size -eq 42) 'Legacy received attachment lost its size'
    $null=Action InboxShown $direct
    Check ((Action InboxNext).message.attachment_size -eq 42) 'Toast lost legacy attachment size'
    $null=Action InboxShown $legacyReceipt
    $path="$MailboxRoot/deliveries/$sent.json"
    $record.PSObject.Properties.Remove('local_sources')
    foreach ($item in $record.items) { $item.PSObject.Properties.Remove('size') }
    foreach ($item in $record.items) { $item.PSObject.Properties.Remove('size') }
    Write-ChatObject $path $record
    $oldRow=(Action ConversationSnapshot).messages | Where-Object id -ceq "sent-$sent"
    Check (!$oldRow.items[0].key -and !(Invoke-WpfChatAction ItemPath @("sent-$sent",'0') | ConvertFrom-Json).ok) 'Legacy outgoing item gained a path'
    Check ($null -eq $oldRow.items[0].size) 'Multi-item transfer total was attributed to one file'
    $queue=Join-Path $MailboxRoot 'read-outgoing'
    foreach ($i in 1..256) {
        [IO.File]::WriteAllText((Join-Path $queue ([guid]::NewGuid().ToString()+'.json')),'{}')
    }
    $overflowId=[guid]::NewGuid().ToString()
    Write-ChatObject "$MailboxRoot/inbox/$overflowId.json" @{id=$overflowId;sender_id=$peer.id;sender_name=$peer.name;sender_fingerprint=$peer.fingerprint;text='overflow'}
    $null=Action MarkRead $overflowId
    Check (@(Get-ChildItem $queue -Filter '*.json').Count -eq 256 -and (Test-Path "$MailboxRoot/read/$overflowId.json")) 'Full receipt queue exceeded cap or blocked local read'
    $privateFile=Get-Item -LiteralPath "$MailboxRoot\roster.json"
    $sources=@(@{Path=$privateFile.FullName;Name='test.txt';Kind='file';size=$privateFile.Length;mtime=$privateFile.LastWriteTimeUtc.Ticks})
    $record | Add-Member NoteProperty local_sources $sources
    $record.items=@($record.items[0])
    $record.digest=Get-ChatDraftDigest @{sources=$sources;text=$record.text;recipient_ids=@($peer.id)}
    Write-ChatObject $path $record
    Check (!(Invoke-WpfChatAction ItemPath @("sent-$sent",'0') | ConvertFrom-Json).ok) 'Mailbox path accepted as an outgoing action'
    $legacy=[guid]::NewGuid().ToString()
    Write-ChatObject "$MailboxRoot\failed\$legacy.json" @{id=$legacy;text='old';recipient_ids=@($peer.id);attachment=$descriptor}
    Check (((Action ConversationSnapshot).messages | Where-Object id -ceq "sent-$legacy").can_recover) 'Missing legacy recovery action'
    Check (((Action Journal).messages | Where-Object id -ceq "sent-$legacy").attachment_size -eq 42) 'Legacy outgoing envelope lost descriptor size'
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
        @{conversation_id='board';board_sound='rise';recipients=@($board)}
        @{conversation_id='';board_sound='pulse';recipients=@($alex,$board)}
        @{conversation_id='all';recipients=@($alex,$nestor,$extra)}
    )) {
        $case.text='map selection'
        $json=ConvertTo-Json $case -Depth 5 -Compress
        $null=Action composer-save $json
        $loaded=Action composer-load
        Check (($loaded.recipients.id -join ',') -ceq ($case.recipients.id -join ',') -and
            $loaded.recipients[0].seat -ceq $case.recipients[0].seat) 'Draft lost selected bindings'
        if ($case.board_sound) { Check ($loaded.board_sound -ceq $case.board_sound) 'Snapshot lost board sound' }
        $id=(Action composer-send $json).id
        $msg=Read-ChatObject "$MailboxRoot/outbox/$id.json"
        $delivery=Read-ChatObject "$MailboxRoot/deliveries/$id.json"
        Check ($msg.text -ceq $case.text -and $msg.board_sound -ceq $case.board_sound) 'Envelope changed text or sound'
        if ($case.board_sound) {
            $peerTarget = $delivery.targets | Where-Object id -ceq $peer.id
            if ($peerTarget) {
                function Send-ChatPeerMessage($runtime,$recipient,$uuid,$body) {
                    Check ($recipient -ceq $peer.id -and $uuid -ceq $id -and $body -ceq $case.text -and !$args.Count) 'Sound leaked into LAN send'
                    return $uuid
                }
                $ctx = @{Peer=@{};Bindings=@{};Online=@{}}
                $ctx.Bindings[$peer.id] = $peer
                $ctx.Online[$peer.id] = $true
                Send-ChatTarget $MailboxRoot $ctx $msg $delivery $peerTarget "$MailboxRoot/deliveries/$id.json" $delivery.queued
                Check ($peerTarget.state -ceq 'delivered') 'Mixed LAN delivery did not receive its receipt'
            }
            $boardTarget = $delivery.targets | Where-Object id -ceq 'board'
            Check ($boardTarget.board_sound -ceq $case.board_sound) 'Journal lost board sound'
            $boardTarget.state = 'failed'
            Write-ChatObject "$MailboxRoot/deliveries/$id.json" $delivery
            [IO.File]::Move("$MailboxRoot/outbox/$id.json","$MailboxRoot/failed/$id.json")
            Request-ChatRecipientRetry $MailboxRoot $id board
            Receive-ChatRetryRequests $MailboxRoot @{} ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
            $retry = Read-ChatObject "$MailboxRoot/outbox/$id.json"
            $retryTarget = (Read-ChatObject "$MailboxRoot/deliveries/$id.json").targets | Where-Object id -ceq 'board'
            Check ($retry.board_sound -ceq $case.board_sound -and $retryTarget.board_sound -ceq $case.board_sound -and
                $retryTarget.state -ceq 'pending') 'Manual retry lost board sound'
            $retry.board_sound = 'bell'
            Check ((Get-ChatDraftDigest $retry) -cne $delivery.digest) 'Digest ignored sound change'
        }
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
    Check ($loaded.board_sound -ceq 'fart' -and !$loaded.conversation_id -and ($loaded.recipients.id -join ',') -ceq ($legacyDraft.recipients.id -join ',')) 'Lost historical map draft'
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
    $incoming.attachment=@{name='zero.txt';size=0;sha256=('a'*64)}
    $legacyFileId=[guid]::NewGuid().ToString()
    Write-ChatObject "$MailboxRoot\failed\$legacyFileId.json" @{id=$legacyFileId;text='old';recipient_ids=@($peer.id);attachment=$incoming.attachment}
    $legacyRow=(Action ConversationSnapshot).messages | Where-Object id -ceq "sent-$legacyFileId"
    Check ($null -ne $legacyRow.attachment_size -and $legacyRow.attachment_size -eq 0) 'Outgoing legacy empty file size lost'
    # Exercise cold parsing and cache reuse without a machine-dependent timing threshold.
    $MailboxRoot = Join-Path $fixture 'bulk'
    Initialize-ChatMailbox $MailboxRoot
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    for ($i=0; $i -lt 100; $i++) {
        $id = [guid]::NewGuid().ToString()
        $json = '{"id":"' + $id + '","sender_id":"ABCD1234","sender_name":"Alex","text":"hello","peers":["board"],"targetNames":["stale"]}'
        [IO.File]::WriteAllText("$MailboxRoot\seen\$id.json",$json)
        $sentId = [guid]::NewGuid().ToString()
        $json = '{"id":"' + $sentId + '","text":"reply","targets":[{"id":"ABCD1234","state":"delivered"}]}'
        [IO.File]::WriteAllText("$MailboxRoot\deliveries\$sentId.json",$json)
    }
    $path = "$MailboxRoot\deliveries\$sentId.json"
    $bytes = $chatUtf8.GetBytes($json)
    $bytes[$json.IndexOf('reply')] = 255
    [IO.File]::WriteAllBytes($path,$bytes)
    $stamp = [IO.File]::GetLastWriteTimeUtc($path)
    $cold = Get-WpfConversationSnapshot
    Check ($cold.messages.Count -eq 199 -and !$script:wpfHistory.versions.ContainsKey($sentId)) 'Invalid UTF-8 cached or displayed'
    $row = $script:wpfHistory.rows[$id]
    Check ($row.conversation_id -ceq 'ABCD1234' -and $row.targetNames[0] -cne 'stale') 'Incoming metadata overrode resolved peer'
    [IO.File]::WriteAllText($path,$json)
    [IO.File]::SetLastWriteTimeUtc($path,$stamp)
    $fixed = Get-WpfConversationSnapshot $cold.revision
    Check ($fixed.delta -and $fixed.messages.Count -eq 1 -and $fixed.messages[0].id -ceq "sent-$sentId") 'Failed parse was not retried in isolation'
    Check ([object]::ReferenceEquals($row,$script:wpfHistory.rows[$id])) 'Unchanged bulk row rebuilt'
    $rejected = $false
    try { $null = Read-JournalObject $path ($bytes.Length-1) } catch { $rejected = $_.Exception.Message -eq 'Mailbox record too large' }
    Check $rejected 'Journal byte limit bypassed'
    'PASS dynamic pinned roster, persistent direct/group history, unread, toast routing, local file actions and legacy recovery'
} finally {
    if ([IO.Directory]::Exists($fixture) -and [IO.Path]::GetDirectoryName($fixture) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($fixture) -match '^wpf-conversation-[0-9a-f-]{36}$') { [IO.Directory]::Delete($fixture,$true) }
}
