#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestExe,[string]$ScreenshotDirectory,[switch]$Edges)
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
function Capture($name) {
    Pump
    if (!$ScreenshotDirectory) {return}
    [void][IO.Directory]::CreateDirectory($ScreenshotDirectory)
    $surface=$window.Content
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
        function Arm([int]$x,[int]$y) {
            $type.GetField('dragRoster',$flags).SetValue($app,(Field edgeRoster))
            RunUI PlaceDropEdges @($bounds,[Drawing.Point]::new($bounds.X+$x,$bounds.Y+$y))
        }
        function Gesture($node,$eventId,$payload) {
            $point=[Windows.Point]::new($node.ActualWidth/2,$node.ActualHeight/2)
            $args1=[Windows.DragEventArgs].GetConstructors($flags)[0].Invoke(@($payload,[Windows.DragDropKeyStates]::LeftMouseButton,[Windows.DragDropEffects]::Copy,$node.PSObject.BaseObject,$point))
            $args1.RoutedEvent=$eventId
            $node.RaiseEvent($args1)
            $args1.Effects
        }
        Add-Type -AssemblyName System.Windows.Forms
        $bounds=[Windows.Forms.Screen]::PrimaryScreen.Bounds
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
        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        Arm 1 ($bounds.Height/2)
        $side=Field edgeSide
        $window=Inner $side 'window'
        Pump
        Check (!$window.IsActive -and $window.IsVisible) 'Drop surface took focus'
        $text=[Windows.DataObject]::new([Windows.DataFormats]::Text,'x')
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $text) -eq 'None' -and !$side.Expanded) 'Accepted text'
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy' -and $side.Expanded) 'Side expansion'
        Capture 'neighbor.png'
        # The surface keeps its layout during a drag, but the binding can change underneath it.
        $changed=$app.Call('edge-roster')
        ($changed.map_seats | Where-Object id -eq 'ABCD1234').fingerprint='E'*64
        RunUI CacheEdgeRoster @($changed)
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'None') 'Changed peer acknowledged to Explorer'
        Check (!$window.IsVisible -and !$side.Expanded -and !(Inner $side 'selected') -and !(Field dragRoster)) 'Stale drop retained hover'
        RunUI CacheEdgeRoster @($app.Call('edge-roster'))
        Arm 1 ($bounds.Height/2)
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Side failed to rearm'
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragLeaveEvent) $data
        Check (!(Inner $side 'selected')) 'Drag leave retained recipient'
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'None') 'Side accepted drop after leave'
        Arm 1 ($bounds.Height/2)
        $invalid=[Windows.DataObject]::new()
        $invalid.SetData([Windows.DataFormats]::FileDrop,[string[]]@($file,'  '))
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $invalid
        Check ((Gesture $window.Content ([Windows.DragDrop]::PreviewDropEvent) $invalid) -eq 'None') 'Accepted blank file path'
        Pump 100
        Check (!(Field composerWindow) -and !(Field deskDrop) -and !(Field dragRoster) -and !$window.IsVisible) 'Rejected drop retained UI'
        Arm ($bounds.Width/2) 1
        $shelf=Field edgeShelf
        $window=Inner $shelf 'window'
        Capture 'handle.png'
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $data
        Check $shelf.Expanded 'Did not expand on file enter'
        Arm ($bounds.Width/2) 170
        Check (!$shelf.Expanded) 'Panel stayed expanded after exiting'
        Arm ($bounds.Width/2) 1
        $null=Gesture $window.Content ([Windows.DragDrop]::PreviewDragEnterEvent) $data
        Pump
        $tiles=Inner $shelf 'tiles'
        $tile=($tiles|Where-Object {$_.Tag.Seat.Name -ceq 'Олег'})
        Check ($shelf.Expanded -and $tiles.Count -eq 5 -and $tile) 'Top picker missing colleague'
        Check ((Gesture $tile ([Windows.DragDrop]::PreviewDragOverEvent) $data) -eq 'Copy') 'Top tile not hittable'
        Capture 'expanded.png'
        Check ((Gesture $tile ([Windows.DragDrop]::PreviewDropEvent) $data) -eq 'Copy') 'Drop rejected'
        Pump 1500
        $window=Field composerWindow
        Pump
        Check ($window.IsVisible -and (Field showingMap) -and (Field deskDrop).To.Name -ceq 'Олег') 'Cold drop did not reach confirmation'
        Check ((Field deskConfirm).IsEnabled -and (Field deskDrop).Files.Count -eq 2) 'No files on edge drop'
        Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Edge transfer skipped confirmation'
        Click (Field deskCancel)
        Check (!(Field deskDrop) -and !(Field dragRoster) -and !$shelf.Expanded -and !(Inner $shelf 'selected')) 'Cancel retained drop state'
        Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Cancelled transfer queued a file'
        'PASS cold edge roster, changed peer, drag leave, invalid paths, top panel, drop preview, cancel, no automatic sending'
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
