[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][ValidateSet('Enable','Remove','Setup')][string]$Action, [switch]$AfterUpdate)

$ErrorActionPreference = 'Stop'
function Get-OfficeFirewallState {
    # The policy API is readable from the normal, non-elevated installer.
    $policy = New-Object -ComObject HNetCfg.FwPolicy2
    $program = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $profiles = [int]$policy.CurrentProfileTypes
    $found = @{}
    $blocked = $false
    foreach ($rule in $policy.Rules) {
        if (!$rule.Enabled -or $rule.Direction -ne 1) { continue }
        $app = [Environment]::ExpandEnvironmentVariables([string]$rule.ApplicationName)
        if ($app -and $app -ine $program) { continue }
        $protocol = [int]$rule.Protocol
        if ($protocol -notin 6,17,256) { continue }
        $port = if ($protocol -eq 17) { '4214' } else { '4215' }
        $ports = [string]$rule.LocalPorts
        if ($rule.Action -eq 0 -and ($profiles -band $rule.Profiles)) {
            if (($app -and (!$ports -or $ports -eq '*')) -or ($ports -split ',') -contains $port) { $blocked = $true }
            continue
        }
        if ($app -and $rule.Grouping -ceq 'LED Forge Direct Peer Chat' -and $rule.Action -eq 1 -and
            $rule.Profiles -eq 3 -and !$rule.EdgeTraversal -and $rule.RemoteAddresses -eq 'LocalSubnet' -and
            $protocol -ne 256 -and $ports -eq $port) { $found[$port] = $true }
    }
    @{ Ready=($found.Count -eq 2); Public=[bool]($profiles -band 4); Blocked=$blocked }
}

# One fixed operation for both the manual helper and the UAC child. The
# elevated process never opens scripts from Downloads or reads agent settings.
$applyRules = {
[CmdletBinding(SupportsShouldProcess)]
param([ValidateSet('Enable','Remove')][string]$Mode)
$ErrorActionPreference = 'Stop'
$group = 'LED Forge Direct Peer Chat'
$program = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
$ports = [ordered]@{ UDP = 4214; TCP = 4215 }

$owned = @{}
foreach ($protocol in $ports.Keys) {
    $port = $ports[$protocol]
    $name = 'LEDForge.DirectPeerChat.' + $protocol + '.' + $port
    $existing = Get-NetFirewallRule -Name $name -PolicyStore PersistentStore -ErrorAction SilentlyContinue
    if ($existing -and $existing.Group -cne $group) { throw ('Rule name belongs to another group: ' + $name) }
    if ($existing -and ([string]$existing.Action -ne 'Allow' -or [string]$existing.Direction -ne 'Inbound')) {
        throw ('Refusing to replace a block or outbound rule: ' + $name)
    }
    $owned[$name] = $existing
}
foreach ($protocol in $ports.Keys) {
    $port = $ports[$protocol]
    $name = 'LEDForge.DirectPeerChat.' + $protocol + '.' + $port
    if (!$PSCmdlet.ShouldProcess($name,$Mode)) { continue }
    $existing = $owned[$name]
    if ($Mode -eq 'Remove') {
        if ($existing) { Remove-NetFirewallRule -Name $name -PolicyStore PersistentStore }
        continue
    }
    $settings = @{
        Name = $name; PolicyStore = 'PersistentStore'; Direction = 'Inbound'; Action = 'Allow'
        Profile = @('Domain','Private'); RemoteAddress = 'LocalSubnet'; Protocol = $protocol
        LocalPort = $port; Program = $program; EdgeTraversalPolicy = 'Block'; Enabled = 'True'
    }
    if ($existing) { Set-NetFirewallRule @settings }
    else { New-NetFirewallRule @settings -DisplayName ($group + ' (' + $protocol + ' ' + $port + ')') -Group $group | Out-Null }
}
}

if ($Action -ne 'Setup') {
    & $applyRules -Mode $Action
    return
}
if (!$PSCmdlet.ShouldProcess('Office Chat (local subnet, Private/Domain, UDP 4214, TCP 4215)','Verify and enable inbound rules')) { return }
$state = Get-OfficeFirewallState
if (!$state.Ready) {
    Write-Host 'Windows will ask to allow Office Chat inbound UDP 4214 and TCP 4215 (Windows PowerShell, local subnet, Private/Domain only).'
    if ($AfterUpdate) {
        # The update handoff runs without a console. Explain why a Windows
        # PowerShell consent prompt is about to appear without blocking chat.
        $notice = $null
        try {
            Add-Type -AssemblyName System.Windows.Forms
            $notice = [Windows.Forms.NotifyIcon]::new()
            $notice.Icon = [Drawing.SystemIcons]::Information
            $notice.Text = 'Офісний чат'
            $notice.Visible = $true
            $notice.ShowBalloonTip(4500,'Офісний чат · Брандмауер',
                'Для чату й AirDrop Windows попросить дозволити PowerShell налаштувати UDP 4214 і TCP 4215 у локальній мережі.',
                [Windows.Forms.ToolTipIcon]::Info)
            Start-Sleep -Seconds 5
        } catch { } finally { if ($notice) { $notice.Dispose() } }
        # A concurrent installer or domain policy might have changed the rules.
        $state = Get-OfficeFirewallState
    }
}
if (!$state.Ready) {
    # Only the constant script block above is passed to Windows PowerShell.
    # No command line arguments, user paths, agent names or downloads are interpolated.
    $command = '& { Import-Module (Join-Path $PSHOME ''Modules\NetSecurity\NetSecurity.psd1'') -ErrorAction Stop; & { ' +
        $applyRules.ToString() + ' } -Mode Enable }'
    if ($command.Contains('"')) { throw 'Invalid firewall command quoting' }
    $system = [Environment]::SystemDirectory
    $exe = Join-Path $system 'WindowsPowerShell\v1.0\powershell.exe'
    $child = Start-Process -FilePath $exe -Verb RunAs -WorkingDirectory $system -WindowStyle Hidden -Wait -PassThru -ArgumentList @(
        '-NoProfile','-NonInteractive','-Command',('"' + $command + '"')
    )
    try { if ($child.ExitCode -ne 0) { throw "Firewall setup failed (exit $($child.ExitCode))" } }
    finally { $child.Dispose() }
    $state = Get-OfficeFirewallState
    if (!$state.Ready) { throw 'Windows did not confirm both Office Chat rules. Check local or domain policy.' }
}
Write-Host 'Office Chat rules verified: UDP 4214, TCP 4215, Private/Domain, LocalSubnet.'
if ($state.Public) { Write-Warning 'A Public network is active. Office Chat rules do not apply to Public networks.' }
if ($state.Blocked) { Write-Warning 'An active block rule may override the Office Chat rules. Ask your network administrator to review it.' }
if ($state.Public -or $state.Blocked) {
    return 'CheckNetwork'
}
