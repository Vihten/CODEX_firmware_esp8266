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
$clip = [OfficeChat.BoardSounds]::Wave('fart',100)
if ([BitConverter]::ToInt32($clip,40) -ne $clip.Length-44 -or [BitConverter]::ToInt32($clip,4) -ne $clip.Length-8) { throw 'Invalid WAV sizes' }
$lead = 8820*2
$tail = 2205*2
$peak = 0
for ($i=44;$i -lt 44+$lead;$i+=2) { $peak=[Math]::Max($peak,[Math]::Abs([int][BitConverter]::ToInt16($clip,$i))) }
if ($peak -lt 1 -or $peak -gt 65) { throw 'Missing or loud Bluetooth lead-in' }
if ($clip[($clip.Length-$tail)..($clip.Length-1)] -ne 0) { throw 'Expected release silence' }
# Recreate the original WAV to check that the selected recording is unchanged.
$original = [byte[]]::new($clip.Length-$lead-$tail)
[Array]::Copy($clip,$original,44)
[Array]::Copy($clip,44+$lead,$original,44,$original.Length-44)
[BitConverter]::GetBytes([int]($original.Length-8)).CopyTo($original,4)
[BitConverter]::GetBytes([int]($original.Length-44)).CopyTo($original,40)
$hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($original)).Replace('-','')
if ($hash -ne 'D9F5C8A26276192ECE6ED3075A1351E97E1537226AEECF988A7D144918C40A8C') { throw 'Unexpected board sound recording' }
$previousEnergy = -1.0
foreach ($gain in 0, 50, 100, 200, 400) {
    $wave = [OfficeChat.BoardSounds]::Wave('fart',$gain)
    $energy = 0.0
    for ($i=44; $i -lt $wave.Length; $i+=2) {
        $sample = [double][BitConverter]::ToInt16($wave,$i)
        if ([Math]::Abs($sample) -gt 32441) { throw "Unbounded peak at $gain%" }
        $energy += $sample * $sample
    }
    if (($gain -eq 0 -and $energy -ne 0) -or $energy -le $previousEnergy) { throw "Incorrect gain at $gain%" }
    $previousEnergy = $energy
}
$hashes = @{}
foreach ($id in 'bell','pulse','rise','mute') {
    $wave = [OfficeChat.BoardSounds]::Wave($id,200)
    $digest = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($wave))
    if ($hashes[$digest]) { throw "Duplicate preset $id" }
    $hashes[$digest] = $true
    $nonzero = $false
    for ($i=44; $i -lt $wave.Length; $i+=2) {
        if ([BitConverter]::ToInt16($wave,$i) -ne 0) { $nonzero=$true; break }
    }
    if ($nonzero -ne ($id -ne 'mute') -or $wave.Length -gt 88244) { throw "Unexpected sound preset $id" }
}
Assert-Throws { [OfficeChat.BoardSounds]::Wave('unsupported',200) } 'Unknown board sound'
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
