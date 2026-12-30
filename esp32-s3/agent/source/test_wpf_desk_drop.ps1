#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestExe,[string]$ScreenshotDirectory,[switch]$Edges,[switch]$NativeHitTest)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('desk-drop-'+[guid]::NewGuid())
$MailboxRoot=$app.Root=Join-Path $fixture 'chat'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $MailboxRoot
. (Join-Path $PSScriptRoot wpf/Bridge.ps1)
function Field($name) {$type.GetField($name,$flags).GetValue($app)}
function RunUI($name,[object[]]$values=@()) {$type.GetMethod($name,$flags).Invoke($app,$values)}
function Check($ok,$message) { if (!$ok) {throw $message} }
function Pump([int]$ms=400) {
    $until=[datetime]::Now.AddMilliseconds($ms)
    do {
        $window.Dispatcher.Invoke([action]{},[Windows.Threading.DispatcherPriority]::Background)
        Start-Sleep -Milliseconds 20
    } while ([datetime]::Now -lt $until)
}
function Capture($name,$surface=$window.Content) {
    Pump
    if (!$ScreenshotDirectory) {return}
    [void][IO.Directory]::CreateDirectory($ScreenshotDirectory)
    $b=[Windows.Media.Imaging.RenderTargetBitmap]::new([int]$surface.ActualWidth,[int]$surface.ActualHeight,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $sky=if($Edges -and $shelf -and $shelf.Expanded -and $surface -eq $window.Content){Inner $shelf 'backdrop'}
    if($sky -and $sky.IsVisible) {
        $b=[Windows.Media.Imaging.RenderTargetBitmap]::new([int]$sky.ActualWidth,[int]$sky.ActualHeight,96,96,[Windows.Media.PixelFormats]::Pbgra32)
        $b.Render($sky)
        $drawing=[Windows.Media.DrawingVisual]::new()
        $ctx=$drawing.RenderOpen()
        $offset=$sky.PointFromScreen($surface.PointToScreen([Windows.Point]::new(0,0)))
        $ctx.DrawRectangle([Windows.Media.VisualBrush]::new($surface),$null,[Windows.Rect]::new($offset,$surface.RenderSize))
        $ctx.Close()
        $b.Render($drawing)
    } else { $b.Render($surface) }
    $png=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($b))
    $s=[IO.File]::Create((Join-Path $ScreenshotDirectory $name))
    try {$png.Save($s)} finally {$s.Dispose()}
}
function Drop-On($name) {
    $button=((Field mapDesks)|Where-Object Name -eq $name).Button
    $point=[Windows.Point]::new($button.ActualWidth/2,$button.ActualHeight/2)
    $ctor=[Windows.DragEventArgs].GetConstructors($flags)[0]
    $event=$ctor.Invoke(@($data,[Windows.DragDropKeyStates]::None,[Windows.DragDropEffects]::Copy,$button,$point))
    $event.RoutedEvent=[Windows.DragDrop]::PreviewDropEvent
    $button.RaiseEvent($event)
    Check $event.Handled 'Drop leaked to the editor'
    $event.Effects
}
function Click($button) {$button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))}
$backend=[RunspaceFactory]::CreateRunspace()
try {
    Initialize-ChatMailbox $MailboxRoot
    $peers=@(
        @{id='ABCD1234';name='Vlad';fingerprint=('A'*64);online=$true;trusted=$true}
        @{id='1234ABCD';name='Mykola';fingerprint=('B'*64);online=$false;trusted=$true}
        @{id='1234AAAA';name='Dima';fingerprint=('D'*64);online=$true;trusted=$true})
    $roster=@{self_id='FFFFFFFF';self_name='Alex';self_fingerprint=('C'*64);self_ai_working=$false;agents=$peers;candidates=@()}
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    foreach ($peer in $peers) { Write-ChatObject "$MailboxRoot\trusted\$($peer.id).json" $peer }
    $folder=Join-Path $fixture 'Photos'
    $file=Join-Path $fixture 'plan.txt'
    [void][IO.Directory]::CreateDirectory($folder)
    [IO.File]::WriteAllText($file,'sample')
    [IO.File]::WriteAllText((Join-Path $folder 'sample.txt'),'sample')
    $data=[Windows.DataObject]::new()
    $data.SetData([Windows.DataFormats]::FileDrop,[string[]]@($file,$folder))
    $backend.Open()
    $backend.SessionStateProxy.SetVariable('MailboxRoot',$MailboxRoot)
    $backend.SessionStateProxy.SetVariable('project',$PSScriptRoot)
    $ps=[PowerShell]::Create()
    $ps.Runspace=$backend
    [void]$ps.AddScript('. "$project/agent_chat_ui.ps1" -MailboxRoot $MailboxRoot; . "$project/wpf/Bridge.ps1"',$false).Invoke()
    if($ps.HadErrors){throw $ps.Streams.Error[0]}
    $type.GetField('backend',$flags).SetValue($app,$backend)
    if($Edges) {
        function Inner($object,$key) {$object.GetType().GetField($key,$flags).GetValue($object)}
        function Clock-Running($light) {
            $light.GetType().BaseType.GetField('clock',$flags).GetValue($light).IsRunning
        }
        $motion=[Windows.SystemParameters]::ClientAreaAnimation -and ![Windows.SystemParameters]::HighContrast -and ![Windows.SystemParameters]::IsRemoteSession
        function Get-VisibleWave($side) {
            $wave=Inner $side 'wave'
            $recipient=(Inner $side 'target').Seat.Name
            Check ($wave -is [Windows.FrameworkElement]) 'Side wave missing or not a WPF FrameworkElement'
            Check $wave.IsVisible "Wave hidden during accepted drag for $recipient"
            $label=[Windows.Automation.AutomationProperties]::GetName($wave)
            Check ($recipient -and $label -and $label.Contains($recipient)) "Wave automation name '$label' missing $recipient"
            $wave
        }
        function Arm([int]$x,[int]$y) {
            $type.GetField('dragRoster',$flags).SetValue($app,(Field edgeRoster))
            RunUI PlaceDropEdges @($bounds,[Drawing.Point]::new($bounds.X+$x,$bounds.Y+$y))
        }
        function Gesture($node,$eventId,$payload,$point=$null) {
            if($null -eq $point) {$point=[Windows.Point]::new($node.ActualWidth/2,$node.ActualHeight/2)}
            $args1=[Windows.DragEventArgs].GetConstructors($flags)[0].Invoke(@($payload,[Windows.DragDropKeyStates]::LeftMouseButton,[Windows.DragDropEffects]::Copy,$node.PSObject.BaseObject,$point))
            $args1.RoutedEvent=$eventId
            $node.RaiseEvent($args1)
            $args1.Effects
        }
        function Wait-EdgePrompt($name,$id,[bool]$quick=$false) {
            # The drop is dispatched after OLE returns. File inspection also runs asynchronously.
            for($i=0;$i -lt 100;$i++) {
                Pump 40
                Check ($null -eq (Field composerWindow)) "Edge drop opened the main chat for $name"
                $prompt=Field edgePrompt
                if(!$prompt){continue}
                $dialog=Inner $prompt 'window'
                $drop=Inner $prompt 'drop'
                if($dialog.IsVisible -and $drop.Files){break}
            }
            Check ($prompt -and $dialog.IsVisible -and $drop.Files.Count -eq 2) "Missing edge preview for $name"
            Check (![Windows.Interop.ComponentDispatcher]::IsThreadModal -and $null -eq (Field deskDrop)) 'Edge prompt took over the office map or entered a modal loop'
            Check ($drop.To.Name -ceq $name -and $drop.To.Id -ceq $id -and !$drop.Sending) "Wrong edge transfer for $name"
            $send=Inner $prompt 'send'
            $cancel=Inner $prompt 'cancel'
            $timer=Inner $prompt 'timer'
            Check ($cancel.IsVisible -and $cancel.IsEnabled -and $send.IsVisible -and $send.IsEnabled) "Missing prompt actions for $name"
            Check ($timer -is [Windows.Threading.DispatcherTimer] -and $timer.IsEnabled -eq $quick -and $drop.Quick -eq $quick) "Wrong confirmation mode for $name"
            if($quick) {
                # A second window can be active. The countdown only requires a visible, restored prompt.
                Check ($dialog.WindowState -ne [Windows.WindowState]::Minimized) 'Fast prompt opened minimized'
                Check ((Inner $prompt 'seconds') -eq 5 -and $timer.Interval -eq [timespan]::FromSeconds(1)) 'Expected a five-second countdown'
                Check ((Inner $prompt 'notice').Text -ceq '5 с') 'Wrong countdown in prompt'
            }
            Check (!(Get-ChildItem "$MailboxRoot/outbox")) "Edge transfer queued before confirmation for $name"
            $prompt
        }
        function Cancel-EdgePrompt($prompt) {
            $dialog=Inner $prompt 'window'
            $timer=Inner $prompt 'timer'
            Click (Inner $prompt 'cancel')
            Pump 80
            Check ($null -eq (Field edgePrompt) -and !$dialog.IsVisible -and !$timer.IsEnabled) 'Cancel retained the prompt or countdown'
            Check ($null -eq (Field composerWindow) -and !(Get-ChildItem "$MailboxRoot/outbox")) 'Cancel opened chat or queued a transfer'
        }
        function Drop-LeftEdge {
            Arm 0 ($bounds.Height/2)
            $root=(Inner (Field edgeSide) 'window').Content
            Check ((Gesture $root ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Left edge rejected file hover'
            Check ((Gesture $root ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'Copy') 'Left edge rejected drop'
        }
        Add-Type -AssemblyName System.Windows.Forms
        $bounds=[Windows.Forms.Screen]::PrimaryScreen.Bounds
        $type.GetField('edgeScreens',$flags).SetValue($app,[Drawing.Rectangle[]]@($bounds))
        [Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new())
        $type.GetField('edgeEnabled',$flags).SetValue($app,$true)
        $window=[Windows.Window]::new()
        Write-ChatObject "$MailboxRoot\roster.json" @{self_id=$roster.self_id;agents=@()}
        RunUI RefreshEdgeRoster
        for($i=0;$i -lt 50 -and (Field edgeReading);$i++){Pump 100}
        Check ((Field edgeRoster) -and (Field edgeRoster).Peers.Count -eq 0) 'Expected empty startup roster'
        Check ((Field edgeReadAfter) -le [datetime]::UtcNow) 'Empty startup roster delayed discovery'
        $peers[0].transfer_status='ready'
        $roster.agents+=@(
            @{id='A0000001';name='Sasha';fingerprint=('F'*64);online=$true;trusted=$true}
            @{id='A0000002';name='Nestor';fingerprint=('1'*64);online=$true;trusted=$true}
            @{id='A0000003';name='Oleg';fingerprint=('2'*64);online=$true;trusted=$true;transfer_status='ready'})
        Write-ChatObject "$MailboxRoot\roster.json" $roster
        foreach ($peer in $roster.agents) { Write-ChatObject "$MailboxRoot\trusted\$($peer.id).json" $peer }
        RunUI RefreshEdgeRoster
        for($i=0;$i -lt 50 -and (Field edgeReading);$i++){Pump 100}
        Check ((Field edgeReadAfter) -gt [datetime]::UtcNow) 'Populated roster lost its cache'
        $window.Close()
        $r=Field edgeRoster
        Check ($r.Peers.Count -eq 5 -and $r.Self.Name -ceq 'Олексій') 'Bad cold roster'
        Check ($r.Neighbor(-1,0).Seat.Name -ceq 'Влад') 'Left neighbor'
        Check ($r.Neighbor(1,0).Seat.Name -ceq 'Саша') 'Right neighbor'
        Check ($r.Neighbor(1,-1).Seat.Name -ceq 'Нестор') 'Diagonal'
        $r.Self=($r.Peers|Where-Object {$_.Place.Name -ceq 'Саша'}).Place
        Check ($r.Neighbor(0,-1).Seat.Name -ceq 'Нестор' -and $r.Neighbor(1,-1).Seat.Name -ceq 'Дімасік') 'Sasha neighbors'
        # Local screen directions (x,y). Only Nestor and Dimasik face down.
        # Diagonals can span the aisle. Empty directions never get a substitute.
        $neighbors=@{
            'Влад'    = @{'1,0'='Олексій';'1,-1'='Нестор'}
            'Олексій' = @{'-1,0'='Влад';'1,0'='Саша';'1,-1'='Нестор'}
            'Нестор'  = @{'1,-1'='Олексій';'0,-1'='Саша';'-1,-1'='Микола';'-1,0'='Дімасік'}
            'Дімасік' = @{'1,0'='Нестор';'1,-1'='Саша';'0,-1'='Микола';'-1,-1'='Олег'}
            'Саша'    = @{'-1,0'='Олексій';'0,-1'='Нестор';'1,-1'='Дімасік';'1,0'='Микола'}
            'Микола'  = @{'-1,-1'='Нестор';'-1,0'='Саша';'0,-1'='Дімасік';'1,-1'='Олег'}
            'Олег'    = @{'-1,-1'='Дімасік';'-1,1'='Микола'}
        }
        # Mutate only a private snapshot, keeping the bridge's dictionary types.
        $office=$app.Call('edge-roster')
        $byDesk=@{}
        $places=[Collections.Generic.List[Collections.Generic.Dictionary[string,object]]]::new()
        foreach($row in $office['map_seats']) {
            if(!$neighbors.ContainsKey($row.name)){continue}
            $number=$places.Count+1
            $row['id']='B{0:X7}' -f $number
            $row['fingerprint']=([string]$number)*64
            $row['enabled']=$true
            $row['status']='У мережі'
            $row['transfer_status']='ready'
            $places.Add($row)
            $byDesk[$row.name]=$row
        }
        Check ($places.Count -eq 7 -and $byDesk.Count -eq 7) 'Expected seven unique office desks'
        $office['map_seats']=$places
        foreach($name in $neighbors.Keys) {
            $office['self_id']=$byDesk[$name].id
            RunUI CacheEdgeRoster @($office)
            $layout=Field edgeRoster
            Check ($layout.Self.Name -ceq $name -and $layout.Peers.Count -eq 6) "Wrong local desk or peer count for $name"
            foreach($x in -1..1) {
                foreach($y in -1..1) {
                    if($x -eq 0 -and $y -eq 0){continue}
                    $expected=$neighbors[$name]["$x,$y"]
                    $actual=$layout.Neighbor($x,$y)
                    if($expected) {
                        Check ($actual.Seat.Name -ceq $expected -and $actual.Seat.Id -ceq $byDesk[$expected].id) "Expected $expected at ($x,$y) from $name"
                    } else {
                        Check ($null -eq $actual) "Unexpected neighbor at ($x,$y) from $name"
                    }
                }
            }
        }
        $office['self_id']=$byDesk['Влад'].id
        $byDesk['Нестор']['transfer_status']='offline'
        RunUI CacheEdgeRoster @($office)
        Check ($null -eq (Field edgeRoster).Neighbor(1,-1)) 'Offline diagonal replaced by a more distant desk'
        $byDesk['Нестор']['transfer_status']='ready'
        $office['self_id']=$byDesk['Нестор'].id
        $byDesk['Саша']['transfer_status']='offline'
        $byDesk['Саша']['status']='Не на роботі'
        RunUI CacheEdgeRoster @($office)
        $layout=Field edgeRoster
        Check ($null -eq $layout.Neighbor(0,-1) -and $layout.Neighbor(-1,-1).Seat.Name -ceq 'Микола') 'Offline Sasha replaced or adjacent desk lost'
        $byDesk['Дімасік']['id']=$office['self_id']
        RunUI CacheEdgeRoster @($office)
        Check ($null -ne (Field edgeRoster) -and $null -eq (Field edgeRoster).Self) 'Ambiguous self resolved to a desk'

        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        # Approaching an exposed edge without touching it must not create a target.
        foreach($inset in 1,40) {
            Arm $inset ($bounds.Height/2)
            Check (!(Field edgeSide) -and !(Field edgeShelf)) "Armed $inset pixels inside the left edge"
        }
        Arm ($bounds.Width/2) 1
        Check (!(Field edgeSide) -and !(Field edgeShelf)) 'Armed one pixel below the top edge'

        # Moving toward the second display must not arm either side of the seam.
        $second=[Drawing.Rectangle]::new($bounds.Right,$bounds.Y,$bounds.Width,$bounds.Height)
        $type.GetField('edgeScreens',$flags).SetValue($app,[Drawing.Rectangle[]]@($bounds,$second))
        Arm ($bounds.Width-1) ($bounds.Height/2)
        Check (!(Field edgeSide)) 'Right edge leads to a local display'
        RunUI PlaceDropEdges @($second,[Drawing.Point]::new($second.X,$second.Y+$second.Height/2))
        Check (!(Field edgeSide)) 'Left edge leads back to a local display'
        RunUI PlaceDropEdges @($second,[Drawing.Point]::new($second.Right-1,$second.Y+$second.Height/2))
        Check ((Inner (Field edgeSide) 'target').Seat.Name -ceq 'Саша') 'Wrong outer display target'
        $side=Field edgeSide
        $window=Inner $side 'window'
        Pump
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy' -and $side.Expanded) 'Right side expansion'
        $wave=Get-VisibleWave $side
        Capture 'wave-right.png' $wave
        Arm ($bounds.Width-1) ($bounds.Height/2)
        Check (!(Inner (Field edgeSide) 'window').IsVisible) 'Drop surface stayed on a seam'
        Check (!(Inner $side 'selected') -and !(Clock-Running $wave)) 'Seam retained a recipient or particles'
        Pump 260
        Check (!$wave.IsVisible) 'Right wave stayed on a seam'
        $type.GetField('edgeScreens',$flags).SetValue($app,[Drawing.Rectangle[]]@($bounds))
        Arm 0 ($bounds.Height/2)
        $side=Field edgeSide
        $window=Inner $side 'window'
        Check ($window.IsVisible -and !$side.Expanded) 'Leftmost pixel did not arm the side target'
        Arm 1 ($bounds.Height/2)
        Check (!$window.IsVisible -and !$side.Expanded) 'Unexpanded side target stayed armed off the edge'
        Arm 0 ($bounds.Height/2)
        Pump
        Check (!$window.IsActive -and $window.IsVisible) 'Drop surface took focus'
        Check ((Inner $side 'panel').Opacity -eq 0) 'Unconfirmed drag captured the desktop beside the edge'
        $text=[Windows.DataObject]::new([Windows.DataFormats]::Text,'x')
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $text) -eq 'None' -and !$side.Expanded) 'Accepted text'
        Check (!(Inner $side 'wave').IsVisible) 'Rejected text showed the wave'
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy' -and $side.Expanded) 'Side expansion'
        Arm 40 ($bounds.Height/2)
        Check ($window.IsVisible -and $side.Expanded -and (Inner $side 'selected')) 'Expanded side lost the file inside the target'
        $wave=Get-VisibleWave $side
        Capture 'wave-left.png' $wave
        Check ((Clock-Running $wave) -eq $motion) 'Edge animation ignored motion preferences'
        Check (!$wave.IsHitTestVisible -and !(Inner $wave 'layer').IsActive) 'Light stole focus or hit testing'
        if($NativeHitTest) {
            # Only use this probe on an interactive desktop without other topmost overlays.
            Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AirDropHit {
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(System.Drawing.Point p);
}
"@
            $b=$side.Area
            $inside=[Drawing.Point]::new($b.Left+5,$b.Top+[int]($b.Height/2))
            $outside=[Drawing.Point]::new($b.Left+5,$b.Top-24)
            $inputHandle=Inner $side 'handle'
            Check ([AirDropHit]::WindowFromPoint($inside) -eq $inputHandle) 'Native side target lost input'
            $other=[AirDropHit]::WindowFromPoint($outside)
            Check ($other -ne $inputHandle -and $other -ne (Inner $wave 'hwnd')) 'Native glow blocked desktop'
            'Native input hit test passed'
        }

        # Move along one exposed wall without changing the OLE window or restarting the wave.
        $wallRoot=$window.Content
        $wallHandle=Inner $side 'handle'
        $wallPeer=Inner $side 'target'
        $wallSelection=Inner $side 'selected'
        $generation=Inner $wave 'generation'
        $patchSize=$side.Area.Size
        $wallScale=$side.Scale
        Check ($wallPeer.Seat.Name -ceq 'Влад' -and $wallPeer.Seat.Id -ceq 'ABCD1234' -and
            $wallSelection.Tag -eq $wallPeer) 'Wrong initial left wall recipient'
        $upperY=[int]($bounds.Height*0.32)
        $lowerY=[int]($bounds.Height*0.68)
        $middleY=[int]($bounds.Height/2)
        foreach($wallY in @($upperY,($upperY+12),$upperY,$lowerY,($lowerY-12),$middleY)) {
            $screenY=$bounds.Top+$wallY
            Arm 0 $wallY
            $cursor=$wallRoot.PointFromScreen([Windows.Point]::new($bounds.Left,$screenY))
            Check ((Gesture $wallRoot ([Windows.DragDrop]::PreviewDragOverEvent) $data $cursor) -eq 'Copy') "Lost file at left edge y=$wallY"
            # Area is in physical pixels and must track immediately, even for moves inside the old patch.
            $patch=$side.Area
            Check ($patch.Left -eq $bounds.Left -and $patch.Size -eq $patchSize -and
                [math]::Abs($patch.Top+$patch.Height/2-$screenY) -le 2) "Left hit patch lagged at y=$wallY"
            Check ((Inner $side 'selected') -eq $wallSelection -and (Inner $side 'target') -eq $wallPeer -and
                $wave.IsVisible -and (Inner $wave 'generation') -eq $generation) "Left drag restarted at y=$wallY"
            $expectedFocus=$wallY/$wallScale
            if($motion -and $wallY -eq $lowerY) {
                Check ([math]::Abs((Inner $wave 'focusAlong')-$expectedFocus) -gt 2) 'Wave snapped instantly on the long jump'
            }

            Pump 300
            Check ((Field edgeSide) -eq $side -and (Inner $side 'window') -eq $window -and $window.Content -eq $wallRoot -and
                (Inner $side 'handle') -eq $wallHandle -and $window.IsVisible -and $side.Expanded) "Left input window changed at y=$wallY"
            Check ((Inner $side 'selected') -eq $wallSelection -and $wallSelection.Tag -eq $wallPeer -and
                (Get-VisibleWave $side) -eq $wave -and (Inner $wave 'generation') -eq $generation -and
                (Clock-Running $wave) -eq $motion) "Left wave or recipient changed at y=$wallY"
            foreach($surface in $wallRoot,$wave) {
                $origin=$surface.PointToScreen([Windows.Point]::new(0,0))
                Check ([math]::Abs($origin.Y-$bounds.Top) -le 2 -and
                    [math]::Abs($surface.ActualHeight*$wallScale-$bounds.Height) -le 2) "Left surface did not span the exposed height at y=$wallY"
            }
            $focus=Inner $wave 'focusAlong'
            Check ([math]::Abs($focus-$expectedFocus) -le 2) "Expected wave focus at $expectedFocus DIP, got $focus"
            if($NativeHitTest) {
                $offY=if($wallY -lt $middleY){$bounds.Top+$lowerY}else{$bounds.Top+$upperY}
                Check ([AirDropHit]::WindowFromPoint([Drawing.Point]::new($bounds.Left+5,$screenY)) -eq $wallHandle) "Moving patch missed input at y=$wallY"
                Check ([AirDropHit]::WindowFromPoint([Drawing.Point]::new($bounds.Left,$offY)) -eq $wallHandle) 'Outermost pixel lost the drag strip'
                foreach($inset in 1,5) {
                    $hit=[AirDropHit]::WindowFromPoint([Drawing.Point]::new($bounds.Left+$inset,$offY))
                    Check ($hit -ne $wallHandle -and $hit -ne (Inner $wave 'hwnd')) "Left wall intercepted input $inset pixels inland outside the patch"
                }
            }
            if($wallY -eq $lowerY){Capture 'wall-follow.png' $wave}
        }

        $moved=$app.Call('edge-roster')
        $moved['self_id']='A0000002'
        RunUI CacheEdgeRoster @($moved)
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'None') 'Drop accepted after local desk changed'
        Check (!$window.IsVisible -and !(Inner $side 'selected') -and !(Clock-Running $wave)) 'Desk change retained an active target'
        if($NativeHitTest) {
            $other=[AirDropHit]::WindowFromPoint($inside)
            Check ($other -ne $inputHandle -and $other -ne (Inner $wave 'hwnd')) 'Reversing wave intercepted the desktop'
        }
        Pump 260
        Check (!$wave.IsVisible) 'Wave stayed visible after local desk changed'
        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        Arm 0 ($bounds.Height/2)
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'No recovery after seat change'
        $wave=Get-VisibleWave $side
        # The surface keeps its layout during a drag, but the binding can change underneath it.
        $changed=$app.Call('edge-roster')
        ($changed.map_seats | Where-Object id -eq 'ABCD1234').fingerprint='E'*64
        RunUI CacheEdgeRoster @($changed)
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'None') 'Changed peer acknowledged to Explorer'
        Check (!$window.IsVisible -and !$side.Expanded -and !(Inner $side 'selected') -and !(Field dragRoster)) 'Stale drop retained hover'
        Check (!(Clock-Running $wave)) 'Stale peer kept particles running'
        Pump 260
        Check (!$wave.IsVisible) 'Stale peer drop retained the wave'
        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        Arm 0 ($bounds.Height/2)
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Side failed to rearm'
        $wave=Get-VisibleWave $side
        # Finish the 235 ms reveal, then re-enter during the 175 ms reverse.
        Pump 260
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragLeaveEvent) $data
        Check (!(Inner $side 'selected') -and !(Clock-Running $wave) -and !$wave.IsHitTestVisible) 'Side stayed active during reverse'
        Pump 60
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $data) -eq 'Copy') 'Side rejected re-entry during reverse'
        Pump 260
        $wave=Get-VisibleWave $side
        Check ($window.IsVisible -and $side.Expanded -and $wave.Opacity -gt 0.95 -and (Inner $side 'selected').Tag.Seat.Name -ceq 'Влад' -and
            (Clock-Running $wave) -eq $motion) 'Old dismissal interrupted the new side hover'
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragLeaveEvent) $data
        Check (!(Inner $side 'selected')) 'Drag leave retained recipient'
        Check (!(Clock-Running $wave)) 'Drag leave kept particles running'
        Pump 260
        Check (!$wave.IsVisible -and !(Clock-Running $wave)) 'Drag leave retained the wave or clock'
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'None') 'Side accepted drop after leave'
        # Verify direct OLE tracking across the top without an intervening 80 ms timer poll.
        $layout=Field edgeRoster
        $layout.Self=($layout.Peers|Where-Object {$_.Place.Name -ceq 'Саша'}).Place
        $scale=$side.Scale
        $x0=[int][Math]::Ceiling(100*$scale)
        $x1=[int][Math]::Floor($bounds.Width/2)
        if($x1 -gt $x0+60) {
            Arm $x0 0
            Pump 80
            foreach($x in @($x0,$x1)) {
                $at=$window.Content.PointFromScreen([Windows.Point]::new(($bounds.Left+$x),$bounds.Top))
                Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data $at) -eq 'Copy') 'Top wall lost file'
                $wave=Get-VisibleWave $side
                if($x -eq $x0){$epoch=Inner $wave 'generation'}
                Pump 300
                Check ((Inner $wave 'generation') -eq $epoch -and (Inner $side 'target').Seat.Name -ceq 'Нестор' -and
                    [math]::Abs((Inner $wave 'focusAlong')-$x/$scale) -lt 2) 'Top wall restarted or did not follow OLE'
                Check ([math]::Abs($wave.ActualWidth*$scale-$bounds.Width) -le 2) 'Top wall did not fill the monitor'
                $rail=Inner $side 'track'
                Check ($side.Area.Left -ge $rail.Left -and $side.Area.Right -le $rail.Right) 'Top patch overlapped corner'
            }
            $stale=$window.Content.PointFromScreen([Windows.Point]::new(($bounds.Left+5),$bounds.Top))
            Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data $stale) -eq 'None') 'Top wall accepted a drop in a corner'
            Pump 240
        }
        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        Arm 0 ($bounds.Height/2)
        $invalid=[Windows.DataObject]::new()
        $invalid.SetData([Windows.DataFormats]::FileDrop,[string[]]@($file,'  '))
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $invalid
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $invalid) -eq 'None') 'Accepted blank file path'
        Pump 260
        Check (!(Inner $side 'wave').IsVisible) 'Invalid path retained the wave'

        # Explorer can pump a new drag onto the same window while providing file paths.
        Add-Type -ReferencedAssemblies PresentationCore,WindowsBase -TypeDefinition @"
