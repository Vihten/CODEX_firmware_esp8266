#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('attention-' + [guid]::NewGuid())
$MailboxRoot = Join-Path $fixture mailbox
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $MailboxRoot
. (Join-Path $PSScriptRoot wpf/Bridge.ps1)

function Check($condition,$message) { if (!$condition) { throw $message } }
function Action($action,$draft) {
    $argsJson = @()
    if ($draft) { $argsJson += ConvertTo-Json $draft -Depth 5 -Compress }
    Invoke-WpfChatAction $action $argsJson | ConvertFrom-Json
}
function Get-WpfControllerEndpoint { @{Device='112233'} }
function Get-ChatBoardBoot($root,$context,$target) { $context.Boot='0123456789abcdef'; $context.Device='112233' }
function Invoke-ChatRest($context,$operation,$uuid,$to,$body) {
    Check ($operation -ceq 'send' -and $to -ceq 'board' -and $uuid -ceq $parent -and $body.Equals($draft.text)) 'Wrong board send'
    @{ok=$true}
}
function Send-ChatPeerMessage($runtime,$to,$uuid,$text) {
    $calls.Add(@{id=$uuid;to=$to;text=$text})
    if ($script:drop -and $uuid -cne $parent) { throw 'Lost receipt' }
    $uuid
}
function BoardReceipt($state,$age=0) {
    $record = Read-ChatObject "$MailboxRoot/deliveries/$parent.json"
    $boardTarget = $record.targets | Where-Object id -ceq board
    $boardTarget.state = $state
    if ($state -ceq 'delivered') {
        $boardTarget | Add-Member NoteProperty acknowledged ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $age)
    }
    Write-ChatObject "$MailboxRoot/board-attempts/$parent.json" @{id=$parent;digest=$record.digest;targets=@($boardTarget)}
}
try {
    Initialize-ChatMailbox $MailboxRoot
    $peer = @{id='ABCD1234';name='Alex';fingerprint=('A'*64);online=$true;trusted=$true}
    $other = @{id='1234ABCD';name='Other';fingerprint=('B'*64);online=$true;trusted=$true}
    $board = @{id='board';online=$true}
    $roster = @{self_id='FFFFFFFF';self_name='Me';self_fingerprint=('C'*64);agents=@($peer,$other,$board);candidates=@()}
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    foreach ($r in $peer,$other) { Write-ChatObject "$MailboxRoot/trusted/$($r.id).json" $r }
    $ctx = @{Client=$roster.self_id;Peer=@{Pin=$roster.self_fingerprint};Bindings=@{ABCD1234=$peer;'1234ABCD'=$other}
        Online=@{ABCD1234=$true;'1234ABCD'=$true};SeparateBoard=$true}
    $ctx.Peer | Add-Member ScriptMethod AuthenticatedRelease { param($id,$pin)
        Check ($id -ceq $peer.id -and $pin -ceq $peer.fingerprint) 'Wrong release probe binding'
        $script:release
    }
    $ctx.Peer | Add-Member ScriptMethod SendBoardNotice { param($id,$pin,$uuid,$body)
        Check ($pin -ceq $peer.fingerprint) 'Lost notice pin'
        Send-ChatPeerMessage $this $id $uuid $body
    }
    $script:release = '20261208161501'
    $calls = [Collections.Generic.List[object]]::new()
    $sep = [string][char]0x2063
    $anon = $sep + '⟦a⟧' + $sep
    $urgent = $sep + '⟦u⟧' + $sep
    $marker = $sep + '⟦b⟧' + $sep + 'Зверніть увагу на табло'
    $lf = [char]10
    $draft = @{recipients=@($board,$peer);attention_recipients=@($peer);text=$anon+$urgent+'First'+$lf+'Second'}
    Check ((Action composer-save $draft).ok -and (Action composer-load).data.attention_recipients[0].fingerprint -ceq $peer.fingerprint) 'Lost draft selection'
    foreach ($bad in @(@{id=$roster.self_id;fingerprint=$roster.self_fingerprint},@{id=$peer.id;fingerprint=$other.fingerprint},$board)) {
        $draft.attention_recipients = @($bad)
        Check (!(Action composer-send $draft).ok) 'Invalid attention selection queued'
    }
    $draft.attention_recipients = @($peer,$peer)
    Check (!(Action composer-send $draft).ok) 'Accepted duplicate'
    $draft.attention_recipients = @($peer)
    $draft.recipients = @($peer)
    Check (!(Action composer-send $draft).ok) 'Accepted attention without board'
    $draft.recipients = @($board,$peer)
    [IO.File]::SetLastWriteTimeUtc("$MailboxRoot/roster.json",[datetime]::UtcNow.AddMinutes(-1))
    Check (!(Action composer-send $draft).ok) 'Accepted stale roster'
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    $result = Action composer-send $draft
    Check $result.ok $result.error
    $parent = $result.data.id
    Send-ChatOutbox $MailboxRoot $ctx
    Check ($calls.Count -eq 1 -and $calls[0].id -ceq $parent -and $calls[0].text.Equals($draft.text)) 'Ordinary message suppressed or modified'
    BoardReceipt failed
    Send-ChatOutbox $MailboxRoot $ctx
    Check ($calls.Count -eq 1 -and (Test-Path "$MailboxRoot/failed/$parent.json")) 'Notice released on board failure'
    Request-ChatRecipientRetry $MailboxRoot $parent board
    Receive-ChatRetryRequests $MailboxRoot $ctx ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
    $boardDraft = Read-ChatObject "$MailboxRoot/outbox/$parent.json"
    $record = Read-ChatObject "$MailboxRoot/deliveries/$parent.json"
    Send-ChatBoardDraft $MailboxRoot $ctx $boardDraft $record
    $progress = Read-ChatObject "$MailboxRoot/board-attempts/$parent.json"
    Check ($progress.targets[0].state -ceq 'delivered' -and $progress.targets[0].acknowledged -gt 0) 'Board ACK missing release timestamp'
    $script:drop = $true
    Send-ChatOutbox $MailboxRoot $ctx
    $record = Read-ChatObject "$MailboxRoot/deliveries/$parent.json"
    $noticeId = $record.attention.id
    Check ($noticeId -cne $parent -and $calls.Count -eq 2 -and $calls[1].id -ceq $noticeId -and
        $calls[1].to -ceq $peer.id -and $calls[1].text.Equals($marker)) 'Incorrect attention envelope'
    $record.attention.targets[0].retry = 0
    Write-ChatObject "$MailboxRoot/deliveries/$parent.json" $record
    $script:drop = $false
    Send-ChatOutbox $MailboxRoot ($ctx.Clone())
    Send-ChatOutbox $MailboxRoot $ctx
    Check ($calls.Count -eq 3 -and $calls[2].id -ceq $noticeId -and !(Test-Path "$MailboxRoot/outbox/$parent.json")) 'Retry did not converge on the same notice'
    $draft.recipients = @($board)
    $parent = (Action composer-send $draft).data.id
    BoardReceipt delivered
    $ctx.Bindings[$peer.id] = $other
    Send-ChatOutbox $MailboxRoot $ctx
    Check ($calls.Count -eq 3) 'Notice redirected after pin change'
    $ctx.Bindings[$peer.id] = $peer
    $parent = (Action composer-send $draft).data.id
    BoardReceipt delivered 61
    Send-ChatOutbox $MailboxRoot $ctx
    Check ($calls.Count -eq 3 -and !(Test-Path "$MailboxRoot/outbox/$parent.json")) 'Late board ACK replay released stale notice'
    Check ((Get-ChatBoardNoticeText).Equals($marker)) 'IPC notice differs from wire contract'
    $script:release = '20261208161500'
    $parent = (Action composer-send $draft).data.id
    BoardReceipt delivered
    Send-ChatOutbox $MailboxRoot $ctx
    Check ($calls.Count -eq 3 -and !(Test-Path "$MailboxRoot/outbox/$parent.json")) 'Old release received a notice'
    $script:release = '-'
    $parent = (Action composer-send $draft).data.id
    BoardReceipt delivered
    Send-ChatOutbox $MailboxRoot $ctx
    Check ($calls.Count -eq 3 -and (Test-Path "$MailboxRoot/outbox/$parent.json")) 'Unknown release escaped gate'
    $record = Read-ChatObject "$MailboxRoot/deliveries/$parent.json"
    $record.attention.targets[0].retry = 0
    Write-ChatObject "$MailboxRoot/deliveries/$parent.json" $record
    $script:release = '20261208161502'
    Send-ChatOutbox $MailboxRoot $ctx
    Check ($calls.Count -eq 4 -and !(Test-Path "$MailboxRoot/outbox/$parent.json")) 'Updated release missed pending notice'
    $incoming = @{id=[guid]::NewGuid().ToString();text=$marker;sender_id=$peer.id;sender_name=$peer.name}
    Write-ChatObject "$MailboxRoot/inbox/$($incoming.id).json" $incoming
    $ticket = [guid]::NewGuid().ToString()
    [void][IO.Directory]::CreateDirectory("$MailboxRoot/unread")
    [IO.File]::WriteAllText("$MailboxRoot/unread/$ticket.json",'')
    $unread = Get-UnreadJournalIds
    Check ($unread.Count -eq 1 -and $unread.ContainsKey($ticket)) 'Pending notice or historical unread ticket miscounted'
    'PASS board attention selection, board gating, independent content, pinning and durable retry'
} finally {
    if ([IO.Directory]::Exists($fixture) -and [IO.Path]::GetDirectoryName($fixture) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($fixture) -match '^attention-[0-9a-f-]{36}$') { [IO.Directory]::Delete($fixture,$true) }
}
