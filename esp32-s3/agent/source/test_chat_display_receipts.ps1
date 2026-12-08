#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('board-display-' + [guid]::NewGuid())
$id = [guid]::NewGuid().ToString()
$events = [Collections.Generic.List[string]]::new()
$chime = [pscustomobject]@{}
$chime | Add-Member ScriptMethod Enqueue { param($request)
    if ($request.Id -cne $id -or $request.Device -cne 'EB2198') { throw 'Unexpected chime request' }
    $events.Add('chime')
    $request.Done.SetResult($true)
}
function Get-ChatEndpoint { @{Device='EB2198'} }
function Get-ChatBoardBoot($root,$ctx,$target) { $ctx.Device='EB2198'; $ctx.Boot='0000000000000001' }
function Invoke-ChatRest($ctx,$op,$uuid) {
    $events.Add($op)
    if ($op -ceq 'send' -and $uuid -ceq $id) { return @{ok=$true} }
    if ($op -ceq 'roster') { return $script:roster }
    throw "Unexpected operation $op"
}
try {
    Initialize-ChatMailbox $root
    $ctx = @{Client='AABBCCDD';ChimeQueue=$chime}
    [IO.File]::WriteAllBytes("$root/chat-key-EB2198-AABBCCDD.bin",[byte[]]@(0))
    $msg = @{id=$id;text='fixture';recipient_ids=@('board')}
    $record = New-ChatDelivery $ctx $msg
    Send-ChatBoardDraft $root $ctx $msg $record
    foreach ($script:roster in @(@{agents=@();displayed_ids=@($id,$id)},@{agents=@();displayed_ids=@($id)},@{agents=@()})) {
        $restarted = @{Client=$ctx.Client;ChimeQueue=$chime}
        Send-ChatBoardDraft $root $restarted $msg $record
        $reply = Update-ChatBoardRoster $root unused $restarted
        if ($reply.status -cne 'ok') { throw "Roster failed: $($reply.error)" }
    }
    if (($events -join ',') -cne 'chime,send,roster,roster,roster') { throw "Unexpected dispatch sequence: $events" }
    'PASS repeated display receipts, old firmware and restart preserve one pre-board chime and one POST'
} finally {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) }
}
