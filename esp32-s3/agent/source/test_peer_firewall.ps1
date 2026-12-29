$ErrorActionPreference = 'Stop'
$rules = @{}
function Get-NetFirewallRule($Name,$PolicyStore,$ErrorAction) {
    if ($PolicyStore -ne 'PersistentStore') { throw 'Wrong store' }
    $rules[$Name]
}
function New-NetFirewallRule($Name,$PolicyStore,$Direction,$Action,$Profile,$RemoteAddress,$LocalAddress,$Protocol,
    $LocalPort,$Program,$EdgeTraversalPolicy,$Enabled,$DisplayName,$Group) {
    if ($rules.ContainsKey($Name)) { throw 'Duplicate rule' }
    $rules[$Name] = @{} + $PSBoundParameters
}
function Set-NetFirewallRule($Name,$PolicyStore,$Direction,$Action,$Profile,$RemoteAddress,$LocalAddress,$Protocol,
    $LocalPort,$Program,$EdgeTraversalPolicy,$Enabled) {
    foreach ($key in $PSBoundParameters.Keys) { $rules[$Name][$key] = $PSBoundParameters[$key] }
}
function Remove-NetFirewallRule($Name,$PolicyStore) { $rules.Remove($Name) }
$scriptPath = Join-Path $PSScriptRoot 'configure_peer_firewall.ps1'
& $scriptPath -Action Enable -WhatIf
if ($rules.Count) { throw 'WhatIf created rules' }
& $scriptPath -Action Enable
& $scriptPath -Action Enable
if ($rules.Count -ne 4) { throw 'Expected four rules' }
foreach ($protocol in @('TCP','UDP')) {
    $port = if ($protocol -eq 'TCP') { 4215 } else { 4214 }
    $rule = $rules["LEDForge.DirectPeerChat.$protocol.$port"]
    if ($rule.LocalPort -ne $port -or $rule.Protocol -ne $protocol -or $rule.Enabled -ne 'True' -or
        $rule.Program -ne (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -or
        ($rule.Profile -join ',') -ne 'Domain,Private' -or $rule.RemoteAddress -ne 'LocalSubnet' -or
        $rule.EdgeTraversalPolicy -ne 'Block' -or $rule.Direction -ne 'Inbound' -or $rule.Action -ne 'Allow') {
        throw "Unexpected $protocol firewall policy"
    }
    $office=$rules["LEDForge.DirectPeerChat.$protocol.$port.Office"]
    if ($office.LocalPort -ne $port -or $office.Protocol -ne $protocol -or $office.Enabled -ne 'True' -or
        $office.Program -ne $rule.Program -or ($office.Profile -join ',') -ne 'Public' -or
        $office.RemoteAddress -ne '10.0.0.0/24' -or ($protocol -eq 'TCP' -and $office.LocalAddress -ne '10.0.0.0/24') -or
        $office.EdgeTraversalPolicy -ne 'Block' -or $office.Direction -ne 'Inbound' -or $office.Action -ne 'Allow') {
        throw "Unexpected $protocol Public firewall policy"
    }
}
$rules['LEDForge.DirectPeerChat.TCP.4215'].Action = 'Block'
try { & $scriptPath -Action Enable; throw 'Block converted to Allow' }
catch { if ($_.Exception.Message -notlike 'Refusing to replace*') { throw } }
if ($rules['LEDForge.DirectPeerChat.TCP.4215'].Action -ne 'Block') {throw 'Block was modified'}
$rules['LEDForge.DirectPeerChat.TCP.4215'].Action = 'Allow'
& $scriptPath -Action Remove
& $scriptPath -Action Remove
if ($rules.Count) { throw 'Removal failed' }
Write-Host 'PASS peer firewall creation, repeat enable, scope, preview and removal (mocked NetSecurity).'

# No actual Start-Process or machine policy changes. Exercise the exact setup
# command after removing the system module import so the above doubles win.
$fixture = @{ launches=0; profiles=3; decline=$false; failed=$false; block=$false }
function New-Object($ComObject) {
    if ($ComObject -ne 'HNetCfg.FwPolicy2') { throw 'Unexpected policy API' }
    $list = @(foreach ($r in $rules.Values) {
        [pscustomobject]@{ Enabled=($r.Enabled -eq 'True'); Direction=1; Action=1; ApplicationName=$r.Program
            Profiles=$(if ($r.Profile -contains 'Public') {4} else {3})
            RemoteAddresses=($r.RemoteAddress -replace '/24','/255.255.255.0'); LocalAddresses=$r.LocalAddress
            EdgeTraversal=$false; Grouping=$r.Group; LocalPorts=[string]$r.LocalPort
            Protocol=$(if ($r.Protocol -eq 'UDP') {17} else {6}) }
    })
    if ($fixture.block) {
        $list += [pscustomobject]@{Enabled=$true;Direction=1;Action=0;Profiles=3;Protocol=6;LocalPorts='4215'}
    }
    [pscustomobject]@{CurrentProfileTypes=$fixture.profiles;Rules=$list}
}
function Start-Process($FilePath,$Verb,$WorkingDirectory,$WindowStyle,[switch]$Wait,[switch]$PassThru,$ArgumentList) {
    $fixture.launches++
    if ($Verb -ne 'RunAs' -or $WorkingDirectory -ine [Environment]::SystemDirectory -or
        $FilePath -ine (Join-Path $WorkingDirectory 'WindowsPowerShell\v1.0\powershell.exe') -or
        !$Wait -or !$PassThru -or $WindowStyle -ne 'Hidden' -or $ArgumentList.Count -ne 4 -or
        ($ArgumentList[0..2] -join ' ') -cne '-NoProfile -NonInteractive -Command') { throw 'Unexpected elevation request' }
    if ($fixture.decline) { throw [ComponentModel.Win32Exception]::new(1223) }
    $command = $ArgumentList[3].Trim('"')
    $import = 'Import-Module (Join-Path $PSHOME ''Modules\NetSecurity\NetSecurity.psd1'') -ErrorAction Stop;'
    if (!$command.Contains($import) -or $command.Contains('"') -or $command -match 'PSScriptRoot|Download|Invoke-Expression') {throw 'Unexpected command content'}
    if (!$fixture.failed) { & ([scriptblock]::Create($command.Replace($import,''))) }
    $child = [pscustomobject]@{ExitCode=[int]$fixture.failed}
    $child | Add-Member ScriptMethod Dispose {}
    $child
}
& $scriptPath -Action Setup -WhatIf
if ($fixture.launches) { throw 'Elevation on preview' }
& $scriptPath -Action Setup
& $scriptPath -Action Setup
if ($fixture.launches -ne 1 -or $rules.Count -ne 4) {throw 'Setup must request UAC just once'}
$fixture.profiles=4
if ((& $scriptPath -Action Setup -WarningAction Stop) -or $fixture.launches -ne 1) { throw 'Repeated setup or warning on healthy Public' }
$officeTcp='LEDForge.DirectPeerChat.TCP.4215.Office'
$officeUdp='LEDForge.DirectPeerChat.UDP.4214.Office'
$rules.Remove($officeUdp)
$rules.Remove($officeTcp)
$fixture.profiles=3
& $scriptPath -Action Setup -AfterUpdate
if ($fixture.launches -ne 1 -or $rules.Count -ne 2) {throw 'Unnecessary elevation on Private-only upgrade'}
$fixture.profiles=6
& $scriptPath -Action Setup
if ($fixture.launches -ne 2 -or $rules.Count -ne 4) {throw 'Existing base rules prevented Public setup'}
$rules[$officeTcp].LocalAddress='Any'
$rules[$officeUdp].RemoteAddress='LocalSubnet'
$rules['LEDForge.DirectPeerChat.UDP.4214'].RemoteAddress='Any'
& $scriptPath -Action Setup
if ($fixture.launches -ne 3 -or $rules['LEDForge.DirectPeerChat.UDP.4214'].RemoteAddress -ne 'LocalSubnet' -or
    $rules[$officeTcp].LocalAddress -ne '10.0.0.0/24' -or $rules[$officeUdp].RemoteAddress -ne '10.0.0.0/24') {throw 'Incorrect scope was not repaired'}
$fixture.block=$true
if ((& $scriptPath -Action Setup -WarningAction SilentlyContinue) -ne 'CheckNetwork') {throw 'Block precedence lost'}
$fixture.block=$false
$rules[$officeTcp].Group='Foreign'
$rules.Remove('LEDForge.DirectPeerChat.UDP.4214')
try { & $scriptPath -Action Setup; throw 'Foreign rule overwritten' } catch { if ($_.Exception.Message -notlike 'Rule name belongs*') { throw } }
if ($rules.Count -ne 3 -or $rules[$officeTcp].Group -ne 'Foreign') {throw 'Partial change before conflict check'}
$rules.Clear()
$fixture.decline=$true
try { & $scriptPath -Action Setup; throw 'Missing UAC decline' } catch [ComponentModel.Win32Exception] {if ($_.Exception.NativeErrorCode -ne 1223){throw}}
$fixture.decline=$false
$fixture.failed=$true
try { & $scriptPath -Action Setup; throw 'Missing failure' } catch {if ($_.Exception.Message -notlike 'Firewall setup failed*'){throw}}
'PASS mocked first install, repeated repair, scope, blocked and public profiles, ownership conflict, refused UAC, failed helper'
