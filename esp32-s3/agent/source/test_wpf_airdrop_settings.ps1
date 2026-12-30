#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestExe)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,System.Windows.Forms
$type=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $TestExe).Path).GetType('OfficeChat.ChatApp',$true)
$flags=[Reflection.BindingFlags]'Instance,NonPublic,Public'
$root=Join-Path ([IO.Path]::GetTempPath()) ('airdrop-menu-'+[guid]::NewGuid().ToString('N'))
$tray=[Windows.Forms.ContextMenuStrip]::new()
function Assert-Setting($ok,$message) { if(!$ok){throw $message} }
function Refresh-Menu {
    # Trigger the same refresh as keyboard or pointer navigation without showing the menu.
    $menu.GetType().GetMethod('OnDropDownShow',$flags).Invoke($menu,@([EventArgs]::Empty))
}
try {
    [void][IO.Directory]::CreateDirectory($root)
    $app=[Activator]::CreateInstance($type)
    $app.Root=$root
    $arguments=[object[]]::new(1)
    $arguments[0]=$tray.Items
    [void]$type.GetMethod('AddAirDropSettings',$flags).Invoke($app,$arguments)
    $menu=$tray.Items['AirDropSettings']
    Assert-Setting ($tray.Items.Count -eq 1 -and $menu.Text -ceq 'AirDrop') 'Expected a single tray submenu'
    $items=$menu.DropDownItems
    $speed=$items['AirDropSpeed']
    $rates=$speed.DropDownItems
    Assert-Setting ($rates['AirDropSpeed0'].Checked -and !(Get-ChildItem -LiteralPath $root -Force)) 'Opening created settings'
    $fast=$items['AirDropFast']
    Assert-Setting ($fast.Checked -and $fast.Text.Contains('5 с')) 'Fast countdown should default to five seconds'
    $fast.PerformClick()
    Assert-Setting (!$fast.Checked -and [IO.File]::Exists((Join-Path $root 'airdrop-confirm'))) 'Manual mode was not saved'
    $markers=@{AirDropDnd='airdrop-dnd';AirDropKnownOnly='airdrop-known-only'}
    foreach($key in $markers.Keys){
        $toggle=$items[$key]
        Assert-Setting ($toggle -and !$toggle.Checked) "Wrong default for $key"
        $toggle.PerformClick()
        Assert-Setting ($toggle.Checked -and [IO.File]::Exists((Join-Path $root $markers[$key]))) "Did not enable $key"
    }
    Assert-Setting ($items['AirDropKnownOnly'].AccessibleDescription.Contains('Чинні підключення збережуться')) 'Missing trust explanation'
    $path=Join-Path $root 'airdrop-speed.txt'
    foreach($rate in 10,1024,0){
        $option=$rates["AirDropSpeed$rate"]
        $option.PerformClick()
        $bytes=[IO.File]::ReadAllBytes($path)
        Assert-Setting ([Text.Encoding]::ASCII.GetString($bytes) -ceq "$rate") 'Speed must be plain ASCII'
        Assert-Setting ($option.Checked -and @($rates | Where-Object Checked).Count -eq 1) 'Speed choices must be exclusive'
    }
    Assert-Setting (@(Get-ChildItem -LiteralPath $root -Force).Count -eq 4) 'Unexpected files or missing toggles'
    [IO.File]::WriteAllText($path,'27')
    [IO.File]::Delete((Join-Path $root 'airdrop-confirm'))
    Refresh-Menu
    Assert-Setting ($items['AirDropFast'].Checked -and $speed.Text.Contains('27 МіБ/с')) 'Stale settings after external change'
    foreach($key in 'AirDropKnownOnly','AirDropDnd'){
        $items[$key].PerformClick()
        Assert-Setting (!$items[$key].Checked -and ![IO.File]::Exists((Join-Path $root $markers[$key]))) "Did not disable $key"
    }
    Assert-Setting ([IO.File]::ReadAllText($path) -ceq '27') 'Toggling a flag overwrote a custom limit'
    [IO.File]::WriteAllText($path,'invalid')
    Refresh-Menu
    Assert-Setting ($rates['AirDropSpeed0'].Checked -and [IO.File]::ReadAllText($path) -ceq 'invalid') 'Invalid speed handling'
    Assert-Setting (@(Get-ChildItem -LiteralPath $root -Force).Count -eq 1) 'Unexpected writes'
    'PASS isolated AirDrop tray settings, marker toggles, speed presets and external refresh'
} finally {
    $tray.Dispose()
    if([IO.Path]::GetDirectoryName($root) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($root) -cmatch '^airdrop-menu-[0-9a-f]{32}$' -and [IO.Directory]::Exists($root)){
        [IO.Directory]::Delete($root,$true)
    }
}
