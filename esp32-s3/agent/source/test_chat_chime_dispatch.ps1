#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
function Check($condition,$message) { if (!$condition) { throw $message } }
$root = Join-Path ([IO.Path]::GetTempPath()) ('pre-board-chime-' + [guid]::NewGuid())
$queue = [Collections.Concurrent.ConcurrentQueue[object]]::new()
$posts = [Collections.Concurrent.ConcurrentQueue[string]]::new()
$ctx = @{ChimeQueue=$queue; LogPath="$root/chime.log"}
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
$script:probe = 'connected'
function Get-HarmanKardonSpeaker {
    if ($script:probe -eq 'exception') { throw 'Fixture discovery failure' }
    if ($script:probe -eq 'connected') { @{EndpointId='speaker-3';Active=$true} }
}
function Set-ChatPeerChimeEligible($Peer,$Eligible,$Active) {
    $script:eligible = $Eligible
    $script:active = $Active
}
function Start-SpeakerPlayback($EndpointId,$GainPercent,$SoundId) {
    Check ($SoundId -ceq $expectedSound) 'Wrong receiver playback sound'
    Check ($EndpointId -ceq 'speaker-3') 'Wrong audio endpoint'
    Check ($GainPercent -eq $expectedGain) 'Wrong receiver playback gain'
    $script:playCount++
    $script:observedGain = $GainPercent
    return ,$script:play.Task
}
function Send-ChatPreBoardChime($Peer,$Device,$MessageId,$Volume,$SoundId) {
    Check ($SoundId -ceq $expectedSound) 'Wrong sender sound'
    Check ($Peer -eq $runtime -and $Device -ceq 'ABC123' -and $MessageId -ceq $script:id) 'Wrong election identity'
    $target = (Read-ChatObject "$root/board-attempts/$MessageId.json").targets[0]
    Check ($target.state -ceq 'pending' -and $target.boot -and $target.started -and $target.chime_deadline_ms) 'Missing pre-send journal'
    Check ($Volume -eq $expectedVolume -and $target.chime_volume -eq $Volume) 'Wrong sender volume in election or journal'
    $script:electedVolume = $Volume
    $script:elections++
    if ($script:scenario -ne 'no-owner') { 'BD1A6B88' }
}
$board = [PowerShell]::Create()
try {
    Initialize-ChatMailbox $root
    foreach ($dir in 'chime-pending','chime-claimed') { [void][IO.Directory]::CreateDirectory("$root/$dir") }
    $setting = Join-Path $root 'board-chime-volume.txt'
    foreach ($invalid in '401','-1','1.5','loud','') {
        [IO.File]::WriteAllText($setting,$invalid)
        Check ((Get-ChatBoardChimeVolume $root) -eq 200) "Wrong default for invalid volume '$invalid'"
    }
    foreach ($script:scenario in 'played','failed','expired','no-owner','stalled','inline','muted','silent-sound') {
        $expectedSound = switch ($scenario) {
            'played' { 'bell' }; 'no-owner' { 'pulse' }; 'expired' { 'rise' }; 'silent-sound' { 'mute' }; default { 'fart' }
        }
        $expectedVolume = switch ($scenario) {
            'played' { 400 }; 'failed' { 137 }; 'muted' { 0 }; default { 200 }
        }
        $expectedGain = if ($scenario -eq 'failed') { 200 } else { $expectedVolume }
        if ($expectedVolume -eq 200) { [IO.File]::Delete($setting) }
        else { [IO.File]::WriteAllText($setting,[string]$expectedVolume) }
        $script:observedGain = $null
        $script:electedVolume = $null
        $script:id = [guid]::NewGuid().ToString()
        $script:elections = 0
        $script:playCount = 0
        $script:probe = 'connected'
        $script:chatChimeState = $null
        [IO.File]::WriteAllText($ctx.LogPath,'')
        $runtime.Status = 'UNKNOWN'
        $script:play = [Threading.Tasks.TaskCompletionSource[bool]]::new()
        $board.Commands.Clear()
        [void]$board.AddScript({
            param($directory,$root,$queue,$posts,$id,$scenario,$sound)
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
            $context = @{Endpoint=@{Device='ABC123'}; LogPath="$root/chime.log"}
            if ($scenario -ne 'inline') { $context.ChimeQueue=$queue }
            $msg = @{id=$id;text='fixture';recipient_ids=@('board')}
            if ($sound -cne 'fart') { $msg.board_sound = $sound }
            $record = New-ChatDelivery $context $msg
            Send-ChatBoardDraft $root $context $msg $record
            if ($scenario -eq 'played') {
                $path = "$root/board-attempts/$id.json"
                $progress = Read-ChatObject $path
                [IO.File]::WriteAllText((Join-Path $root 'board-chime-volume.txt'),'25')
                $progress.targets[0].retry = 0
                Write-ChatObject $path $progress
                Send-ChatBoardDraft $root @{ChimeQueue=$queue;Retried=$true} $msg $record
            }
        }).AddArgument($PSScriptRoot).AddArgument($root).AddArgument($queue).AddArgument($posts).AddArgument($id).AddArgument($scenario).AddArgument($expectedSound)
        $task = $board.BeginInvoke()
        $clock = [Diagnostics.Stopwatch]::StartNew()
        if ($scenario -notin 'inline','muted','silent-sound') {
            while (!$queue.Count -and !$task.IsCompleted -and $clock.Elapsed.TotalSeconds -lt 4) { Start-Sleep -Milliseconds 10 }
            if ($task.IsCompleted) { $null = $board.EndInvoke($task); throw "Missing chime gate: $($board.Streams.Error)" }
            Check ($queue.Count -eq 1 -and !$posts.Count) 'First POST escaped the gate'
            Update-ChatBoardChimeRequests $ctx
            if ($scenario -in 'played','failed','expired') {
                $runtime.Status = 'PENDING'
                $path = "$root/chime-pending/ABC123-AABBCCDD-$id.json"
                $payload = if ($scenario -eq 'failed') { @{} } else { @{volume=$electedVolume;sound=$expectedSound} }
                if ($scenario -eq 'played') {
                    Update-ChatPeerChime $runtime $ctx
                    $script:chatChimeState.ChimeProbe = $null
                    $script:probe = 'exception'
                }
                Write-ChatObject $path $payload
                if ($scenario -eq 'expired') { [IO.File]::SetLastWriteTimeUtc($path,[datetime]::UtcNow.AddMinutes(-1)) }
                Update-ChatPeerChime $runtime $ctx
                if ($scenario -ne 'expired') {
                    Check ($observedGain -eq $expectedGain) 'Missing receiver playback gain'
                    Update-ChatBoardChimeRequests $ctx
                    Check (!$posts.Count -and $runtime.Status -ceq 'PENDING') 'Playback start released POST'
                    if ($scenario -eq 'failed') { $play.SetException([Exception]::new('Endpoint failed')) }
                    else { $play.SetResult($true) }
                    Update-ChatPeerChime $runtime $ctx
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
        $log = [IO.File]::ReadAllText($ctx.LogPath)
        Check ($log -notmatch 'fixture') 'Logged message content'
        if ($scenario -eq 'played') {
            Check ($eligible -and $active -and $playCount -eq 1) 'Transient discovery failure lost speaker or duplicated playback'
            Check ($log.Contains('sender: owner BD1A6B88') -and $log.Contains('receiver: played')) 'Missing chime success diagnostics'
        }
        if ($scenario -eq 'no-owner') { Check ($log.Contains('sender: no speaker')) 'Missing no-speaker diagnostic' }
        if ($scenario -eq 'stalled') { Check ($log.Contains('sender: timeout')) 'Missing sender timeout diagnostic' }
        $expectedPosts = if ($scenario -eq 'played') { 2 } else { 1 }
        $expectedElections = if ($scenario -in 'inline','muted','silent-sound') { 0 } else { 1 }
        Check ($posts.Count -eq $expectedPosts -and $elections -eq $expectedElections -and !$queue.Count) "Duplicate or missing dispatch: $scenario"
        while ($posts.Count) { $uuid=$null; [void]$posts.TryDequeue([ref]$uuid); Check ($uuid -ceq $id) 'Wrong POST UUID' }
        $target = (Read-ChatObject "$root/board-attempts/$id.json").targets[0]
        Check ($null -ne $target.chime_volume -and $target.chime_volume -eq $expectedVolume) "Lost first-attempt volume: $scenario"
        Check ($target.board_sound -ceq $expectedSound) "Lost first-attempt sound: $scenario"
        Check ($target.state -ceq 'delivered') "Missing board receipt: $scenario"
    }
    $script:id = [guid]::NewGuid().ToString()
    $script:chatChimeState = $null
    $script:probe = 'connected'
    $script:playCount = 0
    $runtime.Status = 'PENDING'
    Write-ChatObject "$root/chime-pending/ABC123-AABBCCDD-$id.json" @{sound='mute'}
    Update-ChatPeerChime $runtime $ctx
    Check (!$playCount -and $runtime.Status -ceq 'FAILED') 'Muted claim started playback or remained pending'
    foreach ($case in 'expired-cache','disconnect','cold') {
        $script:chatChimeState = $null
        $script:playCount = 0
        if ($case -ne 'cold') {
            $script:probe = 'connected'
            Update-ChatPeerChime $runtime $ctx
            Check ($eligible -and $active) 'Connected speaker ineligible'
            if ($case -eq 'expired-cache') {
                $script:chatChimeState.LastSpeakerSeen = @{Elapsed=[TimeSpan]::FromSeconds(16)}
            } else {
                $script:probe = 'disconnected'
                $script:chatChimeState.ChimeProbe = $null
                Update-ChatPeerChime $runtime $ctx
                Check (!$eligible -and !$active) 'Disconnected endpoint still eligible'
            }
            $script:chatChimeState.ChimeProbe = $null
        }
        $script:probe = 'exception'
        $script:id = [guid]::NewGuid().ToString()
        $runtime.Status = 'PENDING'
        Write-ChatObject "$root/chime-pending/ABC123-AABBCCDD-$id.json" @{}
        Update-ChatPeerChime $runtime $ctx
        Check (!$eligible -and !$active -and !$playCount -and $runtime.Status -ceq 'FAILED') "Unavailable endpoint mishandled: $case"
    }
    'PASS transient discovery, cache expiry, disconnect, cold failure, diagnostics, sender volume, mute, legacy gain, pre-board playback completion, failure, stale claim, no speaker, bounded fallback, restart retry and inline board delivery'
} finally {
    $board.Dispose()
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) }
}
