#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('board-display-' + [guid]::NewGuid())
function Check($condition,$reason) { if (!$condition) {throw $reason} }
function Get-ChatBoardBoot($root,$ctx,$target) { $ctx.Device='EB2198'; $ctx.Boot='0000000000000001' }
function Invoke-ChatRest($ctx,$op,$uuid) {
    if ($op -ceq 'send') {
        $posts.Add($uuid)
        return @{ok=$true;displayed_ids=@($uuid)}
    }
    if ($op -ceq 'roster') {
        $script:polls++
        if ($script:pollFailure) {throw 'Fixture rejected roster signature'}
        return $script:roster
    }
    throw "Unexpected operation $op"
}
function Send-FixtureDraft($ctx) {
    $msg=@{id=[guid]::NewGuid().ToString();text='fixture';recipient_ids=@('board')}
    $record=New-ChatDelivery $ctx $msg
    Send-ChatBoardDraft $root $ctx $msg $record
    Check ($ctx.PendingDisplayChimes.ContainsKey($msg.id) -and !$ctx.ChimeQueue.Count) 'POST receipt alone must not dispatch'
    return $msg
}
function Poll-Display($ctx,$roster) {
    $script:roster=$roster
    $before=$polls
    Update-ChatDisplayedChimes $ctx
    Check ($polls -eq $before+1) 'Expected one roster request for the pending batch'
}
try {
    Initialize-ChatMailbox $root
    $queue=[Collections.Concurrent.ConcurrentQueue[object]]::new()
    $posts=[Collections.Generic.List[string]]::new()
    $ctx=@{Client='AABBCCDD';ChimeQueue=$queue}
    $script:polls=0
    $a=Send-FixtureDraft $ctx
    $b=Send-FixtureDraft $ctx
    Check ($polls -eq 0 -and $posts.Count -eq 2) 'POST waited for a display poll'
    $both=@{displayed_ids=@($a.id,$b.id)}
    $script:pollFailure=$true
    Poll-Display $ctx $both
    Check (!$queue.Count -and $ctx.PendingDisplayChimes.Count -eq 2) 'Failed roster read confirmed or lost an ID'
    $script:pollFailure=$false
    Poll-Display $ctx @{displayed_ids=@([guid]::NewGuid().ToString())}
    Check (!$queue.Count -and $ctx.PendingDisplayChimes.Count -eq 2) 'Unrelated display receipt changed pending IDs'
    Poll-Display $ctx @{displayed_ids=@($b.id,$b.id)}
    $event=$null
    Check ($queue.Count -eq 1 -and $queue.TryDequeue([ref]$event) -and $event.Id -ceq $b.id -and
        $event.Device -ceq 'EB2198' -and $ctx.PendingDisplayChimes.ContainsKey($a.id)) 'Duplicate receipt or wrong identity dispatched'
    Poll-Display $ctx @{displayed_ids=@($b.id)}
    Check (!$queue.Count -and $ctx.PendingDisplayChimes.Count -eq 1) 'Repeated receipt dispatched twice'

    # Simulate a gap in signed observations without sleeping through the freshness window.
    $lastAbsent=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()-2000
    $ctx.PendingDisplayChimes[$a.id].LastAbsentMs=$lastAbsent
    Poll-Display $ctx $both
    Check ($queue.Count -eq 1 -and $queue.TryDequeue([ref]$event) -and $event.Id -ceq $a.id -and
        $event.Deadline -eq $lastAbsent+4000 -and !$ctx.PendingDisplayChimes.Count) 'Election exceeded absence freshness'

    $legacy=Send-FixtureDraft $ctx
    Poll-Display $ctx @{agents=@()}
    Check (!$queue.Count -and !$ctx.PendingDisplayChimes.Count) 'Old firmware armed a chime without display receipts'
    $lost=Send-FixtureDraft $ctx
    $restarted=@{Client=$ctx.Client;ChimeQueue=$queue}
    $record=New-ChatDelivery $restarted $lost
    Send-ChatBoardDraft $root $restarted $lost $record
    $script:roster=@{displayed_ids=@($lost.id)}
    Update-ChatDisplayedChimes $restarted
    Check (!$queue.Count -and !$restarted.PendingDisplayChimes.Count -and $posts.Count -eq 4) 'Restart replayed a delivered POST or chime'
    'PASS POST first, one signed roster poll per pending batch, matching and duplicate receipts, freshness cap, old firmware and restart'
} finally {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) }
}
