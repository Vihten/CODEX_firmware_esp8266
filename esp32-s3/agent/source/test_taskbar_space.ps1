#requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory,Position=0)][string]$TestExe)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName WindowsBase
$asm=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $TestExe).Path)
$shell=$asm.GetType('OfficeChat.ChatApp+TaskShell',$true)
$signature=[type[]]@([int],[int],[int],[double],[Windows.Rect[]])
$fit=$shell.GetMethod('Fit',[Reflection.BindingFlags]'Public,Static',$null,$signature,$null)
if (!$fit -or $fit.ReturnType -ne [int[]]) {throw 'Missing public static int[] TaskShell.Fit(int,int,int,double,Rect[])'}

function Obstacle([double]$left,[double]$right) {
    [Windows.Rect]::new($left,1040,($right-$left),40)
}
function Check-Fit([string]$why,[int]$start,[int]$end,[int]$height,[double]$scale,
                   [Windows.Rect[]]$occupied,[int[]]$expected) {
    $argsList=[object[]]::new(5)
    $argsList[0]=$start
    $argsList[1]=$end
    $argsList[2]=$height
    $argsList[3]=$scale
    $argsList[4]=$occupied
    $actual=$fit.Invoke($null,$argsList)
    if ($null -eq $expected) {
        if ($null -ne $actual) {throw "$why expected no space, got [$($actual -join ',')]"}
    } elseif ($null -eq $actual -or ($actual -join ',') -ne ($expected -join ',')) {
        throw "$why expected [$($expected -join ',')], got [$($actual -join ',')]"
    }
}

# Windows 10 screenshot, 1920x1080. Video highlights and its icon occupy x=1530..1675.
$toolbar=Obstacle 1530 1675
Check-Fit 'Clear taskbar' 1200 1675 40 1 @() @(1527,142,0)
Check-Fit 'Video highlights' 1200 1675 40 1 @($toolbar) @(1382,142,0)
Check-Fit 'Separate adjacent icon' 1200 1675 40 1 @((Obstacle 1643 1675),(Obstacle 1530 1643)) @(1382,142,0)
Check-Fit 'Compact left of toolbar' 1434 1675 40 1 @($toolbar) @(1440,84,1)
Check-Fit 'Toolbar leaves too little space' 1435 1675 40 1 @($toolbar) $null

# Six physical pixels at each end at 100%. Prefer full size, then the gap nearest the tray.
Check-Fit 'Minimum full width and height' 1000 1148 36 1 @() @(1006,136,0)
Check-Fit 'One pixel too narrow for full' 1000 1147 40 1 @() @(1041,100,1)
Check-Fit 'One pixel too short for full' 1000 1300 35 1 @() @(1194,100,1)
Check-Fit 'Minimum compact width and height' 1000 1096 18 1 @() @(1006,84,1)
Check-Fit 'Too short' 1000 1300 17 1 @() $null
Check-Fit 'No gap' 1200 1200 40 1 @() $null
Check-Fit 'Full before closer compact' 1000 1400 40 1 @((Obstacle 1148 1280)) @(1006,136,0)
Check-Fit 'Closer of two full gaps' 1000 1500 40 1 @((Obstacle 1200 1300)) @(1352,142,0)

# UI Automation can return fractional bounds. Round occupied edges outwards.
Check-Fit 'Fractional left' 1200 1675 40 1 @((Obstacle 1531.5 1675)) @(1383,142,0)
Check-Fit 'Fractional right' 1200 1498 40 1 @((Obstacle 1200 1350.5)) @(1392,100,1)
Check-Fit 'Empty rectangle' 1200 1675 40 1 @([Windows.Rect]::Empty) @(1527,142,0)
Check-Fit 'Zero-area controls' 1200 1675 40 1 @((Obstacle 1580 1580),[Windows.Rect]::new(1540,1040,120,0)) @(1527,142,0)
Check-Fit 'Outside allowed area' 1200 1675 40 1 @((Obstacle 800 1000),(Obstacle 1900 1920)) @(1527,142,0)
Check-Fit 'Already filtered by Y' 1200 1675 40 1 @([Windows.Rect]::new(1530,-300,145,20)) @(1382,142,0)

# Only the middle gap survives the overlapping and nested controls, in either order.
$controls=@((Obstacle 1288 1350),(Obstacle 1060 1100),(Obstacle 1320 1480),
            (Obstacle 1005 1080),(Obstacle 1380 1400))
Check-Fit 'Unsorted controls' 1000 1550 40 1 $controls @(1140,142,0)
[array]::Reverse($controls)
Check-Fit 'Reversed controls' 1000 1550 40 1 $controls @(1140,142,0)
Check-Fit 'Split into unusable gaps' 1000 1250 40 1 @((Obstacle 1095 1110),(Obstacle 1190 1210)) $null

# Physical coordinates stay absolute. Scale the DIP sizes and each margin separately.
Check-Fit '125% rounded gap and full width' 1200 1675 45 1.25 @($toolbar) @(1344,178,0)
Check-Fit '125% compact height' 1200 1675 44 1.25 @($toolbar) @(1397,125,1)
Check-Fit '150% exact gap between controls' 300 900 54 1.5 @((Obstacle 722 850),(Obstacle 320 500)) @(509,204,0)
Check-Fit '150% below minimum height' 300 900 26 1.5 @() $null
Check-Fit '200% negative origin' -800 -300 80 2 @((Obstacle -420 -300)) @(-716,284,0)
Check-Fit '200% minimum compact' -600 -408 36 2 @() @(-588,168,1)
Check-Fit '200% one pixel short' -600 -409 36 2 @() $null
'PASS Taskbar space, toolbar obstacles, full and compact sizing, fractional bounds and DPI'
