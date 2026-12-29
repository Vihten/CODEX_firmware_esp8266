param([ValidateSet('Failed', 'Healthy', 'Resume', 'LateEnrollment', 'NoIdentity', 'StopTimeout', 'ForcedHealthy', 'ChatReady', 'ChatMissing')][string]$Scenario = 'Failed')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('lfau-supervisor-' + [guid]::NewGuid().ToString('N'))
$previousLocalAppData = $env:LOCALAPPDATA
$expectCommit = $Scenario -in @('Healthy','Resume','ForcedHealthy','ChatReady')
$chatTrial = $Scenario -in 'ChatReady','ChatMissing'
$forcedStop = $Scenario -in @('ForcedHealthy','StopTimeout')
$mockState = [pscustomobject]@{ Launches = 0; Sleeps = 0; Downloaded = $false; Reloaded = $false; Clock = [DateTime]::UtcNow; PollTimes = @(); Slices = 0; StopEvents = @(); TrialVersion = 0; HungWorker = $null }
try {
    [void][IO.Directory]::CreateDirectory($testRoot)
    foreach ($name in Get-AgentCodeFiles) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $testRoot }
    foreach ($name in @('agent-update-public.xml', 'agent-update-identity.json', 'controller-endpoint.json')) { [IO.File]::WriteAllText((Join-Path $testRoot $name), '{}') }
    if ($Scenario -in @('LateEnrollment', 'NoIdentity')) { [IO.File]::Delete((Join-Path $testRoot 'agent-update-identity.json')) }
    # Use the actual signed transaction, with a disposable publisher and process doubles.
    $env:LOCALAPPDATA = Join-Path $testRoot 'publisher-profile'
    $stage = Join-Path $testRoot '.agent-update-stage'
    $builder = Join-Path $PSScriptRoot '../../tool/build_agent_release.ps1'
    if (-not [IO.File]::Exists($builder)) { $builder = Join-Path $PSScriptRoot 'tool/build_agent_release.ps1' }
    & $builder -Version 2 -OutputDirectory $stage
    Copy-Item -LiteralPath "$stage/agent-update-public.xml" -Destination $testRoot -Force
    [IO.File]::WriteAllText("$testRoot/agent-version.txt",'1')
    # Lifecycle tests mock only the background-poll entry point. The real
    # runspace/result/cancellation adapter is covered by test_supervisor_downloader.
    $supervisorPath = Join-Path $testRoot 'start_agent_supervisor.ps1'
    $supervisorSource = [IO.File]::ReadAllText($supervisorPath)
    $parseTokens = $null; $parseErrors = $null
    $supervisorAst = [Management.Automation.Language.Parser]::ParseInput($supervisorSource, [ref]$parseTokens, [ref]$parseErrors)
    if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
    $pollHelper = $supervisorAst.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Start-AgentUpdateDownloader'
    }, $true)
    if ($null -eq $pollHelper) { throw 'Missing background poll entry point' }
    $mockHelper = 'function Start-AgentUpdateDownloader([string]$Root) { Start-Process -FilePath "mock-only" -ArgumentList "agent_update_download.ps1" -WorkingDirectory $Root -WindowStyle Hidden -PassThru }'
    $supervisorSource = $supervisorSource.Replace($pollHelper.Extent.Text, $mockHelper)
    if ($chatTrial) { $supervisorSource = $supervisorSource.Replace('if ($installedTray -and $loadedHelper) {','if ($true) {') }
    if ($forcedStop -or $Scenario -eq 'Resume' -or $chatTrial) { $supervisorSource = $supervisorSource.Replace('[DateTime]::UtcNow', '$mockState.Clock') }
    [IO.File]::WriteAllText($supervisorPath, $supervisorSource)
    if ($Scenario -eq 'ForcedHealthy') {
        $hungScript = @'
param($UpdateControlPath,$CollectorHost,$Port,$DirectHost,$DirectPort,$DirectHttpPort,$LogPath)
while (-not [IO.File]::Exists("$UpdateControlPath.stop")) { Start-Sleep -Milliseconds 100 }
[IO.File]::WriteAllText("$PSScriptRoot/ignored-stop", '')
Start-Sleep -Seconds 120
'@
        [IO.File]::WriteAllText("$testRoot/codex_lan_agent.ps1", $hungScript)
    }
    $originalHashes = @{}
    foreach ($name in Get-AgentCodeFiles) { $originalHashes[$name] = (Get-FileHash -LiteralPath (Join-Path $testRoot $name)).Hash }
    function Start-Process {
        param($FilePath, $ArgumentList, $WorkingDirectory, $WindowStyle, $RedirectStandardOutput, $RedirectStandardError, [switch]$PassThru)
        $object = [pscustomobject]@{ HasExited = $false; ExitCode = 1; Kind = 'worker'; Calls = 0; Control = '' }
        if ($ArgumentList -like '*agent_update_restart.ps1*') {
            $mockState.Reloaded = $true
            if ($ArgumentList -notmatch '-ParametersBase64 ([A-Za-z0-9+/=]+)') { throw 'Missing typed reload parameters' }
            $parameters = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches[1])) | ConvertFrom-Json
            $restartArguments = Get-AgentSupervisorArguments $parameters $testRoot
            if ($restartArguments -notlike '*start_agent_supervisor.ps1*') { throw 'Wrong reload target' }
            $object.Kind = 'restart'
            return ($object | Add-Member ScriptMethod WaitForExit { param($Milliseconds) $false } -PassThru | Add-Member ScriptMethod Dispose { } -PassThru)
        }
        if ($ArgumentList -like '*agent_update_download.ps1*') {
            if ($Scenario -eq 'NoIdentity' -and (Test-Path -LiteralPath (Join-Path $testRoot 'agent-update-identity.json'))) { throw 'Downloader must start before enrollment' }
            $mockState.Downloaded = $true
            $mockState.PollTimes += $mockState.Clock
            $object.Kind = 'download'; $object.HasExited = $true; $object.ExitCode = 42
        } else {
            $mockState.Launches++
            if ($Scenario -eq 'ForcedHealthy' -and $mockState.Launches -eq 1) {
                $owned = Microsoft.PowerShell.Management\Start-Process @PSBoundParameters
                # Retain an independent handle for assertions and fixture cleanup.
                $mockState.HungWorker = [Diagnostics.Process]::GetProcessById($owned.Id)
                [void]$mockState.HungWorker.Handle
                return $owned
            }
            if ($mockState.Launches -eq 2) {
                $mockState.TrialVersion = Get-AgentInstalledVersion $testRoot
                if (-not [IO.File]::Exists("$testRoot/.agent-update-journal.json")) { throw 'Trial launched without journal' }
                if ($chatTrial) {
                    if (!$env:LED_FORGE_TRAY_HEALTH -or !$env:LED_FORGE_AGENT_PARENT) { throw 'Missing per-worker launch tokens' }
                    $mockState | Add-Member NoteProperty Health ([Threading.EventWaitHandle]::OpenExisting($env:LED_FORGE_TRAY_HEALTH))
                }
                if (!$expectCommit -and !$chatTrial) { $object.Kind = 'failed-worker'; $object.HasExited = $true }
                else {
                    $object.Kind = 'healthy-worker'
                    if ($ArgumentList -notmatch '-UpdateControlPath "([^"]+)"') { throw 'Missing worker control path' }
                    $object.Control = $Matches[1]
                }
            }
            if ($mockState.Launches -gt 2) { throw 'Unexpected third launch' }
        }
        $object | Add-Member ScriptMethod WaitForExit {
            param($Milliseconds)
            $this.Calls++
            if ($this.Kind -eq 'download') { return $true }
            if ($this.Kind -eq 'failed-worker') { return $true }
            if ($Scenario -eq 'LateEnrollment' -and $this.Kind -eq 'worker') { [IO.File]::WriteAllText((Join-Path $testRoot 'agent-update-identity.json'), '{}') }
            if ($this.Kind -eq 'healthy-worker') {
                if ($Milliseconds -eq 15000) {
                    if ($Scenario -eq 'ForcedHealthy') { $mockState.StopEvents += 'trial-grace'; return $false }
                    $this.HasExited = $true; return $true
                }
                if ($Milliseconds -eq 5000) {
                    $mockState.StopEvents += 'trial-join'
                    $this.HasExited = $true; return $true
                }
                if (-not (Test-Path -LiteralPath (Join-Path $testRoot '.agent-update-journal.json'))) { $this.HasExited = $true; return $true }
                [IO.File]::WriteAllText(($this.Control + '.health'), 'mock heartbeat')
                if ($Scenario -eq 'ChatReady') { [void]$mockState.Health.Set() }
                if ($Scenario -in @('Resume','ForcedHealthy') -or $chatTrial) {
                    $mockState.Clock = $mockState.Clock.AddSeconds(1)
                    # First resume with a fresh beat, then resume with the old stale beat.
                    if ($Scenario -eq 'Resume' -and $this.Calls -in @(12,24)) { $mockState.Clock = $mockState.Clock.AddHours(1) }
                    $stamp = if ($this.Calls -eq 24) { $mockState.Clock.AddHours(-1) } else { $mockState.Clock }
                    [IO.File]::SetLastWriteTimeUtc(($this.Control + '.health'), $stamp)
                    $mockState.Slices++
                } else { [Threading.Thread]::Sleep(250) }
                if ($this.Calls -gt 100) { throw 'Supervisor failed to commit healthy worker' }
                return $false
            }
            if ($forcedStop) {
                if ($Milliseconds -eq 15000) {
                    if (-not [IO.File]::Exists("$control.stop")) { throw 'Missing graceful stop request' }
                    $competingPoll = $null
                    try { $competingPoll = Open-AgentPollLock $testRoot } catch [IO.IOException] {}
                    if ($competingPoll) { $competingPoll.Dispose(); throw 'Management poll admitted during install stop' }
                    $mockState.StopEvents += 'grace'
                    return $false
                } elseif ($Milliseconds -eq 5000) {
                    if (-not [IO.File]::Exists("$control.stop") -or (Get-AgentInstalledVersion $testRoot) -ne 1) {
                        throw 'Stop marker lost or files replaced before join'
                    }
                    $mockState.StopEvents += 'join'
                    if ($Scenario -eq 'StopTimeout' -and $mockState.PollTimes.Count -lt 6) { return $false }
                    $this.HasExited = $true
                    return $true
                } elseif ($Milliseconds -eq 250) {
                    if ([IO.File]::Exists("$control.stop") -or [IO.File]::Exists("$testRoot/.agent-update-failed-version.txt")) {
                        throw 'Timeout left a stop or failure marker'
                    }
                    $mockState.Clock = $mockState.Clock.AddSeconds(1)
                    if ($this.Calls -gt 500) { throw 'Same release never retried' }
                    return $false
                }
            }
            if ($Milliseconds -eq 15000) { $this.HasExited = $true; $this.ExitCode = 0; return $true }
            if ($this.Calls -gt 20) { throw 'Supervisor failed to stage update' }
            return $false
        }
        $object | Add-Member ScriptMethod Refresh { }
        $object | Add-Member ScriptMethod Dispose { }
        $object | Add-Member ScriptMethod Kill {
            if ($forcedStop) {
                $mockState.StopEvents += $(if ($this.Kind -eq 'healthy-worker') { 'trial-kill' } else { 'kill' })
                return
            }
            $this.HasExited = $true
        }
        $object
    }
    function Start-Sleep {
        param($Seconds)
        $mockState.Sleeps++
        if ($mockState.Sleeps -ge 2) { throw 'TEST-END' }
    }
    $ended = $false
    try { & (Join-Path $testRoot 'start_agent_supervisor.ps1') -InstanceName ('TestUpdate_' + [guid]::NewGuid().ToString('N')) }
    catch { if ($_.Exception.Message -eq 'TEST-END') { $ended = $true } else { throw } }
    if (($expectCommit -and -not $mockState.Reloaded) -or (-not $expectCommit -and -not $ended) -or
        $mockState.Launches -ne 2 -or $mockState.TrialVersion -ne 2 -or -not $mockState.Downloaded -or
        [IO.File]::Exists("$testRoot/.agent-update-journal.json") -or [IO.File]::ReadAllText("$testRoot/.agent-update-failed-version.txt") -ne '2') {
        $detail = Get-Content -LiteralPath "$testRoot/agent.log" -ErrorAction SilentlyContinue
        throw "Unexpected update lifecycle: $($mockState | ConvertTo-Json -Compress); $detail"
    }
    $package = Test-AgentPackage $testRoot $stage 1
    if ($Scenario -eq 'ChatMissing' -and !(Select-String -Quiet -LiteralPath "$testRoot/agent.log" -SimpleMatch 'no stable heartbeat from chat dispatcher')) {throw 'Missing chat rollback reason'}
    foreach ($name in Get-AgentCodeFiles) {
        $path = Join-Path $testRoot $name
        if ($expectCommit) {
            if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) -cne [Convert]::ToBase64String($package.Files[$name])) {
                throw "Commit differs from signed package: $name"
            }
        } elseif ((Get-FileHash -LiteralPath $path).Hash -ne $originalHashes[$name]) { throw "Rollback differs: $name" }
    }
    if ($Scenario -eq 'ForcedHealthy' -and ($mockState.PollTimes.Count -ne 1 -or
        -not [IO.File]::Exists("$testRoot/ignored-stop") -or -not $mockState.HungWorker.HasExited -or
        ($mockState.HungWorker.ExitTime - $mockState.HungWorker.StartTime).TotalSeconds -lt 30 -or
        ($mockState.StopEvents -join ',') -ne 'trial-grace,trial-kill,trial-join')) {
        throw "Unexpected forced commit sequence: $($mockState.StopEvents)"
    }
    if ($Scenario -eq 'Resume' -and $mockState.Slices -ne 40) { throw "Premature or late commit after sleep ($($mockState.Slices) observations)" }
    if ($Scenario -eq 'StopTimeout') {
        $expected = @(15,30,60,120,120)
        if ($mockState.PollTimes.Count -ne 6 -or (($mockState.StopEvents -join ',') + ',') -ne ('grace,grace,kill,join,' * 6)) { throw 'Unexpected retry or wait count' }
        for ($i=0; $i -lt $expected.Count; $i++) {
            # One simulated second elapses between downloader launch and its completion.
            $gap = ($mockState.PollTimes[$i+1] - $mockState.PollTimes[$i]).TotalSeconds
            if ($gap -ne $expected[$i]+1) { throw "Unexpected retry interval $gap" }
        }
        if (@(Select-String -LiteralPath "$testRoot/agent.log" -SimpleMatch 'deferred: worker exit unconfirmed').Count -ne 4) {
            throw 'Timeout diagnostics were missing or repeated at the cap'
        }
    }
    Write-Host "PASS: $Scenario supervisor lifecycle with signed package, probation and byte-verified commit/rollback. Network polling and supervisor handoff mocked."
} finally {
    if ($mockState.Health) { $mockState.Health.Dispose() }
    if ($mockState.HungWorker) {
        try {
            if (-not $mockState.HungWorker.HasExited) {
                $mockState.HungWorker.Kill()
                if (-not $mockState.HungWorker.WaitForExit(5000)) { throw 'Fixture worker did not terminate' }
            }
        } finally { $mockState.HungWorker.Dispose() }
    }
    $env:LOCALAPPDATA = $previousLocalAppData
    $full = [IO.Path]::GetFullPath($testRoot)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not $full.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe cleanup' }
    if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
}
