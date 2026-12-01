$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
$id = [guid]::NewGuid().ToString()
$other = [guid]::NewGuid().ToString()
$ctx = @{Peer='fixture'; Device='EB2198'; Boot='0000000000000001'; PendingDisplay=@{};
    DisplayQueue=[Collections.Concurrent.ConcurrentQueue[object]]::new()}
$script:polls = 0
$script:played = [Collections.Generic.List[string]]::new()
function Invoke-ChatRest($Context,$Operation) {
    if ($Operation -cne 'roster') { throw 'Expected signed roster' }
    ++$script:polls
    return $script:reply
}
function Invoke-ChatDisplayChime($Peer,$Id) { $script:played.Add($Id); return 'BD1A6B88' }
function Expect-Display {
    $ctx.PendingDisplay[$id] = @{Device=$ctx.Device; Boot=$ctx.Boot; Clock=[Diagnostics.Stopwatch]::StartNew()}
}
Update-ChatDisplayReceipts $ctx
if ($polls) { throw 'Should be idle without a board message' }
Expect-Display
$script:reply = @{displayed_ids=@($other)}
Update-ChatDisplayReceipts $ctx
if ($ctx.DisplayQueue.Count -or $ctx.PendingDisplay.Count -ne 1) { throw 'Unrelated display acknowledged' }
$script:reply = @{displayed_ids=@($id,$id)}
Update-ChatDisplayReceipts $ctx
Update-ChatDisplayReceipts $ctx
Send-ChatDisplayChimes $ctx
if ($played.Count -ne 1 -or $played[0] -cne $id -or $polls -ne 2) { throw 'Expected one chime for first display' }
Expect-Display
$script:reply = @{agents=@()}
Update-ChatDisplayReceipts $ctx
if ($ctx.PendingDisplay.Count -or $ctx.DisplayQueue.Count) { throw 'Older firmware should stay silent' }
Expect-Display
$ctx.Boot = '0000000000000002'
Update-ChatDisplayReceipts $ctx
if ($ctx.PendingDisplay.Count -or $polls -ne 3) { throw 'Previous boot should expire' }
Write-Host 'PASS confirmed display, idle, duplicate, old firmware and restart'
