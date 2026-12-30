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
    $b.Render($surface)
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
        $roster.agents+=@(
            @{id='A0000001';name='Sasha';fingerprint=('F'*64);online=$true;trusted=$true}
            @{id='A0000002';name='Nestor';fingerprint=('1'*64);online=$true;trusted=$true}
            @{id='A0000003';name='Oleg';fingerprint=('2'*64);online=$true;trusted=$true})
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
        $moved=$app.Call('edge-roster')
        $moved['self_id']='A0000002'
        RunUI CacheEdgeRoster @($moved)
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'None') 'Drop accepted after local desk changed'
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
        Check (!$wave.IsVisible) 'Stale peer drop retained the wave'
        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        Arm 0 ($bounds.Height/2)
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Side failed to rearm'
        $wave=Get-VisibleWave $side
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragLeaveEvent) $data
        Check (!(Inner $side 'selected')) 'Drag leave retained recipient'
        Check (!$wave.IsVisible -and !(Clock-Running $wave)) 'Drag leave retained the wave or clock'
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'None') 'Side accepted drop after leave'
        Arm 0 ($bounds.Height/2)
        $invalid=[Windows.DataObject]::new()
        $invalid.SetData([Windows.DataFormats]::FileDrop,[string[]]@($file,'  '))
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $invalid
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $invalid) -eq 'None') 'Accepted blank file path'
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
        Pump 100
        Check (!(Field composerWindow) -and !(Field deskDrop) -and !(Field dragRoster) -and !$window.IsVisible) 'Rejected drop retained UI'
        Arm ($bounds.Width/2) 0
        $shelf=Field edgeShelf
        $window=Inner $shelf 'window'
        Check ($window.IsVisible -and !$shelf.Expanded) 'Topmost pixel did not arm the shelf'
        Check ($null -eq (Inner $shelf 'wave')) 'Shelf created a side wave'
        Arm ($bounds.Width/2) 1
        Check (!$window.IsVisible -and !$shelf.Expanded) 'Unexpanded shelf stayed armed off the edge'
        Arm ($bounds.Width/2) 0
        $band=Inner $shelf 'band'
        Check (!$band.IsHitTestVisible -and (Inner $band 'index') -eq -1) 'Shelf glow interfered before selection'
        Capture 'handle.png'
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $data
        Check $shelf.Expanded 'Did not expand on file enter'
        Arm ($bounds.Width/2) ($shelf.Area.Height+1)
        Check (!$shelf.Expanded) 'Panel stayed expanded after exiting'
        Arm ($bounds.Width/2) 0
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $data
        Pump
        Arm ($bounds.Width/2) 40
        Check ($window.IsVisible -and $shelf.Expanded) 'Expanded shelf closed while dragging onto the tiles'
        $tiles=Inner $shelf 'tiles'
        $tile=($tiles|Where-Object {$_.Tag.Seat.Name -ceq 'Олег'})
        Check ($shelf.Expanded -and $tiles.Count -eq 5 -and $tile) 'Top picker missing colleague'
        Check ((Gesture $tiles[2] ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Middle tile not hittable'
        Check ((Inner $band 'index') -eq 2) 'Light missed center peer'
        Capture 'shelf-active.png'
        Check ((Clock-Running $band) -eq $motion) 'Shelf animation ignored motion preferences'
        Check ((Gesture $tile ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Top tile not hittable'
        Check ((Inner $band 'index') -eq $tiles.IndexOf($tile)) 'Light did not follow selection'
        Check ($null -eq (Inner $shelf 'wave')) 'Shelf tile hover created a side wave'
        Capture 'expanded.png'
        Check ((Gesture $tile ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'Copy') 'Drop rejected'
        Check (!$band.IsVisible -and (Inner $band 'index') -eq -1 -and !(Clock-Running $band)) 'Shelf light remained after dropping'
        Pump 1500
        $window=Field composerWindow
        Pump
        Check ($window.IsVisible -and (Field showingMap) -and (Field deskDrop).To.Name -ceq 'Олег') 'Cold drop did not reach confirmation'
        Check ((Field deskConfirm).IsEnabled -and (Field deskDrop).Files.Count -eq 2) 'No files on edge drop'
        Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Edge transfer skipped confirmation'
        Click (Field deskCancel)
        Check (!(Field deskDrop) -and !(Field dragRoster) -and !$shelf.Expanded -and !(Inner $shelf 'selected')) 'Cancel retained drop state'
        Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Cancelled transfer queued a file'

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
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data $cursor) -eq 'Copy') 'Diagonal rejected'
        Pump 1100
        $window=Field composerWindow
        Check (!$wave.IsVisible -and (Field deskDrop).To.Name -ceq 'Нестор') 'Wrong diagonal confirmation'
        Click (Field deskCancel)
        Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Cancelled diagonal queued a transfer'
        'PASS edge roster, changed peer, drag leave, invalid paths, top panel, diagonal confirmation, cancel, no automatic sending'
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
