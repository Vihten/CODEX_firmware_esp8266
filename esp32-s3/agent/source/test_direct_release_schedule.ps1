param([switch]$KnownBoard)
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('direct-schedule-' + [guid]::NewGuid().ToString('N'))
try {
    [void][IO.Directory]::CreateDirectory("$root/.agent-update-stage")
    [IO.File]::WriteAllText("$root/.agent-update-stage/.poll-receipt",'another-poll')
    if ($KnownBoard) { [IO.File]::WriteAllText("$root/controller-endpoint.json",'{}') }
    $source = [IO.File]::ReadAllText("$PSScriptRoot/start_agent_supervisor.ps1")
    $source = $source.Replace('[Diagnostics.Stopwatch]::StartNew()', '$fixture.Clock').Replace('[DateTime]::UtcNow','$fixture.Now')
    [IO.File]::WriteAllText("$root/start_agent_supervisor.ps1",$source)
    [IO.File]::WriteAllText("$root/codex_lan_agent.ps1",'')
    $fixture = @{Clock=@{Elapsed=@{TotalSeconds=0}};Now=[datetime]::UtcNow;Direct=@();Management=@();Requested=$false;Installs=0}
    [IO.File]::WriteAllText("$root/agent_update.ps1", @'
function Repair-AgentGuiRecoveryTask {}
function Get-AgentInstalledVersion { 20261201130000L }
function Get-AgentHubBinding {}
function Test-AgentUpdateReady { $true }
function Open-AgentPollLock { [IO.MemoryStream]::new() }
function Open-AgentManagementGuard { [IO.MemoryStream]::new() }
function Read-AgentActionState {}
function Assert-AgentPlainPath {}
function Test-AgentPackage { $fixture.Installs++; throw 'Superseded stage accepted' }
function Start-AgentUpdateDownloader($Root,$Direct) {
    $now = $fixture.Clock.Elapsed.TotalSeconds
    if ($Direct) {
        $fixture.Direct += $now
        # Two network failures, a completed no-op, a superseded stage, then a no-op.
        $code = @(1,1,0,42,0)[$fixture.Direct.Count - 1]
    } else {
        $fixture.Management += $now
        $code = 1
        if ($fixture.Direct.Count -eq 3 -and !$fixture.Requested) {
            $fixture.Requested = $true
            $code = 43
        }
    }
    $job = [pscustomobject]@{HasExited=$true;ExitCode=$code;Receipt='original-poll'}
    $job | Add-Member ScriptMethod Dispose {}
    return $job
}
'@)
    function Start-Process {
        param($FilePath,$ArgumentList,$WorkingDirectory,$WindowStyle,$RedirectStandardOutput,$RedirectStandardError,[switch]$PassThru)
        if ($ArgumentList -notmatch '-UpdateControlPath "([^"]+)"') { throw 'Missing control' }
        $proc = [pscustomobject]@{Control=$Matches[1];HasExited=$false;ExitCode=0}
        $proc | Add-Member ScriptMethod WaitForExit {
            param($ms)
            $fixture.Now = $fixture.Now.AddSeconds(5)
            $fixture.Clock.Elapsed.TotalSeconds += 5
            [IO.File]::WriteAllText("$($this.Control).health",'ok')
            [IO.File]::SetLastWriteTimeUtc("$($this.Control).health",$fixture.Now)
            if ($fixture.Direct.Count -ge 5 -or $fixture.Clock.Elapsed.TotalSeconds -gt 2400) {
                [IO.File]::WriteAllText("$($this.Control).stop",'')
                $this.HasExited=$true
            }
            return $this.HasExited
        }
        $proc | Add-Member ScriptMethod Dispose {}
        $proc | Add-Member ScriptMethod Kill { $this.HasExited=$true }
        return $proc
    }
    & "$root/start_agent_supervisor.ps1" -InstanceName ('Schedule_' + [guid]::NewGuid().ToString('N'))
    $times = $fixture.Direct
    if ($times.Count -ne 5 -or $times[0] -ne (5 + 5 * [int]$KnownBoard.IsPresent) -or $times[1]-$times[0] -ne 65 -or
        $times[2]-$times[1] -ne 125 -or $times[3]-$times[2] -gt 25 -or $times[4]-$times[3] -ne 1805 -or
        $fixture.Management.Count -lt 100 -or $fixture.Installs -ne 0 -or !$fixture.Requested) {
        throw "Schedule, management fairness or receipt failure. Direct checks at $times"
    }
    'PASS: startup, offline management, exponential retry, authenticated-trigger scheduling, steady interval and superseded stage.'
} finally {
    if ([IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($root) -cmatch '^direct-schedule-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