using System;
using System.Windows;
public class ReentrantDrop : IDataObject {
    public Action OnRead;
    public string File;
    public object GetData(string f) { OnRead(); return new string[]{File}; }
    public object GetData(string f,bool c) {return GetData(f);}
    public object GetData(Type t) {throw new NotSupportedException();}
    public bool GetDataPresent(string f) {return f==DataFormats.FileDrop;}
    public bool GetDataPresent(string f,bool c) {return GetDataPresent(f);}
    public bool GetDataPresent(Type t) {return false;}
    public string[] GetFormats() {return new string[]{DataFormats.FileDrop};}
    public string[] GetFormats(bool c) {return GetFormats();}
    public void SetData(object v) {throw new NotSupportedException();}
    public void SetData(Type t,object v) {throw new NotSupportedException();}
    public void SetData(string f,object v) {throw new NotSupportedException();}
    public void SetData(string f,object v,bool c) {throw new NotSupportedException();}
}
"@
        Arm 0 ($bounds.Height/2)
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data
        $reentrant=[ReentrantDrop]::new()
        $reentrant.File=$file
        $reentrant.OnRead={
            Arm ($bounds.Width-1) ($bounds.Height/2)
            Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Cannot rearm during OLE read'
            Check ((Inner $side 'selected').Tag.Seat.Name -ceq 'Саша') 'Did not switch during OLE read'
        }
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $reentrant) -eq 'None') 'Accepted drop for previous target'
        Pump 260
        Check (!(Field composerWindow) -and !(Field edgePrompt) -and !(Field deskDrop) -and !(Field dragRoster) -and !$window.IsVisible) 'Rejected drop retained UI'
        Check (!(Inner $side 'wave').IsVisible) 'Reentrant drop retained the wave'
        Arm ($bounds.Width/2) ($bounds.Height-1)
        $shelf=Field edgeShelf
        $window=Inner $shelf 'window'
        Check ($window.IsVisible -and !$shelf.Expanded) 'Bottom pixel did not arm the shelf'
        Check ($shelf.Area.Bottom -eq $bounds.Bottom) 'Shelf is not anchored to the bottom'
        Check ($null -eq (Inner $shelf 'wave')) 'Shelf created a side wave'
        Arm ($bounds.Width/2) ($bounds.Height-2)
        Check (!$window.IsVisible -and !$shelf.Expanded) 'Unexpanded shelf stayed armed off the edge'

        # Compare the actual input rectangles, independent of the animated artwork inside each cell.
        function Get-ShelfCellBounds($cell) {
            $cell.TransformToAncestor($window.Content).TransformBounds([Windows.Rect]::new($cell.RenderSize))
        }
        function Test-ShelfLayout([int]$width,[int]$height,[string]$mode,[string]$reject,[switch]$snapshots) {
            # Arm uses these local display bounds. Round up to the first physical pixel at each DIP boundary.
            $scale=$shelf.Scale
            $bounds=[Drawing.Rectangle]::new($bounds.X,$bounds.Y,[int][math]::Ceiling($width*$scale),[int][math]::Ceiling($height*$scale))
            $type.GetField('edgeScreens',$flags).SetValue($app,[Drawing.Rectangle[]]@($bounds))
            Arm ($bounds.Width/2) ($bounds.Height-1)
            Check $window.IsVisible "Shelf did not arm at $width x $height DIP"
            $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $data ([Windows.Point]::new(0,0))
            Pump
            $slots=Inner $shelf 'slots'
            $tiles=Inner $shelf 'tiles'
            $band=Inner $shelf 'band'
            Check ($shelf.Expanded -and $slots -is [Windows.Controls.Grid]) "Expected an expanded $mode shelf grid"
            Check ($tiles.Count -eq 5 -and (Inner $band 'index') -eq -1) "Wrong initial $mode shelf targets or selection"

            $office='Влад','Олексій','Нестор','Дімасік','Саша','Микола','Олег'
            $firstRow=$office
            $secondRow=@()
            $columns=7
            $shelfHeight=186
            if($mode -eq 'narrow') {
                $firstRow='Олексій','Дімасік','Микола'
                $secondRow='Влад','Нестор','Саша','Олег'
                $columns=12
                $shelfHeight=248
            } elseif($mode -eq 'short') {
                $firstRow='Влад','Нестор','Дімасік','Саша','Олег'
                $columns=5
                $shelfHeight=100
            }
            $rows=if($secondRow.Count){2}else{1}
            Check ($slots.RowDefinitions.Count -eq $rows -and $slots.ColumnDefinitions.Count -eq $columns) "Wrong grid at $width x $height DIP"
            Check ([math]::Abs($shelf.Area.Height-$shelfHeight*$scale) -lt 1) "Wrong $mode shelf height"
            Check ($slots.Children.Count -eq ($firstRow.Count+$secondRow.Count)) "Wrong $mode shelf cell count"

            $cells=@{}
            $before=@{}
            foreach($name in $office) {
                $inactive=$name -cin 'Олексій','Микола'
                $matchesByName=@($slots.Children | Where-Object {[Windows.Automation.AutomationProperties]::GetName($_) -ceq $name})
                if($mode -eq 'short' -and $inactive) {
                    Check ($matchesByName.Count -eq 0) "Short shelf included inactive desk $name"
                    continue
                }
                Check ($matchesByName.Count -eq 1) "Expected one $mode shelf cell for $name"
                $cell=$matchesByName[0]
                Check ($cell.IsVisible -and $cell.Opacity -gt 0 -and $cell.ActualWidth -gt 0 -and $cell.ActualHeight -gt 0) "Hidden shelf desk $name"
                $row=[int]($secondRow -ccontains $name)
                $names=if($row){$secondRow}else{$firstRow}
                $span=$columns/$names.Count
                $column=$names.IndexOf($name)*$span
                Check ([Windows.Controls.Grid]::GetColumn($cell) -eq $column -and [Windows.Controls.Grid]::GetRow($cell) -eq $row -and
                    [Windows.Controls.Grid]::GetColumnSpan($cell) -eq $span -and [Windows.Controls.Grid]::GetRowSpan($cell) -eq 1) "Wrong $mode position or span for $name"
                $cells[$name]=$cell
                $before[$name]=Get-ShelfCellBounds $cell
                if($inactive) {
                    Check ($tiles.IndexOf($cell) -eq -1 -and !$cell.IsEnabled -and !$cell.IsHitTestVisible -and $null -eq $cell.Tag) "Inactive desk $name became a target"
                } else {
                    Check ($tiles.IndexOf($cell) -ge 0 -and $cell.IsEnabled -and $cell.IsHitTestVisible -and $cell.Tag.Seat.Name -ceq $name) "Missing shelf target $name"
                }
            }

            # Switch from the upper row to the far right in narrow mode. The band indexes only active tiles.
            foreach($name in 'Влад','Нестор','Саша','Дімасік','Олег') {
                $cell=$cells[$name]
                $rect=$before[$name]
                $point=[Windows.Point]::new($rect.X+$rect.Width/2,$rect.Y+$rect.Height/2)
                Check ([Windows.Rect]::new($window.Content.RenderSize).Contains($point)) "Target $name outside $mode shelf"
                Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data $point) -eq 'Copy') "Cannot hover $name on $mode shelf"
                Pump 180
                Check ((Inner $shelf 'selected') -eq $cell -and (Inner $band 'index') -eq $tiles.IndexOf($cell)) "Wrong $mode selection for $name"
                foreach($desk in $cells.Keys) {
                    Check ($slots.Children.Contains($cells[$desk]) -and (Get-ShelfCellBounds $cells[$desk]) -eq $before[$desk]) "Hovering $name moved or resized $desk on $mode shelf"
                }
                if($ScreenshotDirectory -and $snapshots) {
                    if($name -ceq 'Дімасік'){Capture "shelf-$mode.png"}
                    if($name -ceq 'Олег'){Capture "shelf-$mode-oleg.png"}
                }
            }
            if($mode -eq 'wide') {
                # The layout check above runs mid-transition. Let the 230 ms lens settle before probing its tip.
                Pump 100
                $oleg=$before['Олег']
                $tip=[Windows.Point]::new($oleg.X+$oleg.Width/2,($window.Content.ActualHeight-159))
                Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data $tip) -eq 'Copy' -and
                    (Inner $shelf 'selected') -eq $cells['Олег']) 'Lost recipient inside the lens'
                $blank=[Windows.Point]::new($before['Влад'].X+25,($window.Content.ActualHeight-136))
                Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data $blank) -eq 'None' -and
                    !(Inner $shelf 'selected')) 'Transparent area selected a recipient'
                Check ((Inner $band 'index') -eq -1) 'Lens kept its recipient while returning to rest'
                Check ((Clock-Running $band) -eq $motion) 'Lens return ignored motion preferences'
                Pump 320
                Check ($window.IsVisible -and $shelf.Expanded -and !(Inner $shelf 'selected') -and
                    (Inner $band 'index') -eq -1 -and !(Clock-Running $band)) 'Lens did not settle at rest'
                Check ((Gesture $cells['Олег'] ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Lens failed to resume after settling'
            }
            if($reject) {
                # Moving off a real target must clear it before the file is released.
                $disabled=$cells[$reject]
                Check ((Gesture $disabled ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'None' -and
                    !(Inner $shelf 'selected') -and (Inner $band 'index') -eq -1) "Hover retained a recipient over $reject"
                if($reject -ceq 'Олексій') {Capture 'shelf-office.png'}
                Check ((Gesture $disabled ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'None') "Accepted a drop on $reject"
                Pump 100
                Check (!$window.IsVisible -and !(Field edgePrompt) -and !(Field deskDrop) -and !(Field composerWindow)) "Inactive desk $reject opened a preview"
            } else {
                RunUI HideDropEdges
            }
        }
        try {
            Test-ShelfLayout 536 186 'wide' 'Олексій' -snapshots
            Test-ShelfLayout 535 248 'narrow'
            Test-ShelfLayout 300 248 'narrow' 'Микола' -snapshots
            Test-ShelfLayout 536 185 'short'
        } finally {
            RunUI HideDropEdges
            $type.GetField('edgeScreens',$flags).SetValue($app,[Drawing.Rectangle[]]@($bounds))
        }

        # Keep the temporary roster fresh after the layout and motion probes.
        Write-ChatObject "$MailboxRoot/roster.json" $roster
        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        Arm ($bounds.Width/2) ($bounds.Height-1)
        $band=Inner $shelf 'band'
        Check (!$band.IsHitTestVisible -and (Inner $band 'index') -eq -1) 'Shelf glow interfered before selection'
        Capture 'handle.png'
        if($NativeHitTest) {
            $probe=[Drawing.Point]::new($shelf.Area.Left+[int]($shelf.Area.Width/2),$shelf.Area.Bottom-[int](64*$shelf.Scale))
            $underShelf=[AirDropHit]::WindowFromPoint($probe)
            $trigger=[Drawing.Point]::new(($bounds.Left+$bounds.Width/2),($bounds.Bottom-1))
            Check ([AirDropHit]::WindowFromPoint($trigger) -eq (Inner $shelf 'handle')) 'Bottom activation handle behind taskbar'
        }
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $data
        Check $shelf.Expanded 'Did not expand on file enter'
        Pump 320
        $oldTiles=Inner $shelf 'tiles'
        $oldTile=$oldTiles | Where-Object {$_.Tag.Seat.Name -ceq 'Олег'}
        Check ((Gesture $oldTile ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'No recipient before shelf exit'
        Pump 260
        Check ((Inner $shelf 'selected') -eq $oldTile -and (Inner $band 'index') -eq $oldTiles.IndexOf($oldTile)) 'Lost recipient before shelf exit'
        Arm ($bounds.Width/2) ($bounds.Height-$shelf.Area.Height-2)
        Check (!$shelf.Expanded) 'Panel stayed expanded after exiting'
        Check (!$window.IsVisible -and !(Inner $shelf 'selected') -and (Inner $band 'index') -eq -1) 'Shelf input or selection survived exit'
        Pump 60
        if($NativeHitTest) {
            # A desktop notification or a change of foreground app can replace the
            # original HWND while the test runs. Check the actual AirDrop windows.
            $after=[AirDropHit]::WindowFromPoint($probe)
            $overlay=Inner (Inner $shelf 'retreat') 'overlay'
            $animation=if($overlay){[Windows.Interop.WindowInteropHelper]::new($overlay).Handle}else{[IntPtr]::Zero}
            $background=if(Inner $shelf 'backdrop'){Inner (Inner $shelf 'backdrop') 'hwnd'}else{[IntPtr]::Zero}
            Check ($after -ne [IntPtr]::Zero -and $after -ne $animation -and $after -ne $background -and
                $after -ne (Inner $shelf 'handle')) "Shelf reverse intercepted the desktop (before=$underShelf after=$after animation=$animation backdrop=$background)"
            if($after -ne $underShelf){"Desktop under test changed HWND $underShelf -> $after while picker was open"}
        }
        # Re-arm before the passive exit visual finishes. No old recipient may follow the new shelf.
        Arm ($bounds.Width/2) ($bounds.Height-1)
        Check ($window.IsVisible -and !$shelf.Expanded -and !(Inner $shelf 'selected') -and (Inner $band 'index') -eq -1) 'Rearmed shelf retained the old selection'
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $data ([Windows.Point]::new(0,0))
        Pump
        Check ($window.IsVisible -and $shelf.Expanded -and !(Inner $shelf 'selected') -and (Inner $band 'index') -eq -1) 'Old exit changed the reopened shelf'
        Arm ($bounds.Width/2) ($bounds.Height-41)
        Check ($window.IsVisible -and $shelf.Expanded) 'Expanded shelf closed while dragging onto the tiles'
        $tiles=Inner $shelf 'tiles'
        $tile=($tiles|Where-Object {$_.Tag.Seat.Name -ceq 'Олег'})
        Check ($shelf.Expanded -and $tiles.Count -eq 5 -and $tile) 'Bottom picker missing colleague'
        Check ((Gesture $tiles[2] ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Middle tile not hittable'
        Check ((Inner $band 'index') -eq 2) 'Light missed center peer'
        $triggerAt=[Windows.Point]::new($window.Content.ActualWidth/2,($window.Content.ActualHeight-1/$shelf.Scale))
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data $triggerAt) -eq 'Copy' -and
            (Inner $shelf 'selected') -eq $tiles[2]) 'Last pixel lost the center desk'
        Arm ($bounds.Width/2) ($bounds.Height-1)
        Check ($shelf.Expanded -and (Inner $shelf 'selected') -eq $tiles[2]) 'Repeated bottom activation restarted the picker'
        Capture 'shelf-active.png'
        if(![Windows.SystemParameters]::HighContrast){
            $sky=Inner $shelf 'backdrop'
            Check ($sky.IsVisible -and !$sky.IsHitTestVisible -and !(Inner $sky 'layer').IsActive) 'Bottom glow missing or interactive'
            Check ([math]::Abs($sky.ActualWidth*$shelf.Scale-$bounds.Width) -le 2) 'Bottom glow does not span the exposed edge'
            if($NativeHitTest -and $shelf.Area.Left-$bounds.Left -gt 24) {
                $wing=[Drawing.Point]::new(($shelf.Area.Left-20),($bounds.Bottom-4))
                $under=[AirDropHit]::WindowFromPoint($wing)
                Check ($under -ne (Inner $shelf 'handle') -and $under -ne (Inner $sky 'hwnd')) 'Shelf wings intercepted desktop'
            }
        }
        if($NativeHitTest) {
            $area=$shelf.Area
            $handle=Inner $shelf 'handle'
            $mid=$area.Left+[int]($area.Width/2)
            $center=[Drawing.Point]::new($mid,$area.Bottom-[int](64*$shelf.Scale))
            $above=[Drawing.Point]::new($mid,$area.Bottom-[int](175*$shelf.Scale))
            Check ([AirDropHit]::WindowFromPoint($center) -eq $handle) 'Lens lost input on the selected avatar'
            Check ([AirDropHit]::WindowFromPoint($above) -ne $handle) 'Hidden tab above the lens intercepted the desktop'
        }
        Check ((Clock-Running $band) -eq $motion) 'Shelf animation ignored motion preferences'
        # Interrupt the highlight's return to rest with a different recipient.
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragLeaveEvent) $data
        Check (!(Inner $shelf 'selected') -and (Inner $band 'index') -eq -1) 'Shelf leave retained the middle tile'
        Pump 60
        Check ((Gesture $tile ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Bottom tile not hittable'
        Check ((Inner $band 'index') -eq $tiles.IndexOf($tile)) 'Light did not follow selection'
        Pump 260
        Check ((Inner $shelf 'selected') -eq $tile -and (Inner $band 'index') -eq $tiles.IndexOf($tile) -and
            (Clock-Running $band) -eq $motion) 'Old highlight reverse interrupted the new selection'
        Check ($null -eq (Inner $shelf 'wave')) 'Shelf tile hover created a side wave'
        Capture 'expanded.png'
        $confirm=Join-Path $MailboxRoot 'airdrop-confirm'
        [IO.File]::WriteAllText($confirm,'')
        Check ($tile.Tag.TransferStatus -ceq 'ready') 'Shelf confirmation needs a ready peer'
        Check ((Gesture $tile ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'Copy') 'Drop rejected'
        Check (!$band.IsVisible -and (Inner $band 'index') -eq -1 -and !(Clock-Running $band)) 'Shelf light remained after dropping'
        $prompt=Wait-EdgePrompt 'Олег' 'A0000003'
        Capture 'drop-ask.png' (Inner $prompt 'window').Content
        Check (!(Inner $shelf 'backdrop').IsVisible) 'Shelf light still visible after reverse animation'
        Cancel-EdgePrompt $prompt
        Check (!(Field deskDrop) -and !(Field dragRoster) -and !$shelf.Expanded -and !(Inner $shelf 'selected')) 'Cancel retained drop state'
        [IO.File]::Delete($confirm)

        # Slide along the outermost pixel. The old drop area overlaps the next
        # corner, so a stale selection would otherwise send to the wrong person.
        $window=Inner $side 'window'
        $lastX=$bounds.Width-1
        $scale=$type.GetMethod('EdgeScale',[Reflection.BindingFlags]'Static,NonPublic').Invoke($null,@($bounds.Location))
        $reach=[int][math]::Floor(94*$scale)
        foreach($y in @($reach,($reach-1),$reach,0)) {
            Arm $lastX $y
            $expected=if($y -lt $reach){'Нестор'}else{'Саша'}
            Check ($window.IsVisible -and (Inner $side 'target').Seat.Name -ceq $expected) "Wrong desk at y=$y"
            $cursor=$window.Content.PointFromScreen([Windows.Point]::new($bounds.Right-1,$bounds.Top+$y))
            Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data $cursor) -eq 'Copy') 'Lost corner while sliding'
            if($y -eq $reach) {
                $overlap=$window.Content.PointFromScreen([Windows.Point]::new($bounds.Right-1,$bounds.Top+$y-1))
                Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data $overlap) -eq 'None') 'Applied old side over new diagonal before timer tick'
            }
        }
        $wave=Get-VisibleWave $side
        Check ((Inner $wave 'diagonal') -and $side.Area.Top -eq $bounds.Top -and $side.Area.Right -eq $bounds.Right) 'Corner not anchored'
        Capture 'diagonal.png' $wave
        Arm ($lastX-20) 0
        $cursor=$window.Content.PointFromScreen([Windows.Point]::new($bounds.Right-21,$bounds.Top))
        Check ((Inner $side 'target').TransferStatus -ceq 'unknown') 'Expected a legacy diagonal peer'
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data $cursor) -eq 'Copy') 'Diagonal rejected'
        $prompt=Wait-EdgePrompt 'Нестор' 'A0000002'
        Pump 260
        Check (!$wave.IsVisible) 'Diagonal wave remained under the prompt'
        Cancel-EdgePrompt $prompt

        # Fast is the default only for a trusted, ready recipient.
        Check ((Field edgeRoster).Neighbor(-1,0).TransferStatus -ceq 'ready') 'Expected a ready left neighbor'
        Drop-LeftEdge
        $prompt=Wait-EdgePrompt 'Влад' 'ABCD1234' $true
        $dialog=Inner $prompt 'window'
        Check ($dialog.ActualWidth -le 300 -and $dialog.ActualHeight -le 64) 'Edge prompt too large'
        Capture 'drop-fast.png' $dialog.Content
        for($i=0;$i -lt 40 -and (Inner $prompt 'seconds') -eq 5;$i++){Pump 50}
        Check ((Inner $prompt 'seconds') -eq 4 -and (Inner $prompt 'timer').IsEnabled -and !(Inner $prompt 'drop').Sending) 'Fast countdown did not tick safely'
        for($i=0;$i -lt 90 -and (Inner $prompt 'seconds') -gt 1;$i++){Pump 50}
        Check ((Inner $prompt 'notice').Text -ceq '1 с') 'Missing final second to cancel'
        Cancel-EdgePrompt $prompt
        Pump 1150
        Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Last-second cancellation queued a transfer'

        # Change the trusted binding behind the open prompt, before the next UI roster refresh.
        [IO.File]::WriteAllText($confirm,'')
        Drop-LeftEdge
        $prompt=Wait-EdgePrompt 'Влад' 'ABCD1234'
        $drop=Inner $prompt 'drop'
        Check ($drop.To.Pin -ceq $peers[0].fingerprint) 'Prompt did not capture the original pin'
        $peers[0].fingerprint='E'*64
        Write-ChatObject "$MailboxRoot/trusted/ABCD1234.json" $peers[0]
        Write-ChatObject "$MailboxRoot/roster.json" $roster
        Click (Inner $prompt 'send')
        Pump 80
        for($i=0;$i -lt 100 -and $drop.Sending;$i++){Pump 50}
        Check (!$drop.Sending -and !(Field composerWindow) -and !(Get-ChildItem "$MailboxRoot/outbox")) 'Stale pin queued a transfer or opened chat'
        Check ((Field edgePrompt) -eq $prompt -and !(Inner $prompt 'send').IsVisible -and !(Inner $prompt 'timer').IsEnabled) 'Stale pin left send available'
        Cancel-EdgePrompt $prompt

        # A fresh drop may queue exactly one local envelope pinned to the new identity.
        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        Drop-LeftEdge
        $prompt=Wait-EdgePrompt 'Влад' 'ABCD1234'
        $dialog=Inner $prompt 'window'
        Check ((Inner $prompt 'drop').To.Pin -ceq $peers[0].fingerprint) 'Fresh prompt retained the old pin'
        Click (Inner $prompt 'send')
        for($i=0;$i -lt 100 -and (Field edgePrompt);$i++){Pump 50}
        Pump 100
        Check ($null -eq (Field edgePrompt) -and !$dialog.IsVisible -and $null -eq (Field composerWindow)) 'Successful edge send retained the prompt or opened chat'
        $queued=@(Get-ChildItem "$MailboxRoot/outbox" -File)
        Check ($queued.Count -eq 1) 'Expected exactly one local edge envelope'
        $msg=Read-ChatObject $queued[0].FullName
        Check (($msg.recipient_ids -join ',') -ceq 'ABCD1234' -and !$msg.text -and $msg.sources.Count -eq 2 -and
            $msg.sources.Path -contains $file -and $msg.sources.Path -contains $folder) 'Wrong edge recipient or attachments'
        $record=Read-ChatObject "$MailboxRoot/deliveries/$($msg.id).json"
        Check ($record.targets.Count -eq 1 -and $record.targets[0].id -ceq 'ABCD1234' -and
            $record.targets[0].pin -ceq $peers[0].fingerprint) 'Edge delivery missing the current recipient pin'
        # Observe a complete, unattended countdown in the isolated mailbox.
        [IO.File]::Delete($confirm)
        Write-ChatObject "$MailboxRoot/roster.json" $roster
        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        $elapsed=[Diagnostics.Stopwatch]::StartNew()
        Drop-LeftEdge
        for($i=0;$i -lt 50 -and !(Field edgePrompt);$i++){Pump 50}
        Check ((Field edgePrompt) -and !(Field composerWindow)) 'Did not present countdown'
        Pump 4300
        Check ((Field edgePrompt) -and @(Get-ChildItem "$MailboxRoot/outbox" -File).Count -eq 1) 'Sent before countdown ended'
        for($i=0;$i -lt 120 -and (Field edgePrompt);$i++){Pump 50}
        Check ($elapsed.ElapsedMilliseconds -ge 5000 -and $elapsed.ElapsedMilliseconds -lt 9000 -and !(Field edgePrompt) -and !(Field composerWindow) -and
            @(Get-ChildItem "$MailboxRoot/outbox" -File).Count -eq 2) 'Did not automatically queue exactly one transfer'
        "PASS edge roster, bottom panel, diagonal, standalone prompt, cancel, stale peer, direct send, automatic send after $($elapsed.ElapsedMilliseconds) ms without chat"
        return
    }
    RunUI BuildComposer
    $type.GetField('threadLoading',$flags).SetValue($app,$true)
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    $window=Field composerWindow
    $window.ShowActivated=$false
    $window.ShowInTaskbar=$false
    $window.Show()
    [Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new($window.Dispatcher))
    RunUI ApplyComposerRoster @($app.Call('composer-roster'))
    RunUI SetOfficeView @($true)
    Pump
    ((Field mapDesks)|Where-Object Name -eq 'Дімасік').Button.IsChecked=$true
    (Field composerText).Text='draft for someone else'
    Pump 800
    $draft=RunUI ComposerSnapshot @('')
    $null=$app.Call('composer-save',$draft)
    $hash=(Get-FileHash "$MailboxRoot/composer-draft.json").Hash
    Capture 'map.png'
    foreach($name in 'Олексій','Табло','Нестор'){
        Check ((Drop-On $name) -eq 'None') "Invalid target accepted $name"
    }
    Check (!(Field deskDrop)) 'Unexpected preview'
    Check ((Drop-On 'Микола') -eq 'Copy') 'Trusted offline peer should offer queue consent'
    Pump
    Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Offline peer auto-queued'
    Click (Field deskCancel)
    Pump
    Check ((Drop-On 'Влад') -eq 'Copy') 'Drop not accepted'
    Capture 'preview.png'
    Check ((Field deskDrop).Files.Count -eq 2 -and (Field deskConfirm).IsEnabled) ("Missing file confirmation: "+(Field deskSubtitle).Text+" - "+(Field composerStatus).Text)
    Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Sent before confirmation'
    Click (Field deskCancel)
    Check ($draft -ceq (RunUI ComposerSnapshot @(''))) 'Cancel modified draft'
    $window.Width=520
    Pump
    RunUI PrepareDeskDrop @($null,([string[]]@($file)))
    Pump
    Check (!(Field deskConfirm).IsEnabled) 'File picker reused previous selection'
    ((Field mapDesks)|Where-Object Name -eq 'Влад').Button.IsChecked=$true
    Capture 'narrow.png'
    Check ((Field deskConfirm).IsEnabled) 'Desk selection missing'
    $peers[0].online=$false
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    Click (Field deskConfirm)
    Pump 650
    Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Offline desk sent'
    Check ($hash -eq (Get-FileHash "$MailboxRoot/composer-draft.json").Hash) 'Rejected drop changed draft'
    Check (Field deskDrop) 'Failed preview was discarded'
    Click (Field deskCancel)
    Pump
    $peers[0].online=$true
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    RunUI ApplyComposerRoster @($app.Call('composer-roster'))
    Pump
    Check ((Drop-On 'Влад') -eq 'Copy') 'Desk unavailable after reconnect'
    Pump
    $peers[0].fingerprint='E'*64
    Write-ChatObject "$MailboxRoot\trusted\ABCD1234.json" $peers[0]
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    RunUI ApplyComposerRoster @($app.Call('composer-roster'))
    Check (!(Field deskConfirm).IsEnabled) 'Stale fingerprint still selectable'
    Click (Field deskCancel)
    Pump
    Check ((Drop-On 'Влад') -eq 'Copy') 'Narrow drop failed'
    Pump
    Click (Field deskConfirm)
    Click (Field deskConfirm)
    for($n=0;$n -lt 30 -and !(Field deskDelivery);$n++){Pump 100}
    $id=Field deskDelivery
    Check ($id -and @(Get-ChildItem "$MailboxRoot/outbox").Count -eq 1) ("Not exactly one envelope: "+(Field composerStatus).Text)
    $msg=Read-ChatObject "$MailboxRoot/outbox/$id.json"
    Check ($msg.sources.Count -eq 2 -and !$msg.text -and ($msg.recipient_ids -join ',') -ceq 'ABCD1234') 'Wrong files, text or recipient'
    Check ($draft -ceq (RunUI ComposerSnapshot @(''))) 'Sent drop modified editor'
    Check ($hash -eq (Get-FileHash "$MailboxRoot/composer-draft.json").Hash) 'Sent drop modified stored draft'
    $record=Read-ChatObject "$MailboxRoot/deliveries/$id.json"
    Check ($record.targets[0].pin -ceq $peers[0].fingerprint) 'Delivery missing pin'
    $task=RunUI PollDeskDelivery
    Pump
    Check ($task.IsCompleted -and !(Field deskNotice).Contains('доставлено')) 'Premature delivery'
    $record.targets[0].state='delivered'
    Write-ChatObject "$MailboxRoot/deliveries/$id.json" $record
    $task=RunUI PollDeskDelivery
    Pump
    Check ($task.IsCompleted -and (Field deskNotice).Contains('доставлено') -and !(Field deskDelivery)) 'Delivery not updated'
    'PASS isolated WPF drop, target validation, cancel, one queued FILE2 envelope, file + directory, draft preserved'
} finally {
    $type.GetField('composerExit',$flags).SetValue($app,$true)
    if($window){$window.Close()}
    if($ps){$ps.Dispose()}
    $backend.Dispose()
    $path=[IO.Path]::GetFullPath($fixture)
    if([IO.Path]::GetDirectoryName($path) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
       [IO.Path]::GetFileName($path) -match '^desk-drop-[0-9a-f-]{36}$' -and [IO.Directory]::Exists($path)){[IO.Directory]::Delete($path,$true)}
}
