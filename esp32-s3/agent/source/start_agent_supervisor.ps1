[CmdletBinding()]
param(
    [ValidatePattern('^[a-zA-Z0-9._:-]+$')]
    [string]$CollectorHost = '255.255.255.255',
    [ValidateRange(1, 65535)] [int]$Port = 4212,
    [ValidatePattern('^[a-zA-Z0-9._:-]+$')]
    [string]$DirectHost = '10.0.80.227',
    [ValidateRange(1, 65535)] [int]$DirectPort = 4210,
    [ValidateRange(1, 65535)] [int]$DirectHttpPort = 80,
    [string]$LogPath = '',
    [ValidatePattern('\A[a-zA-Z0-9_-]+\z')]
    [string]$InstanceName = 'LEDForgeCodexLanAgentSupervisor',
    [switch]$OpenOfficeChat
)

function Start-AgentUpdateDownloader([string]$Root, [bool]$Direct = $false) {
    # ConsoleHost can allocate conhost even with CREATE_NO_WINDOW and redirected
    # handles. Run the unchanged signed-update helper in an isolated runspace.
    $receipt = [guid]::NewGuid().ToString('N')
    $worker = [PowerShell]::Create()
    try {
        [void]$worker.AddScript({
            param($Root,$Direct,$Receipt)
            $ErrorActionPreference = 'Stop'
            try {
                . (Join-Path $Root 'agent_update.ps1')
                $requested = $false
                if (Save-AgentRemoteUpdate $Root (Join-Path $Root '.agent-update-stage') -Direct:$Direct -Receipt $Receipt -CheckRequested ([ref]$requested)) { return 42 }
                if ($requested) { return 43 }
                return 0
            } catch { return 1 }
        }).AddArgument($Root).AddArgument($Direct).AddArgument($receipt)
        $task = [pscustomobject]@{ Worker = $worker; Pending = $worker.BeginInvoke(); Received = $false;
            Receipt = $receipt; Code = 1; Closed = $false; Stopping = $null }
        $task | Add-Member ScriptProperty HasExited { $this.Pending.IsCompleted -and (!$this.Stopping -or $this.Stopping.IsCompleted) }
        $task | Add-Member ScriptProperty ExitCode {
            if (-not $this.Pending.IsCompleted) { return $null }
            if (-not $this.Received) {
                try {
                    $result = $this.Worker.EndInvoke($this.Pending)
                    if (-not $this.Worker.HadErrors -and $result.Count -eq 1 -and $result[0] -in @(0, 1, 42, 43)) {
                        $this.Code = [int]$result[0]
                    }
                } catch { $this.Code = 1 }
                finally { $this.Received = $true }
            }
            return $this.Code
        }
        $task | Add-Member ScriptMethod WaitForExit {
            param([int]$Milliseconds = -1)
            if ($this.Stopping) { return $this.Stopping.AsyncWaitHandle.WaitOne($Milliseconds) -and $this.Pending.IsCompleted }
            return $this.Pending.AsyncWaitHandle.WaitOne($Milliseconds)
        }
        $task | Add-Member ScriptMethod Kill {
            if (-not $this.Stopping -and -not $this.Pending.IsCompleted) { $this.Stopping = $this.Worker.BeginStop($null, $null) }
        }
        $task | Add-Member ScriptMethod Dispose {
            if ($this.Closed) { return }
            if (-not $this.HasExited) { throw 'Cannot dispose an active poll' }
            try {
                if ($this.Stopping) {
                    $this.Worker.EndStop($this.Stopping)
                    $this.Stopping.AsyncWaitHandle.Close()
                }
                if (-not $this.Received) {
                    try { [void]$this.Worker.EndInvoke($this.Pending) } catch { }
                    $this.Received = $true
                }
                $this.Pending.AsyncWaitHandle.Close()
            } finally { $this.Worker.Dispose(); $this.Closed = $true }
        }
        return $task
    } catch { $worker.Dispose(); throw }
}

