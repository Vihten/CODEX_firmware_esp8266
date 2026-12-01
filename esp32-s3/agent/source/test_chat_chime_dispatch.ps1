#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('display-chime-' + [guid]::NewGuid())
$id = [guid]::NewGuid().ToString()
$runtime = [pscustomobject]@{MailboxRoot=$root}
$runtime | Add-Member ScriptMethod PruneChimeRecords {}
$queue = [Collections.Concurrent.ConcurrentQueue[object]]::new()
$ctx = @{Root=$root; Peer=$runtime; DisplayQueue=$queue}
$calls = [Collections.Generic.List[string]]::new()
function Get-HarmanKardonSpeaker { @{EndpointId='speaker-3'} }
function Set-ChatPeerChimeEligible($Peer,$Eligible) {
    if ($Peer -ne $runtime -or -not $Eligible) { throw 'Wrong advertised eligibility' }
}
function Start-SpeakerPlayback($EndpointId) {
    $calls.Add($EndpointId)
    return [Threading.Tasks.Task]::FromResult($true)
}
function Send-ChatBoardChime($Peer,$Device,$MessageId) {
    if ($Peer -ne $runtime) { throw 'Wrong peer runtime' }
    $calls.Add("$Device/$MessageId")
}
try {
    $queue.Enqueue(@{Id=$id;Device='ABC123';Clock=[Diagnostics.Stopwatch]::StartNew()})
    Send-ChatDisplayChimes $ctx
    if ($calls.Count -ne 1 -or $calls[0] -cne "ABC123/$id") { throw 'Receipt identity lost' }
    $name = "ABC123-AABBCCDD-$id.json"
    foreach ($dir in 'chime-pending','chime-claimed') {
        [void][IO.Directory]::CreateDirectory((Join-Path $root $dir))
    }
    $pending = Join-Path $root "chime-pending/$name"
    [IO.File]::WriteAllText($pending,'{}')
    Update-ChatPeerChime $runtime
    Update-ChatPeerChime $runtime
    if ($calls.Count -ne 2 -or $calls[1] -cne 'speaker-3' -or $script:chatChimeState.ChimeTask -or
        -not [IO.File]::Exists((Join-Path $root "chime-claimed/$name"))) { throw 'Playback claim failed' }
    $stale = Join-Path $root ("chime-pending/ABC123-AABBCCDD-" + [guid]::NewGuid() + ".json")
    [IO.File]::WriteAllText($stale,'{}')
    [IO.File]::SetLastWriteTimeUtc($stale,[datetime]::UtcNow.AddMinutes(-5))
    Update-ChatPeerChime $runtime
    if ($calls.Count -ne 2 -or [IO.File]::Exists($stale)) { throw 'Stale chime replayed' }
    'Display chime dispatch passed'
} finally {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) }
}
