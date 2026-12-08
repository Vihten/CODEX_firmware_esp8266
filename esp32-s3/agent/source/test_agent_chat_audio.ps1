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
$tone = [CodexLan.SpeakerAudio]::BoardChimeWave()
$rate = [BitConverter]::ToInt32($tone, 24)
if ([Text.Encoding]::ASCII.GetString($tone, 0, 4) -ne 'RIFF' -or
    [Text.Encoding]::ASCII.GetString($tone, 8, 4) -ne 'WAVE' -or
    $rate -ne 44100 -or $tone.Length -ne (44 + 2 * $rate * 0.94)) {
    throw 'Invalid built-in board chime'
}
foreach ($window in @(@(0, 180, $false), @(210, 390, $true), @(430, 470, $false), @(510, 800, $true))) {
    $audible = $false
    for ($ms = $window[0]; $ms -lt $window[1]; $ms++) {
        $offset = 44 + 2 * [int]($ms * $rate / 1000)
        if ([Math]::Abs([int][BitConverter]::ToInt16($tone, $offset)) -gt 100) { $audible = $true; break }
    }
    if ($audible -ne $window[2]) { throw "Unexpected audio in window $($window[0]) ms" }
}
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

function New-Endpoint($Id, $Name, $ContainerNames, [bool]$Default = $false) {
    [pscustomobject]@{ Id = $Id; Name = $Name; ContainerNames = @($ContainerNames); IsDefault = $Default }
}
function Get-AgentSpeakerRenderDevice {
    New-Endpoint '1' 'Hands-Free AG Audio' 'Harman/Kardon' $true
    New-Endpoint '2' 'Bluetooth Stereo' 'Onyx Studio7' $true
    New-Endpoint '3' 'Bluetooth Stereo' 'HARMAN KARDON'
    # Localized generic endpoint; identity comes solely from its own container.
    New-Endpoint '4' (-join [char[]](0x41A,0x43E,0x43B,0x43E,0x43D,0x43A,0x430)) @('Wireless audio','Aura Studio 3')
    New-Endpoint '5' 'Stereo Headphones' 'Other manufacturer' $true
    New-Endpoint '6' 'Speakers' @()
    New-Endpoint '7' 'HK_ONYX_STUDIO_7' @()
    New-Endpoint '8' 'SoundSticks4' @()
}
function Test-AgentSpeakerRendering([string]$EndpointId) {
    if ($EndpointId -in '5','6') { throw 'Meter queried for unrelated device' }
    $EndpointId -in '1','3','4'
}
$found = @(Get-HarmanKardonSpeaker)
if (($found.EndpointId -join ',') -ne '3,4,2,7,8,1') { throw "Unexpected ranking: $($found.EndpointId)" }
foreach ($item in $found) {
    if ($item.Active -isnot [bool] -or $item.Active -ne ($item.EndpointId -in '1','3','4')) {
        throw "Incorrect activity for $($item.EndpointId)"
    }
}
function Get-AgentSpeakerRenderDevice { New-Endpoint '5' 'Stereo Headphones' 'Other manufacturer' $true }
if (@(Get-HarmanKardonSpeaker).Count) { throw 'Unrelated default endpoint selected' }
function Get-AgentSpeakerRenderDevice {}
if (@(Get-HarmanKardonSpeaker).Count) { throw 'Expected empty discovery' }
function Get-AgentSpeakerRenderDevice {
    New-Endpoint '3' 'Speakers - HK Aura BT' @()
    New-Endpoint '6' 'Speakers - Aura BT' 'Other manufacturer'
}
$aura = @(Get-HarmanKardonSpeaker)
if ($aura.Count -ne 1 -or $aura[0].EndpointId -ne '3' -or -not $aura[0].Active) {
    throw 'Expected active HK Aura BT from its Windows output name'
}
Write-Host 'Speaker helper tests passed.'
