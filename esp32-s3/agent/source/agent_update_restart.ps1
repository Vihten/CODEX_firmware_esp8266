[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][int]$OldProcessId,
    [Parameter(Mandatory = $true)][long]$OldStartTicks,
    [Parameter(Mandatory = $true)][ValidatePattern('\A[A-Za-z0-9+/=]+\z')][string]$ParametersBase64
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
$parameters = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($ParametersBase64)) | ConvertFrom-Json
$arguments = Get-AgentSupervisorArguments $parameters $PSScriptRoot
$old = $null
try { $old = [Diagnostics.Process]::GetProcessById($OldProcessId) }
catch [ArgumentException] { }
if ($null -ne $old) {
    try {
        if ($old.StartTime.ToUniversalTime().Ticks -ne $OldStartTicks) { throw 'Supervisor PID was reused' }
        if (-not $old.WaitForExit(90000)) { throw 'Old supervisor did not exit; refusing mutex race' }
    } finally { $old.Dispose() }
}
Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $arguments -WorkingDirectory $PSScriptRoot -WindowStyle Hidden

# This handoff is shipped in the signed ten-file update. The *old* supervisor
# starts it only after committing the release. Let the new supervisor run
# independently before doing anything that could wait for Windows consent.
function Invoke-OfficeUpdateFirewall {
    # @embed-configure-peer-firewall@
    throw 'Firewall setup requires the packaged restart helper'
}

function Invoke-AgentPostUpdateNetwork([string]$Root, [string]$Instance) {
    if ($Instance -cne 'LEDForgeCodexLanAgentSupervisor' -or
        $Root -ine (Join-Path $env:LOCALAPPDATA 'LED Forge\Codex LAN Agent') -or
        ![Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -eq 0) { return }
    $log = Join-Path $Root 'agent.log'
    $status = 'skipped'
    try {
        Assert-AgentPlainPath $log
        if ((Test-Path -LiteralPath (Join-Path $Root '.agent-update-journal.json')) -or
            (Test-Path -LiteralPath (Join-Path $Root '.skip-peer-firewall'))) { return }
        $version = Get-AgentInstalledVersion $Root
        if ($version -ne (Get-AgentFailedVersion $Root) -or
            $version -le (Get-AgentInstalledVersion (Join-Path $Root '.agent-update-backup'))) { return }

        # One check per committed release, including a refusal. An ordinary
        # logon, restart or update check never prompts. No input from peers.
        $stamp = Join-Path $Root '.peer-firewall-version'
        Assert-AgentPlainPath $stamp
        if ([IO.File]::Exists($stamp) -and [IO.File]::ReadAllText($stamp) -ceq [string]$version) { return }
        Write-AgentDurable $stamp ([Text.Encoding]::ASCII.GetBytes([string]$version))
        $result = Invoke-OfficeUpdateFirewall -Action Setup -AfterUpdate
        $status = if ($result -eq 'CheckNetwork') { 'rules verified; check Public profiles or blocking policy' } else { 'rules verified' }
    } catch {
        $cause = $_.Exception.GetBaseException()
        $status = if ($cause -is [ComponentModel.Win32Exception] -and $cause.NativeErrorCode -eq 1223) {
            'Windows consent declined'
        } else { 'check failed: ' + $cause.Message }
    }
    try {
        Assert-AgentPlainPath $log
        Add-Content -LiteralPath $log -Encoding UTF8 -Value "$(Get-Date -Format s) Office Chat firewall after update $version - $status"
    } catch { }
}
Invoke-AgentPostUpdateNetwork $PSScriptRoot $parameters.InstanceName
