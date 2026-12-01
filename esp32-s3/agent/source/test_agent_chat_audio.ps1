$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_chat_audio.ps1)

function Assert-Throws($Action, $Pattern) {
    try { & $Action } catch {
        if ($_.Exception.ToString() -notmatch $Pattern) { throw }
        return
    }
    throw "Expected failure matching $Pattern"
}

# Exercise the same native enumeration used in the packaged agent.
Initialize-AgentSpeaker
$devices = [CodexLan.SpeakerAudio]::Devices()
$missingId = [guid]::NewGuid().ToString()
$task = Start-SpeakerPlayback -EndpointId $missingId -Path $PSCommandPath
if ($task -isnot [Threading.Tasks.Task]) { throw 'Expected a playback task' }
Assert-Throws { $task.GetAwaiter().GetResult() } 'endpoint is unavailable'
Assert-Throws { Invoke-SpeakerPlayback $missingId $PSCommandPath } 'endpoint is unavailable'
Assert-Throws { Start-SpeakerPlayback $missingId $PSScriptRoot } 'requires a file'
Assert-Throws { Start-SpeakerPlayback $missingId (Join-Path $PSScriptRoot $missingId) } 'does not exist|cannot find'
Assert-Throws { Start-SpeakerPlayback $missingId $PSCommandPath -TimeoutSeconds 0 } 'TimeoutSeconds'

# If a device is available, play 100 ms of silence through its exact ID.
if ($devices.Length) {
    $wav = Join-Path ([IO.Path]::GetTempPath()) ("speaker-" + [guid]::NewGuid() + ".wav")
    try {
        $stream = [IO.File]::Open($wav, 'CreateNew')
        $writer = New-Object IO.BinaryWriter($stream)
        try {
            $writer.Write([Text.Encoding]::ASCII.GetBytes('RIFF'))
            $writer.Write([int]1636)
            $writer.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
            $writer.Write([int]16)
            $writer.Write([int16]1)
            $writer.Write([int16]1)
            $writer.Write([int]8000)
            $writer.Write([int]16000)
            $writer.Write([int16]2)
            $writer.Write([int16]16)
            $writer.Write([Text.Encoding]::ASCII.GetBytes('data'))
            $writer.Write([int]1600)
            $writer.Write((New-Object byte[] 1600))
        } finally { $writer.Dispose() }
        Invoke-SpeakerPlayback $devices[0].Id $wav -TimeoutSeconds 10
    } finally { if (Test-Path -LiteralPath $wav) { Remove-Item -LiteralPath $wav } }
} else { Write-Host 'Skipped silent playback: no render endpoint.' }

function Get-AgentSpeakerRenderDevice {
    foreach ($name in 'Speakers (Harman/Kardon)', 'HK Onyx Studio 7', 'HK Onyx Studio 7', 'Onyx Studio7', 'HK_ONYX_STUDIO_7', 'SoundSticks4', 'Other Speaker') {
        [pscustomobject]@{ Name = $name; Id = [guid]::NewGuid().ToString() }
    }
}
$matchesFound = @(Get-HarmanKardonSpeaker)
if ($matchesFound.Count -ne 6 -or $matchesFound[0].Name -ne 'Speakers (Harman/Kardon)' -or
    $matchesFound[1].EndpointId -eq $matchesFound[2].EndpointId) { throw 'Discovery mismatch' }
function Get-AgentSpeakerRenderDevice {}
if (@(Get-HarmanKardonSpeaker).Count -ne 0) { throw 'Expected empty discovery' }
Write-Host 'Speaker helper tests passed.'
