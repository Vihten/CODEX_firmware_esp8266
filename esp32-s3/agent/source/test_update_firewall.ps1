#requires -Version 5.1
# Test the actual packaged handoff. Both process launches and all firewall
# operations are doubles. No production installation or administrative rights.
param([Parameter(Mandatory)][string]$BootstrapDirectory)
$ErrorActionPreference='Stop'
$oldLocal=$env:LOCALAPPDATA
$temp=Join-Path ([IO.Path]::GetTempPath()) ('office-network-'+[guid]::NewGuid().ToString('N'))
try {
    . (Join-Path $PSScriptRoot 'test_peer_firewall.ps1')
    $fixture.failed=$false
    $fixture.launches=0
    $fixture.restarts=0
    $fixture.notices=0
    $rules.Clear()
    $env:LOCALAPPDATA=$temp
    $root=Join-Path $temp 'LED Forge\Codex LAN Agent'
    $backup=Join-Path $root '.agent-update-backup'
    [void][IO.Directory]::CreateDirectory($backup)
    foreach ($name in 'agent_update_restart.ps1','agent_update.ps1') {
        Copy-Item -LiteralPath (Join-Path $BootstrapDirectory $name) -Destination $root
    }
    $restart=Join-Path $root 'agent_update_restart.ps1'
    if (![IO.File]::ReadAllText($restart).Contains([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'configure_peer_firewall.ps1')))) {
        throw 'Not using the exact packaged helper'
    }
    function Add-Type { $fixture.notices++; throw 'Suppress test notification' }
    $mockElevation=${function:Start-Process}
    function Start-Process($FilePath,$Verb,$WorkingDirectory,$WindowStyle,[switch]$Wait,[switch]$PassThru,$ArgumentList) {
        if (!$Verb) {
            if ($ArgumentList -notlike '*start_agent_supervisor.ps1*' -or $WorkingDirectory -ne $root) { throw 'Unexpected launch' }
            $fixture.restarts++
            return
        }
        if ($fixture.restarts -ne $fixture.expected) {throw 'Attempted elevation before relaunch'}
        & $mockElevation @PSBoundParameters
    }
    function Test-Handoff([int]$Current, [int]$Previous, [int]$Requests, [string]$Instance='LEDForgeCodexLanAgentSupervisor') {
        [IO.File]::WriteAllText("$root\agent-version.txt",[string]$Current)
        [IO.File]::WriteAllText("$root\.agent-update-failed-version.txt",[string]$Current)
        [IO.File]::WriteAllText("$backup\agent-version.txt",[string]$Previous)
        $params=@{CollectorHost='127.0.0.1';DirectHost='127.0.0.1';Port=4212;DirectPort=4210;DirectHttpPort=80;LogPath="$root\agent.log";InstanceName=$Instance}
        $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($params|ConvertTo-Json -Compress)))
        $fixture.expected=$fixture.restarts+1
        & $restart -OldProcessId 2147483647 -OldStartTicks 1 -ParametersBase64 $encoded
        if ($fixture.restarts -ne $fixture.expected -or $fixture.launches -ne $Requests) {
            throw "Bad handoff: $Current / $Previous, expected $Requests UAC attempts, got $($fixture.launches)"
        }
    }
    Test-Handoff 2 1 0 'OtherAgent'
    Test-Handoff 1 1 0
    foreach ($file in '.agent-update-journal.json','.skip-peer-firewall') {
        [IO.File]::WriteAllText("$root\$file",'1')
        Test-Handoff 2 1 0
        [IO.File]::Delete("$root\$file")
    }
    Test-Handoff 2 1 1
    if ($rules.Count -ne 4) {throw 'Rules not installed'}
    Test-Handoff 3 2 1
    if ($fixture.notices -ne 1) {throw 'Unexpected notice when ready'}
    $rules.Clear()
    $fixture.decline=$true
    Test-Handoff 4 3 2
    Test-Handoff 4 3 2
    if ($rules.Count -or !(Select-String -LiteralPath "$root\agent.log" -Pattern 'consent declined' -Quiet)) {throw 'Decline misreported'}
    $fixture.decline=$false
    $fixture.failed=$true
    Test-Handoff 5 4 3
    if (!(Select-String -LiteralPath "$root\agent.log" -Pattern 'check failed' -Quiet)) {throw 'Missing failure record'}
    $fixture.failed=$false
    Test-Handoff 6 5 4
    if ($rules.Count -ne 4) {throw 'Repair retry failed'}
    $rules.Remove('LEDForge.DirectPeerChat.TCP.4215.Office')
    $rules.Remove('LEDForge.DirectPeerChat.UDP.4214.Office')
    $fixture.profiles=4
    Test-Handoff 7 6 5
    if ($rules.Count -ne 4) {throw 'Public migration failed'}
    Test-Handoff 8 7 5
    'PASS signed handoff, relaunch first, no standalone helper, scoped repair, no duplicate, opt-out, rollback, UAC refusal and recovery'
} finally {
    $env:LOCALAPPDATA=$oldLocal
    $path=[IO.Path]::GetFullPath($temp)
    if ([IO.Path]::GetDirectoryName($path) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($path) -match '^office-network-[a-f0-9]{32}$' -and [IO.Directory]::Exists($path)) {
        [IO.Directory]::Delete($path,$true)
    }
}
