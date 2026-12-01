#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/agent_chat_ipc.ps1"
$priorLocal = $env:LOCALAPPDATA
$priorUpdate = $env:LED_FORGE_TRAY_UPDATE
$temp = Join-Path ([IO.Path]::GetTempPath()) ('tray-update-' + [guid]::NewGuid().ToString('N'))
try {
    $env:LOCALAPPDATA = $temp
    $root = Join-Path $temp 'LED Forge/Codex LAN Agent'
    [void][IO.Directory]::CreateDirectory($root)
    [void][IO.Directory]::CreateDirectory("$root/.agent-update-stage")
    [IO.File]::WriteAllText("$root/.agent-update-stage/.poll-receipt",'superseded')
    Copy-Item "$PSScriptRoot/start_agent_supervisor.ps1" $root
    [IO.File]::WriteAllText("$root/codex_lan_agent.ps1",'')
    [IO.File]::WriteAllText("$root/agent_update.ps1", @'
function Repair-AgentGuiRecoveryTask {}
function Get-AgentHubBinding { if ($mode -eq 'hub') { return @{Scope='pinned'} } }
function Test-AgentUpdateReady { $mode -ne 'unavailable' }
function Get-AgentInstalledVersion { 20261201130000L }
function Open-AgentManagementGuard { [IO.MemoryStream]::new() }
function Open-AgentPollLock { [IO.MemoryStream]::new() }
function Assert-AgentPlainPath {}
function Read-AgentActionState {
    if ($mode -eq 'pending' -and $fixture.Tick -ge 3) { return @{confirmed=$false;result='ok'} }
}
function Start-AgentUpdateDownloader($Root,$Direct) {
    if ($Direct) { $fixture.Direct++ }
    $code = if ($Direct -and $mode -eq 'failure') { 1 }
        elseif ($Direct -and $mode -eq 'superseded' -and $fixture.Direct -gt 1) { 42 }
        else { 0 }
    $job = [pscustomobject]@{HasExited=$true;ExitCode=$code;Receipt='fixture'}
    $job | Add-Member ScriptMethod Dispose {}
    return $job
}
'@)
    function Read-FixtureChannel([switch]$Request) {
        $saved = $env:LED_FORGE_TRAY_UPDATE
        try {
            $env:LED_FORGE_TRAY_UPDATE = $fixture.Name
            Get-LocalAgentUpdateStatus -Request:$Request
        } finally { $env:LED_FORGE_TRAY_UPDATE = $saved }
    }
    function Start-Process {
        param($FilePath,$ArgumentList,$WorkingDirectory,$WindowStyle,$RedirectStandardOutput,$RedirectStandardError,[switch]$PassThru)
        if ($ArgumentList -notmatch '-UpdateControlPath "([^"]+)"') { throw 'Missing control' }
        $fixture.Name = $env:LED_FORGE_TRAY_UPDATE
        $map = [IO.MemoryMappedFiles.MemoryMappedFile]::OpenExisting($fixture.Name,'ReadPermissions, ReadWrite')
        try {
            $rules = $map.GetAccessControl().GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])
            if ($rules.Count -ne 1 -or !$rules[0].IdentityReference.Equals([Security.Principal.WindowsIdentity]::GetCurrent().User)) {
                throw 'Unexpected tray channel ACL'
            }
        } finally { $map.Dispose() }
        $proc = [pscustomobject]@{Control=$Matches[1];HasExited=$false;ExitCode=0}
        $proc | Add-Member ScriptMethod WaitForExit {
            param($ms)
            $fixture.Tick++
            $tick = $fixture.Tick
            if (($mode -eq 'join' -and $tick -eq 2) -or ($mode -ne 'join' -and $tick -eq 3)) {
                $fixture.Baseline = $fixture.Direct
                $fixture.First = Read-FixtureChannel -Request
                $fixture.Repeat = Read-FixtureChannel -Request
            }
            if ($tick -eq 6) {
                $fixture.Result = Read-FixtureChannel
                $fixture.Retry = Read-FixtureChannel -Request
            }
            if ($tick -eq 8) {
                $fixture.Cooldown = Read-FixtureChannel
                [IO.File]::WriteAllText("$($this.Control).stop",'')
                $this.HasExited = $true
            }
            return $this.HasExited
        }
        $proc | Add-Member ScriptMethod Dispose {}
        $proc | Add-Member ScriptMethod Kill { $this.HasExited=$true }
        return $proc
    }
    function Start-Sleep { throw "Unexpected supervisor relaunch in $mode. $message" }
    foreach ($mode in 'direct','join','failure','hub','pending','unavailable','superseded') {
        $fixture = @{Tick=0;Direct=0}
        & "$root/start_agent_supervisor.ps1" -InstanceName ('TrayUpdateTest_' + [guid]::NewGuid().ToString('N'))
        $expected = @{direct=3;join=3;failure=4;hub=6;pending=8;unavailable=4;superseded=8}[$mode]
        $expectedExtra = [int]($mode -in @('direct','failure','superseded'))
        if ($fixture.First -ne 1 -or $fixture.Repeat -ne 1 -or $fixture.Result -ne $expected -or
            $fixture.Direct -ne $fixture.Baseline + $expectedExtra -or $fixture.Retry -ne 1 -or $fixture.Cooldown -ne 7) {
            throw "$mode channel/scheduling failure: $($fixture | ConvertTo-Json -Compress)"
        }
        if ((Read-FixtureChannel -Request) -ne -1) { throw 'Stale worker channel remained usable' }
    }
    'PASS: real per-worker IPC, direct check, failure feedback, hub isolation, queue priority, unavailable updater, repeat and stale clicks.'
} finally {
    $env:LOCALAPPDATA = $priorLocal
    $env:LED_FORGE_TRAY_UPDATE = $priorUpdate
    if ([IO.Path]::GetDirectoryName($temp) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($temp) -cmatch '^tray-update-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $temp -Recurse -Force
    }
}