$ErrorActionPreference = 'Stop'
if ($OpenOfficeChat) {
    . (Join-Path $PSScriptRoot 'agent_update.ps1')
    if (Open-AgentOfficeChat $PSScriptRoot) { exit 0 }
    exit 1
}
$worker = Join-Path $PSScriptRoot 'codex_lan_agent.ps1'
if (-not (Test-Path -LiteralPath $worker)) { throw "Missing worker: $worker" }
if ([string]::IsNullOrWhiteSpace($LogPath)) { $LogPath = Join-Path $PSScriptRoot 'agent.log' }
$LogPath = [IO.Path]::GetFullPath($LogPath)
if ($LogPath.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0 -or $LogPath.Contains('"') -or $LogPath.EndsWith('\')) { throw 'Invalid log path' }
$mutex = [Threading.Mutex]::new($false, "Local\$InstanceName")
$ownsMutex = $false
$child = $null
$download = $null
$downloadTimer = $null
$discardPoll = $false
$updateHelper = Join-Path $PSScriptRoot 'agent_update.ps1'
$updatesEnabled = $false
$pendingHealth = $false
$reloadRequired = $false
$healthySince = $null
$nextUpdatePoll = [DateTime]::MinValue
$directClock = [Diagnostics.Stopwatch]::StartNew()
$directDue = 0
$directRetry = 0
$nextTrayCheck = 0
$directPoll = $false
$managementFirst = $true
$stopRetrySeconds = 0
$stallRetrySeconds = 0
$loadedHelper = ''
$managementContext = $null
$control = Join-Path $PSScriptRoot ('.agent-worker-' + [guid]::NewGuid().ToString('N'))
$installedTray = $PSScriptRoot -eq (Join-Path $env:LOCALAPPDATA 'LED Forge\Codex LAN Agent')
try {
    try { $ownsMutex = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
    if (-not $ownsMutex) { return }
    if (Test-Path -LiteralPath $updateHelper) {
        . $updateHelper
        $loadedHelper = [IO.File]::ReadAllText($updateHelper)
        # Recover before launching any worker; no network operation precedes recovery.
        if (Test-Path -LiteralPath (Join-Path $PSScriptRoot '.agent-update-journal.json')) {
            Restore-AgentUpdate $PSScriptRoot
        }
        try { Repair-AgentGuiRecoveryTask $PSScriptRoot }
        catch { Add-Content -LiteralPath $LogPath -Value "Recovery launcher migration failed: $($_.Exception.Message)" }
        $updatesEnabled = Test-AgentUpdateReady $PSScriptRoot
    }
    if ($installedTray -and $InstanceName -eq 'LEDForgeCodexLanAgentSupervisor' -and $loadedHelper) {
        try { Sync-AgentChatShortcut $PSScriptRoot }
        catch { Add-Content -LiteralPath $LogPath -Value "Office chat shortcut unavailable: $($_.Exception.Message)" }
    }
    $arguments = @(
        '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden'
        "-File `"$worker`""
        $(if ($installedTray) { '-EnableChat' })
        "-CollectorHost `"$CollectorHost`" -Port $Port"
        "-DirectHost `"$DirectHost`" -DirectPort $DirectPort -DirectHttpPort $DirectHttpPort"
        "-LogPath `"$LogPath`""
        "-UpdateControlPath `"$control`""
    ) -join ' '
    while ($true) {
        $startedProvisional = $pendingHealth
        $restartEvent = $trayHealth = $lastTrayPulse = $null
        $updateMap = $updateView = $null
        $trayCheckPending = $false
        $trayRestart = $false
        $ownsStop = $false
        $stalled = $false
        $restartDelay = 10
        try {
            if ($loadedHelper) {
                $guard = Open-AgentManagementGuard $PSScriptRoot
                try {
                    $state = Read-AgentActionState $PSScriptRoot
                    if ($null -ne $state) {
                        try { $currentEndpoint = Get-AgentManagementEndpoint $PSScriptRoot } catch { $currentEndpoint = $null }
                        if ($state.device -ine $currentEndpoint.Device -or "$($state.scope)" -cne "$($currentEndpoint.Scope)") { $state = $null }
                    }
                    if ($null -ne $state -and $state.action -eq 'uninstall' -and -not $state.confirmed) {
                        $managementContext = Get-AgentRemovalContext $PSScriptRoot $state
                        $installedVersion = $managementContext.Version
                        if (-not $state.PSObject.Properties['version']) { $state | Add-Member NoteProperty version $installedVersion; Write-AgentActionState $PSScriptRoot $state }
                        $outcome = Invoke-AgentPendingAction $PSScriptRoot $null $control
                        if ($outcome -eq 'uninstall') { Wait-AgentUninstallAck $PSScriptRoot $managementContext $loadedHelper; return }
                    } elseif ($null -ne $state -and $state.action -eq 'uninstall' -and $state.result -eq 'ok') { return }
                    elseif ($null -ne $state) { [void](Invoke-AgentPendingAction $PSScriptRoot $null $control) }
                } finally { $guard.Dispose() }
            }
            if ([IO.File]::Exists("$control.stop")) { return }
            $previousRestart = $env:LED_FORGE_TRAY_RESTART
            $previousUpdate = $env:LED_FORGE_TRAY_UPDATE
            $previousParent = $env:LED_FORGE_AGENT_PARENT
            $previousHealth = $env:LED_FORGE_TRAY_HEALTH
            try {
                $env:LED_FORGE_AGENT_PARENT = "$PID/" + [Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().Ticks
                $env:LED_FORGE_TRAY_HEALTH = $null
                $env:LED_FORGE_TRAY_RESTART = $null
                $env:LED_FORGE_TRAY_UPDATE = $null
                if ($installedTray -and $loadedHelper) {
                    $name = 'Local\LEDForgeTrayRestart-' + [guid]::NewGuid().ToString('N')
                    $acl = [Security.AccessControl.EventWaitHandleSecurity]::new()
                    $acl.AddAccessRule([Security.AccessControl.EventWaitHandleAccessRule]::new(
                        [Security.Principal.WindowsIdentity]::GetCurrent().User, 'FullControl', 'Allow'))
                    $created = $false
                    $restartEvent = [Threading.EventWaitHandle]::new($false,'ManualReset',$name,[ref]$created,$acl)
                    if (-not $created) { throw 'Worker restart event already exists' }
                    $env:LED_FORGE_TRAY_RESTART = $name
                    if ($startedProvisional) {
                        $healthName = 'Local\LEDForgeTrayHealth-' + [guid]::NewGuid().ToString('N')
                        $trayHealth = [Threading.EventWaitHandle]::new($false,'AutoReset',$healthName,[ref]$created,$acl)
                        if (!$created) { throw 'Worker health event already exists' }
                        $env:LED_FORGE_TRAY_HEALTH = $healthName
                    }
                    try {
                        $updateName = 'Local\LEDForgeTrayUpdate-' + [guid]::NewGuid().ToString('N')
                        $mapAcl = [IO.MemoryMappedFiles.MemoryMappedFileSecurity]::new()
                        $mapAcl.SetAccessRuleProtection($true,$false)
                        $mapAcl.AddAccessRule([Security.AccessControl.AccessRule[IO.MemoryMappedFiles.MemoryMappedFileRights]]::new(
                            [Security.Principal.WindowsIdentity]::GetCurrent().User,'FullControl','Allow'))
                        $updateMap = [IO.MemoryMappedFiles.MemoryMappedFile]::CreateNew($updateName,4,'ReadWrite','None',$mapAcl,'None')
                        $updateView = $updateMap.CreateViewAccessor(0,4,'ReadWrite')
                        $env:LED_FORGE_TRAY_UPDATE = $updateName
                    } catch {
                        Add-Content -LiteralPath $LogPath -Value "Tray update control unavailable: $($_.Exception.Message)" -ErrorAction SilentlyContinue
                    }
                }
                $child = Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $arguments -WorkingDirectory $PSScriptRoot -WindowStyle Hidden -RedirectStandardOutput (Join-Path $PSScriptRoot 'worker-output.log') -RedirectStandardError (Join-Path $PSScriptRoot 'worker-error.log') -PassThru
            } finally {
                $env:LED_FORGE_TRAY_RESTART = $previousRestart
                $env:LED_FORGE_TRAY_UPDATE = $previousUpdate
                $env:LED_FORGE_AGENT_PARENT = $previousParent
                $env:LED_FORGE_TRAY_HEALTH = $previousHealth
            }
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $lastCheck = 0
            $updateStopSeconds = 0
            $lastProgress = 0
            $healthyStart = 0
            $heartbeat = 0
            if ($pendingHealth) {
                $lastHealthCheck = [DateTime]::UtcNow
                $healthDeadline = $lastHealthCheck.AddSeconds(60)
            }
            while (-not $child.WaitForExit(250)) {
                if ([IO.File]::Exists("$control.stop")) {
                    [void]$child.WaitForExit(15000)
                    return
                }
                if ($reloadRequired) { break }
                if ($trayCheckPending -and $directClock.Elapsed.TotalSeconds -ge $trayCheckDeadline) {
                    $updateView.Write(0,[int]4)
                    $trayCheckPending = $false
                }
                if ($updateView -and $updateView.ReadInt32(0) -eq 1) {
                    try {
                        if ($trayCheckPending) { $updateView.Write(0,[int]2) }
                        elseif ($directClock.Elapsed.TotalSeconds -lt $nextTrayCheck) { $updateView.Write(0,[int]7) }
                        else {
                            $nextTrayCheck = $directClock.Elapsed.TotalSeconds + 60
                            if (Get-AgentHubBinding $PSScriptRoot) { $updateView.Write(0,[int]6) }
                            elseif ($pendingHealth -or ($restartEvent -and $restartEvent.WaitOne(0))) { $updateView.Write(0,[int]8) }
                            elseif (-not (Test-AgentUpdateReady $PSScriptRoot) -or (Get-AgentInstalledVersion $PSScriptRoot) -lt 20261201130000) {
                                $updateView.Write(0,[int]4)
                            } else {
                                $state = Read-AgentActionState $PSScriptRoot
                                if ($state -and -not $state.confirmed) { $updateView.Write(0,[int]8) }
                                else {
                                    $trayCheckPending = $true
                                    $trayCheckDeadline = $directClock.Elapsed.TotalSeconds + 255
                                    $updateView.Write(0,[int]2)
                                    # Join a direct check in flight, or take the next available release turn.
                                    $directDue = 0
                                }
                            }
                        }
                    } catch { $updateView.Write(0,[int]4) }
                }
                if ($pendingHealth) {
                    $now = [DateTime]::UtcNow
                    if ($now -lt $lastHealthCheck -or ($now - $lastHealthCheck).TotalSeconds -ge 8) {
                        # Missed an entire heartbeat freshness window. Revalidate after resume.
                        $healthySince = $null
                        $lastTrayPulse = $null
                        $healthDeadline = $now.AddSeconds(60)
                    }
                    $lastHealthCheck = $now
                    $stamp = [IO.File]::GetLastWriteTimeUtc("$control.health")
                    $fresh = $stamp -gt $now.AddSeconds(-8) -and $stamp -le $now
                    if ($trayHealth) {
                        if ($trayHealth.WaitOne(0)) { $lastTrayPulse = $now }
                        $fresh = $fresh -and $lastTrayPulse -and $lastTrayPulse -gt $now.AddSeconds(-8)
                    }
                    if ($fresh) {
                        if ($null -eq $healthySince) { $healthySince = $now }
                        if ($now -ge $healthySince.AddSeconds(15)) {
                            Complete-AgentUpdate $PSScriptRoot
                            $pendingHealth = $false
                            $reloadRequired = $true
                            break
                        }
                    } else { $healthySince = $null }
                    if ($pendingHealth -and $now -ge $healthDeadline) {
                        $reason = if ($trayHealth -and (!$lastTrayPulse -or $lastTrayPulse -le $now.AddSeconds(-8))) { 'chat dispatcher' } else { 'agent worker' }
                        Add-Content -LiteralPath $LogPath -Value "Update rollback: no stable heartbeat from $reason." -ErrorAction SilentlyContinue
                        break
                    }
                    continue
                }
                # Sample local progress independently of network traffic and wall-clock changes.
                $seconds = $watch.Elapsed.TotalSeconds
                if ($seconds - $lastCheck -ge 5) {
                    if ($seconds - $lastCheck - $updateStopSeconds -gt 15) {
                        # Resume or a blocked supervisor operation: observe a new full window.
                        $lastProgress = $healthyStart = $seconds
                    }
                    $lastCheck = $seconds
                    $updateStopSeconds = 0
                    $stamp = [IO.File]::GetLastWriteTimeUtc("$control.health").Ticks
                    if ([IO.File]::Exists("$control.health") -and $stamp -ne $heartbeat) {
                        if ($heartbeat -eq 0 -or $seconds - $lastProgress -gt 15) { $healthyStart = $seconds }
                        $lastProgress = $seconds
                        $heartbeat = $stamp
                        if ($seconds - $healthyStart -ge 300) { $stallRetrySeconds = 0 }
                    }
                }
                if ($lastCheck - $lastProgress -ge 300) {
                    if ([IO.File]::Exists("$control.stop")) { return }
                    # The existing finally block joins the owned worker before relaunch.
                    try { [IO.File]::Open("$control.stop", [IO.FileMode]::CreateNew).Dispose() }
                    catch [IO.IOException] { if ([IO.File]::Exists("$control.stop")) { return }; throw }
                    $ownsStop = $true
                    if ($download -and -not $discardPoll) {
                        $discardPoll = $true
                        $download.Kill()
                    }
                    [void]$child.WaitForExit(15000)
                    $stalled = $true
                    $stallRetrySeconds = [Math]::Min(120, [Math]::Max(10, 2 * $stallRetrySeconds))
                    $restartDelay = $stallRetrySeconds
                    break
                }
                if ($download -and -not $discardPoll -and -not $download.HasExited -and
                    ($downloadTimer.Elapsed.TotalSeconds -ge $pollTimeoutSeconds -or ($restartEvent -and $restartEvent.WaitOne(0)))) {
                    $discardPoll = $true
                    $download.Kill()
                }
                if ($null -ne $download -and $download.HasExited) {
                    $pollCode = if ($discardPoll) { 1 } else { $download.ExitCode }
                    $ready = $pollCode -eq 42
                    $trayStage = $trayCheckPending -and $directPoll -and $ready
                    $receipt = $download.Receipt
                    if ($directPoll) {
                        if ($trayCheckPending) {
                            if (-not $trayStage) {
                                $status = if ($pollCode -eq 0) { 3 } else { 4 }
                                if ($pollCode -eq 0) {
                                    # A pin or management action may have arrived while the click waited.
                                    try {
                                        $action = Read-AgentActionState $PSScriptRoot
                                        if (Get-AgentHubBinding $PSScriptRoot) { $status = 6 }
                                        elseif ($action -and -not $action.confirmed) { $status = 8 }
                                    } catch { $status = 4 }
                                }
                                $updateView.Write(0,[int]$status)
                            }
                            $trayCheckPending = $false
                        }
                        if ($pollCode -eq 1) {
                            $directRetry = [Math]::Min(1800, [Math]::Max(60, 2 * $directRetry))
                            $directDue = $directClock.Elapsed.TotalSeconds + $directRetry
                        } else {
                            $directRetry = 0
                            $directDue = $directClock.Elapsed.TotalSeconds + 1800
                        }
                    } elseif ($pollCode -eq 43) { $directDue = 0 }
                    $download.Dispose(); $download = $null
                    if ($discardPoll) {
                        $discardPoll = $false
                        $nextUpdatePoll = [DateTime]::UtcNow.AddSeconds(15)
                    }
                    $guard = Open-AgentManagementGuard $PSScriptRoot
                    try {
                        $state = Read-AgentActionState $PSScriptRoot
                        if ($null -ne $state -and $state.result -eq 'pending') {
                            try { $endpoint = Get-AgentManagementEndpoint $PSScriptRoot } catch { continue }
                            if ($state.device -ine $endpoint.Device -or "$($state.scope)" -cne "$($endpoint.Scope)") { continue }
                            if ($state.action -eq 'uninstall') {
                                $managementContext = Get-AgentRemovalContext $PSScriptRoot $state
                                $installedVersion = $managementContext.Version
                                $state | Add-Member NoteProperty version $installedVersion -Force
                                Write-AgentActionState $PSScriptRoot $state
                            }
                            try { $outcome = Invoke-AgentPendingAction $PSScriptRoot $child $control }
                            catch { [IO.File]::Delete("$control.stop"); continue }
                            if ($outcome -eq 'uninstall') { Wait-AgentUninstallAck $PSScriptRoot $managementContext $loadedHelper; return }
                            if ($child.HasExited) { [IO.File]::Delete("$control.stop") }
                            if ($outcome -eq 'restart') { break }
                        }
                        if ($ready) {
                          $installLock = $null
                          try {
                            # No other poll may replace the staged files or queue a conflicting action during the stop.
                            $installLock = Open-AgentPollLock $PSScriptRoot
                            $state = Read-AgentActionState $PSScriptRoot
                            if (($state -and -not $state.confirmed) -or ($restartEvent -and $restartEvent.WaitOne(0))) { continue }
                            $stage = Join-Path $PSScriptRoot '.agent-update-stage'
                            if ($receipt) {
                                $stamp = Join-Path $stage '.poll-receipt'
                                Assert-AgentPlainPath $stamp
                                if ([IO.File]::ReadAllText($stamp) -cne $receipt) { continue }
                            }
                            $hub = Get-AgentHubBinding $PSScriptRoot
                            $scopePath = Join-Path $stage '.management-scope'
                            Assert-AgentPlainPath $scopePath
                            if ($receipt -and -not [IO.File]::Exists($scopePath)) { throw 'Missing staged management scope' }
                            $scope = if ([IO.File]::Exists($scopePath)) { [IO.File]::ReadAllText($scopePath) }
                            if ("$($hub.Scope)" -cne "$($scope)") { throw 'Staged update belongs to a different binding' }
                            $floor = [Math]::Max((Get-AgentInstalledVersion $PSScriptRoot), (Get-AgentFailedVersion $PSScriptRoot))
                            $candidate = Test-AgentPackage $PSScriptRoot $stage $floor
                            if ($trayStage) { $updateView.Write(0,[int]5); $trayStage = $false }
                            try { [IO.File]::Open("$control.stop", [IO.FileMode]::CreateNew).Dispose() }
                            catch [IO.IOException] { if ([IO.File]::Exists("$control.stop")) { return }; throw }
                            try {
                                $stopStarted = $watch.Elapsed.TotalSeconds
                                $stopped = $child.WaitForExit(15000) -or $child.WaitForExit(15000)
                                if (-not $stopped) {
                                    try {
                                        $child.Kill()
                                    } catch {
                                        # The process can exit between the graceful wait and Kill().
                                        if (-not $child.HasExited) {
                                            try { Add-Content -LiteralPath $LogPath -Value "Update $($candidate.Version): worker termination failed: $($_.Exception.Message)" } catch {}
                                        }
                                    }
                                    $stopped = $child.WaitForExit(5000)
                                }
                                # A scheduled stop wait counts toward a stall. Excess time can still indicate sleep.
                                $updateStopSeconds += [Math]::Min(35.0, $watch.Elapsed.TotalSeconds - $stopStarted)
                            } finally { [IO.File]::Delete("$control.stop") }
                            if (-not $stopped) {
                                $delay = [Math]::Min(120, [Math]::Max(15, 2 * $stopRetrySeconds))
                                if ($delay -ne $stopRetrySeconds) {
                                    try { Add-Content -LiteralPath $LogPath -Value "Update $($candidate.Version) deferred: worker exit unconfirmed after termination attempt. Next poll in ${delay}s." } catch {}
                                }
                                $stopRetrySeconds = $delay
                                $nextUpdatePoll = [DateTime]::UtcNow.AddSeconds($delay)
                                if ($directPoll) { $directDue = $directClock.Elapsed.TotalSeconds + $delay }
                                continue
                            }
                            if ($restartEvent -and $restartEvent.WaitOne(0)) { $trayRestart = $true; break }
                            Install-AgentStagedUpdate $PSScriptRoot $stage
                            $stopRetrySeconds = 0
                            $pendingHealth = $true
                            $healthySince = $null
                            break
                          } catch {
                            try { Add-Content -LiteralPath $LogPath -Value "Update rejected: $($_.Exception.Message)" } catch { }
                            if ($child.HasExited) { break }
                          } finally { if ($installLock) { $installLock.Dispose() } }
                        }
                    } finally {
                        $guard.Dispose()
                        if ($trayStage) { $updateView.Write(0,[int]8) }
                    }
                }
                if ($restartEvent -and $restartEvent.WaitOne(0) -and $null -eq $download) {
                    try { [IO.File]::Open("$control.stop", [IO.FileMode]::CreateNew).Dispose() }
                    catch [IO.IOException] { if ([IO.File]::Exists("$control.stop")) { return }; throw }
                    $ownsStop = $true
                    [void]$child.WaitForExit(15000)
                    $trayRestart = $true
                    break
                }
                if ($null -eq $download -and ([DateTime]::UtcNow -ge $nextUpdatePoll -or $directClock.Elapsed.TotalSeconds -ge $directDue)) {
                    if (Test-Path -LiteralPath $updateHelper) {
                        try { $updatesEnabled = Test-AgentUpdateReady $PSScriptRoot } catch { $updatesEnabled = $false }
                    }
                    if (-not $updatesEnabled) {
                        if ($trayCheckPending) { $updateView.Write(0,[int]4); $trayCheckPending = $false }
                        $directDue = $directClock.Elapsed.TotalSeconds + 15
                        $nextUpdatePoll = [DateTime]::UtcNow.AddSeconds(15)
                        continue
                    }
                    try {
                        $directPoll = $directClock.Elapsed.TotalSeconds -ge $directDue
                        if ($directPoll -and ((Get-AgentInstalledVersion $PSScriptRoot) -lt 20261201130000 -or (Get-AgentHubBinding $PSScriptRoot))) {
                            if ($trayCheckPending) { $updateView.Write(0,[int]8); $trayCheckPending = $false }
                            $directPoll = $false
                            $directDue = $directClock.Elapsed.TotalSeconds + 1800
                        }
                        # Give a known board one chance to deliver queued actions. A failed or
                        # timed-out management turn cannot defer an overdue release check again.
                        if ($directPoll -and $managementFirst -and [DateTime]::UtcNow -ge $nextUpdatePoll -and
                            [IO.File]::Exists((Join-Path $PSScriptRoot 'controller-endpoint.json'))) { $directPoll = $false }
                        $managementFirst = $directPoll
                        if ($directPoll) { $directDue = $directClock.Elapsed.TotalSeconds + 60 }
                        else { $nextUpdatePoll = [DateTime]::UtcNow.AddSeconds(15) }
                        $download = Start-AgentUpdateDownloader $PSScriptRoot $directPoll
                        $pollTimeoutSeconds = if ($directPoll) { 240 } else { 30 }
                        $downloadTimer = [Diagnostics.Stopwatch]::StartNew()
                    } catch {
                        if ($trayCheckPending) { $updateView.Write(0,[int]4); $trayCheckPending = $false }
                        if ($directPoll) { $directDue = $directClock.Elapsed.TotalSeconds + 60 }
                        $nextUpdatePoll = [DateTime]::UtcNow.AddSeconds(15)
                        try { Add-Content -LiteralPath $LogPath -Value "Update download launch failed: $($_.Exception.Message)" } catch { }
                    }
                }
            }
            if (-not $ownsStop -and [IO.File]::Exists("$control.stop")) { return }
            if ($reloadRequired) {
                Write-AgentDurable "$control.stop" ([byte[]]@(1))
                $ownsStop = $true
                if (-not $child.WaitForExit(15000)) {
                    $child.Kill()
                    if (-not $child.WaitForExit(5000)) { throw 'Cannot stop worker for supervisor reload' }
                }
                $parameters = [pscustomobject]@{ CollectorHost = $CollectorHost; Port = $Port; DirectHost = $DirectHost; DirectPort = $DirectPort; DirectHttpPort = $DirectHttpPort; LogPath = $LogPath; InstanceName = $InstanceName }
                [void](Get-AgentSupervisorArguments $parameters $PSScriptRoot)
                $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($parameters | ConvertTo-Json -Compress)))
                $ticks = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
                $restartArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'agent_update_restart.ps1')`" -OldProcessId $PID -OldStartTicks $ticks -ParametersBase64 $encoded"
                $handoff = Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $restartArgs -WorkingDirectory $PSScriptRoot -WindowStyle Hidden -PassThru
                try { if ($handoff.WaitForExit(250)) { throw 'Restart helper exited before handoff' } } finally { $handoff.Dispose() }
                return
            }
            if ($pendingHealth -and -not $child.HasExited) {
                Write-AgentDurable "$control.stop" ([byte[]]@(1))
                $ownsStop = $true
                # The finally block joins the worker before it restores the provisional image.
                [void]$child.WaitForExit(15000)
            }
            $child.Refresh()
            $exitCode = if ($child.HasExited) { $child.ExitCode }
            if ($null -eq $exitCode) { $exitCode = 'unknown' }
            $message = if ($stalled) { "Worker heartbeat stalled for 300 seconds; restarting in $restartDelay seconds" } elseif ($trayRestart) { 'Tray requested a local agent restart.' } else { "worker exited: $exitCode; restarting in 10 seconds" }
        }
        catch { $message = "worker launch failed: $($_.Exception.Message); retrying in 10 seconds" }
        finally {
            # A ready notification belongs to the worker generation that launched the poll.
            if ($download -and -not $discardPoll) {
                $discardPoll = $true
                if (-not $download.HasExited) { $download.Kill() }
            }
            if ($restartEvent) { $restartEvent.Dispose() }
            if ($trayHealth) { $trayHealth.Dispose() }
            if ($updateView) { $updateView.Dispose() }
            if ($updateMap) { $updateMap.Dispose() }
            if ($null -ne $child) {
                if (-not $child.HasExited) {
                    $child.Kill()
                    if (-not $child.WaitForExit(5000)) { throw 'Worker termination timed out' }
                }
                $child.Dispose(); $child = $null
            }
            if ($ownsStop) { [IO.File]::Delete("$control.stop") }
            [IO.File]::Delete("$control.health")
            if ($startedProvisional -and $pendingHealth) {
                Restore-AgentUpdate $PSScriptRoot
                $pendingHealth = $false
            }
            if (-not $pendingHealth -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot '.agent-update-journal.json'))) { Restore-AgentUpdate $PSScriptRoot }
        }
        try { Add-Content -LiteralPath $LogPath -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $message" -Encoding UTF8 }
        catch { }
        if (-not $trayRestart) { Start-Sleep -Seconds $restartDelay }
    }
}
catch {
    try { Add-Content -LiteralPath $LogPath -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') supervisor failed: $($_.Exception.Message)" -Encoding UTF8 }
    catch { }
    throw
}
finally {
    if ($null -ne $download) {
        if (-not $discardPoll -and -not $download.HasExited) { $download.Kill() }
        if ($download.HasExited -or $download.WaitForExit(5000)) { $download.Dispose() }
    }
    if ($null -ne $child) {
        if (-not $child.HasExited) { $child.Kill() }
        $child.Dispose()
    }
    if ($ownsMutex) {
        try { [IO.File]::Delete("$control.stop") } finally { $mutex.ReleaseMutex() }
    }
    $mutex.Dispose()
}
