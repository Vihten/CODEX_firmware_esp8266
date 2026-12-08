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
$clip = [CodexLan.SpeakerAudio]::BoardChimeWave()
$hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($clip)).Replace('-','')
if ($hash -ne '7ED34BA88ED3863363328E6D3385A8D459FC9CD923300C17523510C3F34D69B5') { throw 'Unexpected board sound recording' }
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
