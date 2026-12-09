#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
function Check($condition,$message) { if (!$condition) { throw $message } }
$root = Join-Path ([IO.Path]::GetTempPath()) ('display-chime-' + [guid]::NewGuid())
$queue = [Collections.Concurrent.ConcurrentQueue[object]]::new()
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
function Send-ChatDisplayedBoardChime($Peer,$Device,$MessageId,$Volume,$SoundId,$Deadline) {
    Check ($SoundId -ceq $expectedSound -and $Deadline -eq $confirmed.Deadline) 'Wrong confirmed sound or deadline'
    Check ($Peer -eq $runtime -and $Device -ceq 'ABC123' -and $MessageId -ceq $script:id) 'Wrong election identity'
    $target = (Read-ChatObject "$root/board-attempts/$MessageId.json").targets[0]
    Check ($target.state -ceq 'delivered' -and $target.boot -and $target.started) 'Election preceded delivery'
    Check ($Volume -eq $expectedVolume -and $target.chime_volume -eq $Volume) 'Wrong sender volume in election or journal'
    $script:electedVolume = $Volume
    $script:elections++
    if ($script:scenario -ne 'no-owner') { 'BD1A6B88' }
}
function Get-ChatBoardBoot($Root,$Context,$Target) { $Context.Device='ABC123'; $Context.Boot='0123456789abcdef' }
function Invoke-ChatRest($Context,$op,$uuid) {
    if ($op -ceq 'roster') {return @{displayed_ids=$script:displayed}}
    if ($op -cne 'send' -or $uuid -cne $script:id) {throw 'Unexpected board request'}
    Check (!$queue.Count -and !$elections) 'Chime started before POST'
    $script:postCount++
    if ($scenario -in 'played','late-retry','late-fresh-display','legacy-retry' -and $postCount -eq 1) {throw 'Lost board receipt'}
    return @{ok=$true;displayed_ids=@($uuid)}
}
try {
    Initialize-ChatMailbox $root
    foreach ($dir in 'chime-pending','chime-claimed') { [void][IO.Directory]::CreateDirectory("$root/$dir") }
    $setting = Join-Path $root 'board-chime-volume.txt'
    foreach ($invalid in '401','-1','1.5','loud','') {
        [IO.File]::WriteAllText($setting,$invalid)
        Check ((Get-ChatBoardChimeVolume $root) -eq 200) "Wrong default for invalid volume '$invalid'"
    }
    foreach ($script:scenario in 'played','failed','expired','no-owner','stalled','inline','muted','silent-sound','late-retry','late-fresh-display','legacy-retry') {
        $expectedSound = switch ($scenario) {
            'played' { 'siren' }; 'no-owner' { 'bark' }; 'expired' { 'pipe' }; 'silent-sound' { 'mute' }; default { 'fart' }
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
        $runtime.Status = if ($scenario -eq 'late-fresh-display') { 'PLAYED' } else { 'UNKNOWN' }
        $script:play = [Threading.Tasks.TaskCompletionSource[bool]]::new()
        $context = @{Endpoint=@{Device='ABC123'}; LogPath=$ctx.LogPath}
        if ($scenario -ne 'inline') { $context.ChimeQueue=$queue }
        $msg = @{id=$id;text='fixture';recipient_ids=@('board')}
        if ($expectedSound -cne 'fart') { $msg.board_sound=$expectedSound }
        $record = New-ChatDelivery $context $msg
        $script:postCount=0
        Send-ChatBoardDraft $root $context $msg $record
        $path="$root/board-attempts/$id.json"
        $progress=Read-ChatObject $path
        Check ($postCount -eq 1 -and !$queue.Count -and !$elections) 'Expected POST before chime confirmation'
        $retry=$scenario -in 'played','late-retry','late-fresh-display','legacy-retry'
        if ($retry) {
            Check ($progress.targets[0].state -ceq 'pending' -and !$context.PendingDisplayChimes.Count) 'Failed POST armed a chime'
            [IO.File]::WriteAllText($setting,'25')
            $progress.targets[0].retry=0
            if ($scenario -in 'late-retry','late-fresh-display') { $progress.targets[0].started-=120 }
            if ($scenario -eq 'legacy-retry') {
                $progress.targets[0] | Add-Member NoteProperty chime_deadline_ms 1L -Force
            }
            Write-ChatObject $path $progress
            Send-ChatBoardDraft $root $context $msg $record
        }
        $target=(Read-ChatObject $path).targets[0]
        Check ($target.state -ceq 'delivered' -and !$queue.Count) 'POST must finish before display polling'
        $registered=$scenario -notin 'inline','muted','silent-sound','legacy-retry'
        $shouldChime=$registered -and $scenario -ne 'late-retry'
        if ($registered) {
            Check ($context.PendingDisplayChimes.ContainsKey($id)) 'Successful fresh POST did not arm a display chime'
        } else {
            Check (!$context.PendingDisplayChimes.Count) "Unexpected pending chime: $scenario"
        }
        if ($shouldChime) {
            $script:displayed=@()
            Update-ChatDisplayedChimes $context
            Check (!$queue.Count -and $context.PendingDisplayChimes.ContainsKey($id)) 'Absence must retain the pending display'
        }
        $script:displayed=@($id)
        $before=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        Update-ChatDisplayedChimes $context
        $after=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        Check (!$context.PendingDisplayChimes.Count) 'Matching display receipt was not consumed'
        if ($shouldChime) {
            $confirmed=$null
            Check ($queue.Count -eq 1 -and $queue.TryPeek([ref]$confirmed)) 'Display confirmation missing from audio queue'
            Check ($confirmed.Deadline -ge $before+3000 -and $confirmed.Deadline -le $after+3000) 'Deadline must be three seconds from confirmation'
            Check (!$confirmed.Done.Task.IsCompleted) 'Newly confirmed event already completed'
            if ($scenario -eq 'stalled') { $confirmed.Deadline=$before-1 }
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
                    Check ($runtime.Status -ceq 'PENDING' -and !$confirmed.Done.Task.IsCompleted) 'Playback start completed the event'
                    if ($scenario -eq 'failed') { $play.SetException([Exception]::new('Endpoint failed')) }
                    else { $play.SetResult($true) }
                    Update-ChatPeerChime $runtime $ctx
                }
                $expected = if ($scenario -eq 'played') { 'PLAYED' } else { 'FAILED' }
                Check ($runtime.Status -ceq $expected) 'Wrong playback completion'
                Update-ChatBoardChimeRequests $ctx
                Check ($confirmed.Done.Task.IsCompleted -and $confirmed.Done.Task.Result -eq ($expected -ceq 'PLAYED')) 'Wrong completion delivered to the confirmed event'
            }
        }
        $log = [IO.File]::ReadAllText($ctx.LogPath)
        Check ($log -notmatch 'fixture') 'Logged message content'
        if ($scenario -eq 'played') {
            Check ($eligible -and $active -and $playCount -eq 1) 'Transient discovery failure lost speaker or duplicated playback'
            Check ($log.Contains('sender: owner BD1A6B88') -and $log.Contains('receiver: played')) 'Missing chime success diagnostics'
        }
        if ($scenario -eq 'no-owner') { Check ($log.Contains('sender: no speaker')) 'Missing no-speaker diagnostic' }
        $expectedPosts = if ($retry) { 2 } else { 1 }
        $expectedElections = if ($shouldChime -and $scenario -ne 'stalled') { 1 } else { 0 }
        Check ($postCount -eq $expectedPosts -and $elections -eq $expectedElections -and !$queue.Count) "Duplicate or missing dispatch: $scenario"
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
    'PASS transient discovery, cache expiry, disconnect, cold failure, diagnostics, sender volume, mute, legacy gain, post-display playback completion, failure, stale claim, no speaker, expired event, fresh retry, late retry, legacy retry and inline board delivery'
} finally {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) }
}
