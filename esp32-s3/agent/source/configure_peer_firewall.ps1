[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][ValidateSet('Enable','Remove','Setup')][string]$Action, [switch]$AfterUpdate)

$ErrorActionPreference = 'Stop'
function Get-OfficeFirewallState {
    # The policy API is readable from the normal, non-elevated installer.
    $policy = New-Object -ComObject HNetCfg.FwPolicy2
    $program = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $profiles = [int]$policy.CurrentProfileTypes
    $found = @{}
    # The policy COM API may serialize the CIDR as a dotted netmask.
    $office = @('10.0.0.0/24','10.0.0.0/255.255.255.0','10.0.0.0-10.0.0.255')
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
        if (!$app -or $rule.Grouping -cne 'LED Forge Direct Peer Chat' -or $rule.Action -ne 1 -or
            $rule.EdgeTraversal -or $protocol -eq 256 -or $ports -ne $port) { continue }
        if ($rule.Profiles -eq 3 -and $rule.RemoteAddresses -eq 'LocalSubnet') { $found[$port]=$true }
        if ($rule.Profiles -eq 4 -and $rule.RemoteAddresses -in $office -and
            ($protocol -eq 17 -or $rule.LocalAddresses -in $office)) { $found['office'+$port]=$true }
    }
    $base = $found['4214'] -and $found['4215']
    $public = $found['office4214'] -and $found['office4215']
    # A working Private/Domain PC needs no extra UAC prompt on a routine update.
    $needPublic = !$AfterUpdate -or [bool]($profiles -band 4)
    @{ Ready=($base -and (!$needPublic -or $public)); Office=$public; Blocked=$blocked }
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
# Preserve the original two names for upgrades/uninstall. Public is a
# separate pair: LocalSubnet alone would follow the user to every hotspot.
$plan = foreach ($protocol in $ports.Keys) {
    $port = $ports[$protocol]
    $name = 'LEDForge.DirectPeerChat.' + $protocol + '.' + $port
    @{Name=$name; Protocol=$protocol; LocalPort=$port; Profile=@('Domain','Private'); RemoteAddress='LocalSubnet'}
    $office = @{Name=($name + '.Office'); Protocol=$protocol; LocalPort=$port; Profile=@('Public'); RemoteAddress='10.0.0.0/24'}
    # UDP discovery also receives directed broadcast and multicast destinations.
    if ($protocol -eq 'TCP') { $office.LocalAddress='10.0.0.0/24' }
    $office
}
# Validate every name before changing anything, including during removal.
foreach ($spec in $plan) {
    $name = $spec.Name
    $existing = Get-NetFirewallRule -Name $name -PolicyStore PersistentStore -ErrorAction SilentlyContinue
    if ($existing -and $existing.Group -cne $group) { throw ('Rule name belongs to another group: ' + $name) }
    if ($existing -and ([string]$existing.Action -ne 'Allow' -or [string]$existing.Direction -ne 'Inbound')) {
        throw ('Refusing to replace a block or outbound rule: ' + $name)
    }
    $owned[$name] = $existing
}
foreach ($spec in $plan) {
    $name = $spec.Name
    if (!$PSCmdlet.ShouldProcess($name,$Mode)) { continue }
    $existing = $owned[$name]
    if ($Mode -eq 'Remove') {
        if ($existing) { Remove-NetFirewallRule -Name $name -PolicyStore PersistentStore }
        continue
    }
    $settings = $spec + @{
        PolicyStore = 'PersistentStore'; Direction = 'Inbound'; Action = 'Allow'
        Program = $program; EdgeTraversalPolicy = 'Block'; Enabled = 'True'
    }
    if ($existing) { Set-NetFirewallRule @settings }
    else {
        $label = $group + ' (' + $spec.Protocol + ' ' + $spec.LocalPort + ')'
        if ($spec.Profile -contains 'Public') { $label += ' - Office LAN' }
        New-NetFirewallRule @settings -DisplayName $label -Group $group | Out-Null
    }
}
}

if ($Action -ne 'Setup') {
    & $applyRules -Mode $Action
    return
}
if (!$PSCmdlet.ShouldProcess('Office Chat (Private/Domain LocalSubnet, Public 10.0.0.0/24, UDP 4214, TCP 4215)','Verify and enable inbound rules')) { return }
$state = Get-OfficeFirewallState
if (!$state.Ready) {
    Write-Host 'Windows will ask to allow Office Chat inbound UDP 4214 and TCP 4215 (Windows PowerShell, Private/Domain LocalSubnet, Public 10.0.0.0/24).'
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
                'Чат і AirDrop: дозвольте PowerShell налаштувати UDP 4214 і TCP 4215. Для Public — лише 10.0.0.0/24.',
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
    if (!$state.Ready) { throw 'Windows did not confirm the required Office Chat rules. Check local or domain policy.' }
}
Write-Host 'Office Chat rules verified: UDP 4214, TCP 4215, Private/Domain LocalSubnet.'
if ($state.Office) { Write-Host 'Public: office LAN only (10.0.0.0/24).' }
if ($state.Blocked) { Write-Warning 'An active block rule may override the Office Chat rules. Ask your network administrator to review it.' }
if ($state.Blocked) {
    return 'CheckNetwork'
}
