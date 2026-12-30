#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Built')]
param(
    [Parameter(Mandatory,ParameterSetName='Built',Position=0)][string]$TestExe,
    [Parameter(Mandatory,ParameterSetName='Source')][switch]$LayoutOnly
)
$ErrorActionPreference='Stop'
if($LayoutOnly) {
    $drawing=if($PSVersionTable.PSEdition -eq 'Core'){'System.Drawing.Primitives'}else{'System.Drawing'}
    $zoneType=Add-Type -Path (Join-Path $PSScriptRoot 'wpf/AirDropLayout.cs') -ReferencedAssemblies $drawing -PassThru
} else {
    Add-Type -AssemblyName System.Drawing,System.Windows.Forms,PresentationFramework
    $asm=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $TestExe).Path)
    $zoneType=$asm.GetType('OfficeChat.AirDropZone',$true)
}
$find=$zoneType.GetMethod('Find')
$arrival=$zoneType.GetMethod('ArrivalScreen')
function Check($ok,$why) { if(!$ok){throw $why} }
function Arrival([int]$dx,[int]$dy,[int]$x=960,[int]$y=540) {
    $argsList=[object[]]::new(4)
    $argsList[0]=[Drawing.Rectangle[]]$monitors
    $argsList[1]=[Drawing.Point]::new($x,$y)
    $argsList[2]=$dx
    $argsList[3]=$dy
    $arrival.Invoke($null,$argsList)
}
function Zone([int]$x,[int]$y,[double]$scale=1) {
    $point=[Drawing.Point]::new($x,$y)
    $screen=@($monitors | Where-Object { $_.Contains($point) })[0]
    if(!$screen){throw "No display at $point"}
    $argsList=[object[]]::new(5)
    $argsList[0]=[Drawing.Rectangle[]]$monitors
    $argsList[1]=$screen
    $argsList[2]=$point
    $argsList[3]=$scale
    $argsList[4]=6
    $find.Invoke($null,$argsList)
}
function Check-CenterEdges([int]$x,[int]$top,[int]$bottom,[double]$scale) {
    $up=Zone $x $top $scale
    $down=Zone $x $bottom $scale
    Check ($up.X -eq 0 -and $up.Y -eq -1 -and !$up.Shelf) "Expected straight top at $x,$top ($scale)"
    Check ($down.X -eq 0 -and $down.Y -eq 1 -and $down.Shelf) "Expected bottom picker at $x,$bottom ($scale)"
}
$main=[Drawing.Rectangle]::new(0,0,1920,1080)
$left=[Drawing.Rectangle]::new(-1920,0,1920,1080)
$right=[Drawing.Rectangle]::new(1920,0,1920,1080)
$above=[Drawing.Rectangle]::new(0,-1080,1920,1080)
$monitors=@()
Check ((Arrival 1 0) -eq -1) 'Empty desktop picked a monitor'
$monitors=@([Drawing.Rectangle]::Empty)
Check ((Arrival -1 -1) -eq -1) 'Empty bounds picked a monitor'
$monitors=@($right,$left,$main)
Check ((Arrival 0 0) -eq -1) 'Zero direction picked a monitor'
Check ((Arrival -1 0) -eq 1 -and (Arrival 1 0) -eq 0) 'Arrival used an internal side seam'
Check ((Arrival 0 -1) -eq 2 -and (Arrival 0 1 -50 10) -eq 1) 'Tied edges ignored cursor display'
$monitors=@($main,$above)
Check ((Arrival 0 -1) -eq 1 -and (Arrival 0 1 100 -1) -eq 0) 'Arrival used a vertical seam'
Check ((Arrival 1 0 100 -1) -eq 1) 'Stacked side tie ignored negative cursor Y'
# Equal projections on a diagonal. Both corners are exposed.
$monitors=@($right,[Drawing.Rectangle]::new(0,-1920,1920,1080))
Check ((Arrival 1 -1 2000 100) -eq 0 -and (Arrival 1 -1 10 -1000) -eq 1) 'Tied diagonal ignored cursor display'
# A small display can cover only the very end of one edge of the larger one.
foreach($gap in 0,16) {
    foreach($dx in -1,1) {
        foreach($dy in -1,1) {
            $x=if($dx -lt 0){-320-$gap}else{1920+$gap}
            $y=if($dy -lt 0){0}else{880}
            $monitors=@($main,[Drawing.Rectangle]::new($x,$y,320,200))
            Check ((Arrival $dx $dy) -eq 1) "Blocked side of corner $dx,$dy gap $gap"
            Check ((Arrival $dx (-$dy)) -eq 0) "Exposed opposite corner lost $dx,$dy gap $gap"
            $x=if($dx -lt 0){0}else{1600}
            $y=if($dy -lt 0){-200-$gap}else{1080+$gap}
            $monitors=@($main,[Drawing.Rectangle]::new($x,$y,320,200))
            Check ((Arrival $dx $dy) -eq 1) "Blocked end of corner $dx,$dy gap $gap"
            Check ((Arrival (-$dx) $dy) -eq 0) "Exposed opposite end lost $dx,$dy gap $gap"
        }
    }
}
$monitors=@($main)
Check ((Zone 0 600).X -eq -1 -and (Zone 1919 600).X -eq 1) 'Single screen sides'
Check ((Zone 1919 0).Y -eq -1 -and (Zone 960 1079).Shelf) 'Corner or bottom picker'
foreach($scale in 1,1.25,1.5,2) {
    $monitors=@($main)
    foreach($d in 1,2,45,71,95,140,250,540) {
        Check (!(Zone $d 540 $scale) -and !(Zone (1919-$d) 540 $scale)) "Interior side $d armed ($scale)"
        Check (!(Zone 960 $d $scale) -and !(Zone 960 (1079-$d) $scale)) "Interior top/bottom $d armed ($scale)"
        Check (!(Zone $d $d $scale) -and !(Zone (1919-$d) (1079-$d) $scale)) "Interior corner $d armed ($scale)"
    }
    Check ((Zone 0 540 $scale).X -eq -1 -and (Zone 1919 540 $scale).X -eq 1) 'Outermost side pixels'
    Check ((Zone 400 0 $scale).Y -eq -1 -and (Zone 960 1079 $scale).Y -eq 1) 'Outermost end pixels'
    Check-CenterEdges 960 0 1079 $scale
    Check ((Zone 1919 0 $scale).X -eq 1) 'Top right diagonal'
    $reach=[int][math]::Floor(94*$scale)
    $rail=(Zone 0 540 $scale).Rail
    Check ($rail -eq [Drawing.Rectangle]::new(0,$reach,1,(1080-2*$reach))) "Left rail covers a corner or desktop ($scale)"
    Check ((Zone 960 0 $scale).Rail -eq [Drawing.Rectangle]::new($reach,0,(1920-2*$reach),1)) "Full straight top rail ($scale)"
    $band=[int](328*$scale)
    $bottomLeft=Zone 200 1079 $scale
    $bottomRight=Zone 1719 1079 $scale
    foreach($hit in $bottomLeft,$bottomRight) {
        Check ($hit.X -eq 0 -and $hit.Y -eq 1 -and !$hit.Shelf) "Expected straight bottom beside picker ($scale)"
    }
    Check ($bottomLeft.Rail -eq [Drawing.Rectangle]::FromLTRB($reach,1079,(961-$band),1080)) "Bottom left rail ($scale)"
    Check ($bottomRight.Rail -eq [Drawing.Rectangle]::FromLTRB((960+$band),1079,(1920-$reach),1080)) "Bottom right rail ($scale)"
    foreach($dx in -1,1) {
        foreach($dy in -1,1) {
            $cx=if($dx -eq -1){0}else{1919}
            $cy=if($dy -eq -1){0}else{1079}
            $alongX=Zone ($cx-$dx*($reach-1)) $cy $scale
            $alongY=Zone $cx ($cy-$dy*($reach-1)) $scale
            foreach($hit in @((Zone $cx $cy $scale),$alongX,$alongY)) {
                Check ($hit.X -eq $dx -and $hit.Y -eq $dy -and !$hit.Shelf) "Wrong corner $dx,$dy at $scale"
            }
            Check (!(Zone ($cx-$dx) ($cy-$dy) $scale)) "Inside corner armed $dx,$dy at $scale"
            Check ((Zone ($cx-$dx*$reach) $cy $scale).X -eq 0 -and (Zone $cx ($cy-$dy*$reach) $scale).Y -eq 0) 'Corner bled onto a side'
        }
    }
    $monitors=@($left)
    Check ((Zone -1 540 $scale).Rail.X -eq -1) "Right rail on negative-origin display ($scale)"
    Check ((Zone -1920 1079 $scale).Y -eq 1 -and (Zone -1 0 $scale).X -eq 1) 'Negative display diagonal'
    Check (!(Zone -1919 540 $scale) -and !(Zone -2 540 $scale) -and !(Zone -960 1 $scale)) 'Negative-origin interior activated'
    $monitors=@($right,$left,$main)
    foreach($x in -1,0,1919,1920) {
        foreach($y in 0,140,540,1079) {
            Check (!(Zone $x $y $scale)) "Side seam at $x,$y ($scale)"
        }
    }
    Check ((Zone -1920 540 $scale).X -eq -1 -and (Zone 3839 540 $scale).X -eq 1) 'Outer edges'
    Check-CenterEdges -960 0 1079 $scale
    Check-CenterEdges 2880 0 1079 $scale
    $monitors=@($main,$above)
    foreach($x in 0,240,960,1700,1919) {
        Check (!(Zone $x 0 $scale) -and !(Zone $x -1 $scale)) "Vertical seam at $x ($scale)"
    }
    Check-CenterEdges 960 -1080 1079 $scale
}
$monitors=@($main,[Drawing.Rectangle]::new(1920,520,1280,900))
Check ((Zone 1919 519).Rail.Bottom -eq 520) 'Rail extends onto a seam'
Check ((Zone 1919 519).Bounds.Bottom -eq 520 -and !(Zone 1919 520)) 'Partially shared right edge'
Check ((Zone 1920 1080).Bounds.Top -eq 1080 -and !(Zone 1920 1079)) 'Partially shared left edge'
$monitors=@($main,[Drawing.Rectangle]::new(0,-1080,1280,1080))
$offsetTop=Zone 1600 0
Check (!(Zone 960 0) -and $offsetTop.X -eq 0 -and $offsetTop.Y -eq -1 -and !$offsetTop.Shelf -and $offsetTop.Bounds.Left -eq 1280) 'Offset straight top'
$monitors=@($main,[Drawing.Rectangle]::new(0,1080,1280,1080))
$offsetBottom=Zone 1600 1079
Check (!(Zone 960 1079) -and !(Zone 960 1080)) 'Offset bottom seam activated'
Check ($offsetBottom.X -eq 0 -and $offsetBottom.Y -eq 1 -and $offsetBottom.Shelf -and $offsetBottom.Bounds.Left -eq 1280) 'Offset bottom picker'
$monitors=@($main,[Drawing.Rectangle]::new(1920,-900,1280,920))
Check (!(Zone 1919 33)) 'Diagonal crossed a blocked corner'
$monitors=@($main,[Drawing.Rectangle]::new(1920,78,1280,1080))
Check (!(Zone 1919 3)) 'Neighbor label clipped in narrow opening'
$monitors=@($main,[Drawing.Rectangle]::new(1928,0,1280,900))
Check (!(Zone 1919 500)) 'Small pointer gap'
$monitors=@($main,[Drawing.Rectangle]::new(3200,0,1280,1080),[Drawing.Rectangle]::new(0,-1080,4480,1080))
Check ((Zone 1919 500).X -eq 1) 'Exposed edge across large gap'
if($LayoutOnly) {
    'PASS AirDrop arrival screens and simulated perimeter layouts'
    return
}
# Compare a real snapshot with a simulated hot-plug and DPI change. No OS settings changed.
$type=$asm.GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
$scaleOf=$type.GetMethod('EdgeScale',[Reflection.BindingFlags]'Static,NonPublic')
$monitors=[Drawing.Rectangle[]]@([Windows.Forms.Screen]::AllScreens | ForEach-Object Bounds)
$scales=[double[]]@($monitors | ForEach-Object { $scaleOf.Invoke($null,@($_.Location)) })
$same=$type.GetMethod('SameDesktop',$flags)
$type.GetField('edgeScreens',$flags).SetValue($app,$monitors)
$type.GetField('edgeScales',$flags).SetValue($app,$scales)
$type.GetField('edgeHeld',$flags).SetValue($app,$true)
Check ($same.Invoke($app,@())) 'Snapshot rejected current display configuration'
$scales[0]+=0.25
Check (!$same.Invoke($app,@())) 'Stale monitor DPI accepted'
$scales[0]-=0.25
$type.GetField('edgeScreens',$flags).SetValue($app,[Drawing.Rectangle[]]@())
Check (!$same.Invoke($app,@())) 'Disconnected monitor accepted'
"PASS AirDrop perimeter only, staggered edges, vertical stacks, mixed DPI, live display count $($monitors.Count), hot-plug"
