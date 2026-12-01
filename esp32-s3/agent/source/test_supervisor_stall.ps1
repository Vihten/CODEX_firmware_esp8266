# Drive the real supervisor loop with an owned-process double and a monotonic test clock.
param(
    [ValidateSet('Exited','Running','Backoff')][string]$StopMode = 'Exited',
    [switch]$OfferedUpdate,
    [switch]$KillTimeout
)
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('supervisor-stall-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
try {
    $source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'start_agent_supervisor.ps1'))
    $source = $source.Replace('[Diagnostics.Stopwatch]::StartNew()', '$fixture.Clock')
    if ($KillTimeout) {
        # Keep the poll below its own timeout when the worker reaches the stall deadline.
        $source = $source.Replace('$downloadTimer = $fixture.Clock', '$downloadTimer = [Diagnostics.Stopwatch]::StartNew()')
    }
    $source = $source.Replace('[DateTime]::UtcNow', '$fixture.Now')
    [IO.File]::WriteAllText("$root/start_agent_supervisor.ps1", $source)
    [IO.File]::WriteAllText("$root/codex_lan_agent.ps1", '')
    [IO.File]::WriteAllText("$root/agent_update.ps1", @"
function Repair-AgentGuiRecoveryTask {}
function Test-AgentUpdateReady { return (`$fixture.Launches -le 1) }
function Open-AgentManagementGuard { [IO.MemoryStream]::new() }
function Open-AgentPollLock { [IO.MemoryStream]::new() }
function Get-AgentHubBinding {}
function Assert-AgentPlainPath {}
function Get-AgentInstalledVersion { 1 }
function Get-AgentFailedVersion { 0 }
function Test-AgentPackage { [pscustomobject]@{Version=2} }
function Install-AgentStagedUpdate { `$fixture.Installs++ }
function Write-AgentDurable(`$Path, `$Bytes) { [IO.File]::WriteAllBytes(`$Path, `$Bytes) }
function Read-AgentActionState {}
function Invoke-AgentPendingAction {}
function Start-AgentUpdateDownloader {
    if (`$fixture.OpenPoll) { throw 'Overlapping polls' }
    `$fixture.OpenPoll = `$true
    `$poll = [pscustomobject]@{ ExitCode = 42 }
    # Cancellation can remain pending in a native call beyond the stall deadline.
    `$poll | Add-Member ScriptProperty HasExited { `$OfferedUpdate -or `$fixture.Launches -gt 1 }
    `$poll | Add-Member ScriptMethod Kill { `$fixture.Cancellations++ }
    `$poll | Add-Member ScriptMethod WaitForExit {
        param(`$ms)
        if (`$ms -ne 5000) { throw 'Unbounded poll cleanup' }
        return `$this.HasExited
    }
    `$poll | Add-Member ScriptMethod Dispose {
        if (-not `$this.HasExited) { throw 'Disposed a running poll' }
        `$fixture.OpenPoll = `$false
        `$fixture.PollDone = `$true
    }
    return `$poll
}
"@)
    $fixture = @{ Launches = 0; Clock = @{ Elapsed = @{ TotalSeconds = 0 } }
        Installs = 0; Cancellations = 0; OpenPoll = $false; UpdateWaits = 0; Now = [DateTime]::UtcNow
        Alive = $false; PollDone = $false; Stops = @(); Sleeps = @(); Kills = 0 }
    function Start-Process {
        param($FilePath,$ArgumentList,$WorkingDirectory,$WindowStyle,$RedirectStandardOutput,$RedirectStandardError,[switch]$PassThru)
        if ($fixture.Alive -or $ArgumentList -notmatch '-UpdateControlPath "([^"]+)"') { throw 'Invalid replacement' }
        $fixture.Control = $Matches[1]
        $fixture.Launches++
        $fixture.Alive = $true
        $fixture.Clock.Elapsed.TotalSeconds = 0
        $proc = [pscustomobject]@{ Control = $Matches[1]; HasExited = $false; ExitCode = 0 }
        $proc | Add-Member ScriptMethod WaitForExit {
            param($ms)
            if ($ms -eq 5000) {
                if ($OfferedUpdate -and $installLock -and -not $ownsStop) {
                    $fixture.Now = $fixture.Now.AddSeconds(5)
                    $fixture.Clock.Elapsed.TotalSeconds += 5
                }
                return $this.HasExited
            }
            if ($ms -notin @(250,15000)) { throw 'Unbounded worker cleanup' }
            if ($this.HasExited) { return $true }
            if ($ms -eq 15000) {
                if (![IO.File]::Exists("$($this.Control).stop")) { throw 'Missing stop request' }
                if ($fixture.Launches -eq 8) {
                    $this.HasExited = $true
                    return $true
                }
                if ($installLock -and $OfferedUpdate -and $fixture.Launches -eq 1 -and -not $ownsStop) {
                    $fixture.UpdateWaits++
                    $fixture.Clock.Elapsed.TotalSeconds += 15
                    $fixture.Now = $fixture.Now.AddSeconds(15)
                    return $false
                }
                $fixture.Stops += $fixture.Clock.Elapsed.TotalSeconds
                return $false
            }
            $clock = $fixture.Clock.Elapsed
            $clock.TotalSeconds += 5
            $fixture.Now = $fixture.Now.AddSeconds(5)
            if ($clock.TotalSeconds -gt 2800) { throw 'Watchdog failed to recover' }
            # A long scan followed by sleep. The poll stays active past the new deadline.
            if (-not $OfferedUpdate -and $fixture.Launches -eq 1 -and $clock.TotalSeconds -eq 290) { $clock.TotalSeconds = 2300 }
            # No poll on this launch: resume must independently grant a full grace period.
            if ($fixture.Launches -eq 2 -and $clock.TotalSeconds -eq 290) { $clock.TotalSeconds = 2300 }
            if (($fixture.Launches -eq 3 -and $clock.TotalSeconds -eq 295) -or
                ($fixture.Launches -eq 7 -and $clock.TotalSeconds -le 310)) {
                $path = "$($this.Control).health"
                [IO.File]::WriteAllText($path,'alive')
                [IO.File]::SetLastWriteTimeUtc($path, [datetime]::UtcNow.Date.AddSeconds($clock.TotalSeconds))
            }
            if ($fixture.Launches -eq 8) {
                [IO.File]::WriteAllText("$($this.Control).stop",'')
                $this.HasExited = $StopMode -eq 'Exited'
            }
            return $this.HasExited
        }
        $proc | Add-Member ScriptMethod Kill { if ($OfferedUpdate -and $installLock -and -not $ownsStop) { return }
            $fixture.Kills++; $this.HasExited = -not $KillTimeout }
        $proc | Add-Member ScriptMethod Refresh {}
        $proc | Add-Member ScriptMethod Dispose { $fixture.Alive = $false }
        return $proc
    }
    function Start-Sleep($Seconds) {
        $fixture.Sleeps += $Seconds
        if ($StopMode -eq 'Backoff' -and $fixture.Sleeps.Count -eq 7) {
            [IO.File]::WriteAllText("$($fixture.Control).stop",'')
        }
        if ($fixture.Sleeps.Count -ge 8) { throw 'Unexpected retry' }
    }
    try { & "$root/start_agent_supervisor.ps1" -InstanceName ('StallTest_' + [guid]::NewGuid().ToString('N')) }
    catch {
        if (-not $KillTimeout -or $_.Exception.Message -notmatch 'Worker termination timed out') { throw }
        if ($fixture.Cancellations -ne 1 -or $fixture.Launches -ne 1 -or $fixture.Installs -ne 0) { throw 'Replaced an unjoined worker' }
        Write-Host 'PASS: bounded termination failure exits before replacement or install.'
        return
    }
    if ($KillTimeout) { throw 'Expected a bounded termination failure' }
    $firstStop = 2600
    if ($OfferedUpdate) {
        $firstStop = $fixture.Stops[0]
        if ($fixture.UpdateWaits -lt 4 -or $firstStop -lt 300 -or $firstStop -gt 340) { throw "Update starved watchdog: $firstStop" }
    } elseif ($fixture.Cancellations -ne 1) { throw 'Expected one poll cancellation' }
    $expectedLaunches = if ($StopMode -eq 'Backoff') { 7 } else { 8 }
    if ($fixture.Installs -ne 0 -or !$fixture.PollDone -or $fixture.Alive -or $fixture.Launches -ne $expectedLaunches -or $fixture.Kills -ne 7 -or
        ($fixture.Sleeps -join ',') -ne '10,20,40,80,120,120,10' -or
        ($fixture.Stops -join ',') -ne "$firstStop,2600,595,300,300,300,610") {
        throw "Unexpected worker lifecycle: $($fixture | ConvertTo-Json -Depth 4)"
    }
    Write-Host 'PASS: stalls, missing heartbeat, suspension, active polls and update stop retries, healthy reset, bounded retry and explicit stop.'
} finally {
    $target = (Resolve-Path -LiteralPath $root).Path
    if ([IO.Path]::GetDirectoryName($target) -ne [IO.Path]::GetTempPath().TrimEnd('\')) { throw 'Unsafe fixture path' }
    Remove-Item -LiteralPath $target -Recurse -Force
}
