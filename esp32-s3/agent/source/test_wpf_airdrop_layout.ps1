#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestExe)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Drawing,System.Windows.Forms,PresentationFramework
$asm=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $TestExe).Path)
$find=$asm.GetType('OfficeChat.AirDropZone',$true).GetMethod('Find')
function Check($ok,$why) { if(!$ok){throw $why} }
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
$main=[Drawing.Rectangle]::new(0,0,1920,1080)
$left=[Drawing.Rectangle]::new(-1920,0,1920,1080)
$right=[Drawing.Rectangle]::new(1920,0,1920,1080)
$above=[Drawing.Rectangle]::new(0,-1080,1920,1080)
$monitors=@($main)
Check ((Zone 0 600).X -eq -1 -and (Zone 1919 600).X -eq 1) 'Single screen sides'
Check ((Zone 1919 0).Y -eq -1 -and (Zone 960 0).Shelf) 'Corner or top picker'
foreach($scale in 1,1.25,1.5,2) {
    $monitors=@($main)
    foreach($d in 1,2,45,71,95,140,250,540) {
        Check (!(Zone $d 540 $scale) -and !(Zone (1919-$d) 540 $scale)) "Interior side $d armed ($scale)"
        Check (!(Zone 960 $d $scale) -and !(Zone 960 (1079-$d) $scale)) "Interior top/bottom $d armed ($scale)"
        Check (!(Zone $d $d $scale) -and !(Zone (1919-$d) (1079-$d) $scale)) "Interior corner $d armed ($scale)"
    }
    Check ((Zone 0 540 $scale).X -eq -1 -and (Zone 1919 540 $scale).X -eq 1) 'Outermost side pixels'
    Check ((Zone 400 0 $scale).Y -eq -1 -and (Zone 960 1079 $scale).Y -eq 1) 'Outermost end pixels'
    Check ((Zone 960 0 $scale).Shelf -and (Zone 1919 0 $scale).X -eq 1) 'Top picker or diagonal'
    $reach=[int][math]::Floor(94*$scale)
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
    Check ((Zone -1920 1079 $scale).Y -eq 1 -and (Zone -1 0 $scale).X -eq 1) 'Negative display diagonal'
    Check (!(Zone -1919 540 $scale) -and !(Zone -2 540 $scale) -and !(Zone -960 1 $scale)) 'Negative-origin interior activated'
    $monitors=@($right,$left,$main)
    foreach($x in -1,0,1919,1920) {
        foreach($y in 0,140,540,1079) {
            Check (!(Zone $x $y $scale)) "Side seam at $x,$y ($scale)"
        }
    }
    Check ((Zone -1920 540 $scale).X -eq -1 -and (Zone 3839 540 $scale).X -eq 1) 'Outer edges'
    Check ((Zone -960 0 $scale).Shelf -and (Zone 2880 0 $scale).Shelf) 'Outer top pickers'
    $monitors=@($main,$above)
    foreach($x in 0,240,960,1700,1919) {
        Check (!(Zone $x 0 $scale) -and !(Zone $x -1 $scale)) "Vertical seam at $x ($scale)"
    }
    Check ((Zone 960 -1080 $scale).Shelf -and (Zone 960 1079 $scale).Y -eq 1) 'Stack outside'
}
$monitors=@($main,[Drawing.Rectangle]::new(1920,520,1280,900))
Check ((Zone 1919 519).Bounds.Bottom -eq 520 -and !(Zone 1919 520)) 'Partially shared right edge'
Check ((Zone 1920 1080).Bounds.Top -eq 1080 -and !(Zone 1920 1079)) 'Partially shared left edge'
$monitors=@($main,[Drawing.Rectangle]::new(0,-1080,1280,1080))
Check (!(Zone 960 0) -and (Zone 1600 0).Shelf -and (Zone 1600 0).Bounds.Left -eq 1280) 'Offset picker'
$monitors=@($main,[Drawing.Rectangle]::new(1920,-900,1280,920))
Check (!(Zone 1919 33)) 'Diagonal crossed a blocked corner'
$monitors=@($main,[Drawing.Rectangle]::new(1920,78,1280,1080))
Check (!(Zone 1919 3)) 'Neighbor label clipped in narrow opening'
$monitors=@($main,[Drawing.Rectangle]::new(1928,0,1280,900))
Check (!(Zone 1919 500)) 'Small pointer gap'
$monitors=@($main,[Drawing.Rectangle]::new(3200,0,1280,1080),[Drawing.Rectangle]::new(0,-1080,4480,1080))
Check ((Zone 1919 500).X -eq 1) 'Exposed edge across large gap'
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
