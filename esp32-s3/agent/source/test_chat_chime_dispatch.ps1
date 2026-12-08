#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
function Check($condition,$message) { if (!$condition) { throw $message } }
$root = Join-Path ([IO.Path]::GetTempPath()) ('pre-board-chime-' + [guid]::NewGuid())
$queue = [Collections.Concurrent.ConcurrentQueue[object]]::new()
$posts = [Collections.Concurrent.ConcurrentQueue[string]]::new()
$ctx = @{ChimeQueue=$queue}
$runtime = [pscustomobject]@{MailboxRoot=$root; Status='PENDING'}
$ctx.Peer = $runtime
$runtime | Add-Member ScriptMethod PruneChimeRecords {}
$runtime | Add-Member ScriptMethod BoardChimeStatus { param($device,$id)
    Check ($device -ceq 'ABC123' -and $id -ceq $script:id) 'Polled wrong board message'
    $this.Status
}
$runtime | Add-Member ScriptMethod CompleteChime { param($device,$sender,$id,$played)
    Check ($device -ceq 'ABC123' -and $sender -ceq 'AABBCCDD' -and $id -ceq $script:id) 'Wrong claim identity'
    $this.Status = if ($played) { 'PLAYED' } else { 'FAILED' }
}
function Get-HarmanKardonSpeaker { @{EndpointId='speaker-3';Active=$true} }
function Set-ChatPeerChimeEligible {}
function Start-SpeakerPlayback($EndpointId) {
    Check ($EndpointId -ceq 'speaker-3') 'Wrong audio endpoint'
    return ,$script:play.Task
}
function Send-ChatPreBoardChime($Peer,$Device,$MessageId) {
    Check ($Peer -eq $runtime -and $Device -ceq 'ABC123' -and $MessageId -ceq $script:id) 'Wrong election identity'
    $target = (Read-ChatObject "$root/board-attempts/$MessageId.json").targets[0]
    Check ($target.state -ceq 'pending' -and $target.boot -and $target.started -and $target.chime_deadline_ms) 'Missing pre-send journal'
    $script:elections++
    if ($script:scenario -ne 'no-owner') { 'BD1A6B88' }
}
$board = [PowerShell]::Create()
try {
    Initialize-ChatMailbox $root
    foreach ($dir in 'chime-pending','chime-claimed') { [void][IO.Directory]::CreateDirectory("$root/$dir") }
    foreach ($script:scenario in 'played','failed','expired','no-owner','stalled','inline') {
        $script:id = [guid]::NewGuid().ToString()
        $script:elections = 0
        $runtime.Status = 'UNKNOWN'
        $script:play = [Threading.Tasks.TaskCompletionSource[bool]]::new()
        $board.Commands.Clear()
        [void]$board.AddScript({
            param($directory,$root,$queue,$posts,$id,$scenario)
            $ErrorActionPreference = 'Stop'
            . "$directory/agent_update.ps1"
            . "$directory/agent_chat_ipc.ps1"
            function Get-ChatBoardBoot($root,$context,$target) { $context.Device='ABC123'; $context.Boot='0123456789abcdef' }
            function Invoke-ChatRest($context,$op,$uuid) {
                if ($op -cne 'send') { throw 'Unexpected board request' }
                $posts.Enqueue($uuid)
                if ($scenario -eq 'played' -and !$context.Retried) { throw 'Lost board receipt' }
                @{ok=$true;displayed_ids=@($uuid)}
            }
            $context = @{Endpoint=@{Device='ABC123'}}
            if ($scenario -ne 'inline') { $context.ChimeQueue=$queue }
            $msg = @{id=$id;text='fixture';recipient_ids=@('board')}
            $record = New-ChatDelivery $context $msg
            Send-ChatBoardDraft $root $context $msg $record
            if ($scenario -eq 'played') {
                $path = "$root/board-attempts/$id.json"
                $progress = Read-ChatObject $path
                $progress.targets[0].retry = 0
                Write-ChatObject $path $progress
                Send-ChatBoardDraft $root @{ChimeQueue=$queue;Retried=$true} $msg $record
            }
        }).AddArgument($PSScriptRoot).AddArgument($root).AddArgument($queue).AddArgument($posts).AddArgument($id).AddArgument($scenario)
        $task = $board.BeginInvoke()
        $clock = [Diagnostics.Stopwatch]::StartNew()
        if ($scenario -ne 'inline') {
            while (!$queue.Count -and !$task.IsCompleted -and $clock.Elapsed.TotalSeconds -lt 4) { Start-Sleep -Milliseconds 10 }
            if ($task.IsCompleted) { $null = $board.EndInvoke($task); throw "Missing chime gate: $($board.Streams.Error)" }
            Check ($queue.Count -eq 1 -and !$posts.Count) 'First POST escaped the gate'
            Update-ChatBoardChimeRequests $ctx
            if ($scenario -in 'played','failed','expired') {
                $runtime.Status = 'PENDING'
                $path = "$root/chime-pending/ABC123-AABBCCDD-$id.json"
                [IO.File]::WriteAllText($path,'{}')
                if ($scenario -eq 'expired') { [IO.File]::SetLastWriteTimeUtc($path,[datetime]::UtcNow.AddMinutes(-1)) }
                Update-ChatPeerChime $runtime
                if ($scenario -ne 'expired') {
                    Update-ChatBoardChimeRequests $ctx
                    Check (!$posts.Count -and $runtime.Status -ceq 'PENDING') 'Playback start released POST'
                    if ($scenario -eq 'failed') { $play.SetException([Exception]::new('Endpoint failed')) }
                    else { $play.SetResult($true) }
                    Update-ChatPeerChime $runtime
                }
                $expected = if ($scenario -eq 'played') { 'PLAYED' } else { 'FAILED' }
                Check ($runtime.Status -ceq $expected) 'Wrong playback completion'
                Update-ChatBoardChimeRequests $ctx
            }
        }
        Check ($task.AsyncWaitHandle.WaitOne(7000)) "Board delivery stalled: $scenario"
        $null = $board.EndInvoke($task)
        Check (!$board.HadErrors) "Board fixture failed: $($board.Streams.Error)"
        if ($scenario -eq 'stalled') {
            Check ($clock.Elapsed.TotalSeconds -ge 4.5 -and $clock.Elapsed.TotalSeconds -lt 7) 'Unbounded or premature fallback'
            Update-ChatBoardChimeRequests $ctx
        }
        $expectedPosts = if ($scenario -eq 'played') { 2 } else { 1 }
        $expectedElections = if ($scenario -eq 'inline') { 0 } else { 1 }
        Check ($posts.Count -eq $expectedPosts -and $elections -eq $expectedElections -and !$queue.Count) "Duplicate or missing dispatch: $scenario"
        while ($posts.Count) { $uuid=$null; [void]$posts.TryDequeue([ref]$uuid); Check ($uuid -ceq $id) 'Wrong POST UUID' }
        Check ((Read-ChatObject "$root/board-attempts/$id.json").targets[0].state -ceq 'delivered') "Missing board receipt: $scenario"
    }
    'PASS pre-board playback completion, failure, stale claim, no speaker, bounded fallback, restart retry and inline board delivery'
} finally {
    $board.Dispose()
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) }
}
