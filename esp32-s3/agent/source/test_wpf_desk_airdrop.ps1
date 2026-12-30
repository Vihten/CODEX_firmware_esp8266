#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestExe)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('desk-airdrop-'+[guid]::NewGuid())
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
function Drop-On($name) {
    $button=((Field mapDesks)|Where-Object Name -eq $name).Button
    $point=[Windows.Point]::new($button.ActualWidth/2,$button.ActualHeight/2)
    $ctor=[Windows.DragEventArgs].GetConstructors($flags)[0]
    $hover=$ctor.Invoke(@($data,[Windows.DragDropKeyStates]::None,[Windows.DragDropEffects]::Copy,$button,$point))
    $hover.RoutedEvent=[Windows.DragDrop]::PreviewDragOverEvent
    $button.RaiseEvent($hover)
    if ($hover.Effects -eq 'Copy') {
        Check ((Field deskCue).Parent -eq ((Field mapDesks)|Where-Object Name -ceq $name).Avatar.Root) 'Hover cue on wrong desk'
    }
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
        @{id='ABCD1234';name='Vlad';transfer_status='ready';fingerprint=('A'*64);online=$true;trusted=$true}
        @{id='1234ABCD';name='Mykola';fingerprint=('B'*64);online=$false;trusted=$true}
        @{id='1234AAAA';name='Dima';transfer_status='blocked';fingerprint=('D'*64);online=$true;trusted=$true})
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
    RunUI BuildComposer
    $type.GetField('threadLoading',$flags).SetValue($app,$true)
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    $window=Field composerWindow
    $window.ShowActivated=$false
    $window.ShowInTaskbar=$false
    $window.WindowStartupLocation="Manual"
    $window.Left=-30000
    $window.Top=-30000
    $window.Show()
    [Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new($window.Dispatcher))
    RunUI ApplyComposerRoster @($app.Call('composer-roster'))
    RunUI SetOfficeView @($true)
    Pump
    function Seat($name) { ((Field mapDesks) | Where-Object Name -ceq $name) }
    function RefreshRoster {
        Write-ChatObject "$MailboxRoot\roster.json" $roster
        RunUI ApplyComposerRoster @($app.Call('composer-roster'))
    }
    function AwaitPreview {
        for($i=0;$i -lt 40 -and !(Field deskDrop).Files;$i++){Pump 60}
        Check ((Field deskDrop).Files.Count -gt 0) ("Missing files "+(Field composerStatus).Text)
    }
    function AwaitSend {
        for($i=0;$i -lt 50 -and (Field deskPublishing);$i++){Pump 60}
        Check (!(Field deskPublishing)) 'Desk queue did not settle'
    }
    (Field composerText).Text='Separate draft'
    Pump 600
    $draft=RunUI ComposerSnapshot @('')
    $ready=Seat 'Влад'
    $offline=Seat 'Микола'
    $blocked=Seat 'Дімасік'
    $r=Field edgeRoster
    Check ($r.Neighbor(-1,0).Seat.Id -eq 'ABCD1234' -and !$r.Neighbor(-1,-1)) 'Bad physical neighbor'
    $type.GetField('dragRoster',$flags).SetValue($app,$r)
    RunUI PlaceDropEdges @([Drawing.Rectangle]::new(-30000,-30000,1200,900),[Drawing.Point]::new(-30000,-29990))
    Check (!(Field edgeSide)) 'Missing diagonal switched to the horizontal peer'
    # Simulate the outermost pixel on a single-peer edge. No real shell or cursor.
    RunUI PlaceDropEdges @([Drawing.Rectangle]::new(-30000,-30000,1200,900),[Drawing.Point]::new(-30000,-29550))
    $side=Field edgeSide
    $edgeRoot=$side.GetType().GetField('root',$flags).GetValue($side)
    $edgePoint=[Windows.Point]::new(0,$edgeRoot.ActualHeight/2)
    foreach($routed in @([Windows.DragDrop]::PreviewDragOverEvent,[Windows.DragDrop]::PreviewDropEvent)) {
        $gesture=[Windows.DragEventArgs].GetConstructors($flags)[0].Invoke(@($data,[Windows.DragDropKeyStates]::LeftMouseButton,[Windows.DragDropEffects]::Copy,$edgeRoot,$edgePoint))
        $gesture.RoutedEvent=$routed
        $edgeRoot.RaiseEvent($gesture)
        Check ($gesture.Effects -eq 'Copy') "Single peer rejected screen boundary ($routed)"
    }
    RunUI HideDropEdges
    Pump 100
    Check ((Drop-On $blocked.Name) -eq 'None') 'Blocked peer accepted'
    [IO.File]::WriteAllText("$MailboxRoot/airdrop-confirm",'')
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Ready peer rejected'
    AwaitPreview
    Check (!(Field deskGrace).IsEnabled -and (Field deskConfirm).IsEnabled) 'Manual selection must disable automatic send'
    $offline.Button.IsChecked=$true
    Check ((Field deskDrop).Targets.Count -eq 2 -and !(Field deskConfirm).IsEnabled) 'Offline recipient missing or already authorized'
    $offline.Button.IsChecked=$false
    Check ((Field deskDrop).Targets.Count -eq 1 -and (Field deskConfirm).IsEnabled) 'Group removal failed'
    $peers[0].online=$false
    Write-ChatObject "$MailboxRoot\roster.json" $roster
    Click (Field deskConfirm)
    AwaitSend
    Check ((Field deskDrop).Files.Count -eq 2 -and (Field deskDrop).Error -and !(Get-ChildItem "$MailboxRoot/outbox")) 'Publication failure lost files or wrote envelope'
    $peers[0].online=$true
    RefreshRoster
    $offline.Button.IsChecked=$true
    RunUI SendDeskDrop
    AwaitSend
    Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Skipped offline consent'
    (Field deskOffline).IsChecked=$true
    Click (Field deskOffline)
    Check ((Field deskConfirm).IsEnabled -and ((Field deskOffline).Tag.Id -join ',') -ceq '1234ABCD') 'Offline consent failed'
    # The bridge sees the presence change before the map refreshes.
    $peers[0].online=$false
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    Click (Field deskConfirm)
    AwaitSend
    Check ((Field deskDrop).Error -and !(Get-ChildItem "$MailboxRoot/outbox")) 'Newly offline peer inherited group consent'
    RefreshRoster
    Check (!(Field deskOffline).IsChecked -and !(Field deskConfirm).IsEnabled) 'Consent silently extended to a second offline peer'
    $peers[0].online=$true
    RefreshRoster
    (Field deskOffline).IsChecked=$true
    Click (Field deskOffline)
    Click (Field deskConfirm)
    AwaitSend
    $id=Field deskDelivery
    Check ($id -and !(Field deskDrop)) ("Queue failed "+(Field deskSummary).Text)
    $out=Read-ChatObject "$MailboxRoot/outbox/$id.json"
    Check (($out.recipient_ids -join ',') -ceq 'ABCD1234,1234ABCD' -and $out.sources.Count -eq 2) 'Group envelope mismatch'
    Check ((Field showingMap) -and $draft -ceq (RunUI ComposerSnapshot @(''))) 'Group send changed chat draft or navigated'
    [IO.File]::Delete("$MailboxRoot/airdrop-confirm")
    # Model an active window without moving foreground focus or touching the OS clipboard.
    $key=[Windows.Window].GetField('IsActivePropertyKey','Static,NonPublic').GetValue($null)
    $window.SetValue($key,$true)
    RunUI PasteDeskAttachment @($data)
    AwaitPreview
    Check (!(Field deskDrop).To -and !(Field deskGrace).IsEnabled) 'Clipboard inherited a recipient'
    RunUI CancelDeskDrop
    $image=[Windows.Media.Imaging.BitmapSource]::Create(1,1,96,96,[Windows.Media.PixelFormats]::Bgra32,$null,[byte[]]@(1,2,3,255),4)
    $clip=[Windows.DataObject]::new([Windows.DataFormats]::Bitmap,$image)
    RunUI PasteDeskAttachment @($clip)
    AwaitPreview
    Check ((Field deskDrop).Files[0].Path -like "$MailboxRoot\clipboard-images\*.png") 'Image paste missing PNG'
    RunUI CancelDeskDrop
    Check ($draft -ceq (RunUI ComposerSnapshot @(''))) 'Paste changed chat draft'
    Check ((Drop-On $offline.Name) -eq 'Copy') 'Offline preview unavailable'
    AwaitPreview
    Check (!(Field deskGrace).IsEnabled -and !(Field deskConfirm).IsEnabled) 'Offline quick send enabled'
    RunUI CancelDeskDrop
    $peers[0].transfer_status='unknown'
    RefreshRoster
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Legacy peer not selectable'
    AwaitPreview
    Check (!(Field deskGrace).IsEnabled -and (Field deskConfirm).IsEnabled) 'Legacy peer skipped confirmation'
    RunUI CancelDeskDrop
    $peers[0].transfer_status='ready'
    RefreshRoster
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Fast preview unavailable'
    AwaitPreview
    Check ((Field deskGrace).IsEnabled -and @(Get-ChildItem "$MailboxRoot/outbox").Count -eq 1) 'No undo grace'
    RunUI CancelDeskDrop
    Check (!(Field deskGrace).IsEnabled -and !(Field deskDrop)) 'Cancel did not disarm timer'
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Group quick preview unavailable'
    AwaitPreview
    $offline.Button.IsChecked=$true
    Check (!(Field deskGrace).IsEnabled -and !(Field deskConfirm).IsEnabled) 'Group change did not cancel quick send'
    RunUI CancelDeskDrop
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Second fast preview unavailable'
    AwaitPreview
    $peers[0].fingerprint='E'*64
    Write-ChatObject "$MailboxRoot/trusted/ABCD1234.json" $peers[0]
    RefreshRoster
    Check (!(Field deskGrace).IsEnabled -and !(Field deskConfirm).IsEnabled) 'Changed pin left timer armed'
    RunUI CancelDeskDrop
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Ready rebind unavailable'
    AwaitPreview
    Pump 3500
    Check ((Field deskGrace).IsEnabled -and (Field deskSeconds) -ge 1 -and (Field deskSeconds) -le 2) 'Expected five-second undo period'
    for($n=0;$n -lt 200 -and (Field deskGrace).IsEnabled;$n++) {Pump 50}
    Check (!(Field deskGrace).IsEnabled) 'Countdown did not finish'
    AwaitSend
    Check (!(Field deskDrop) -and @(Get-ChildItem "$MailboxRoot/outbox").Count -eq 2) 'Expected one fast envelope'
    Check ((Field showingMap) -and $draft -ceq (RunUI ComposerSnapshot @(''))) 'Fast send changed chat draft or navigated'
    RunUI ResetComposerDraft
    $type.GetField('threadLoading',$flags).SetValue($app,$false)
    function CheckChat($peer) {
        AwaitSend
        $sent='sent-'+(Field deskDelivery)
        for($i=0;$i -lt 60 -and !(Field threadCards).ContainsKey($sent);$i++){Pump 60}
        Check (!(Field showingMap) -and $app.ConversationId -ceq $peer -and (Field threadPeer) -ceq $peer) "Did not navigate to $peer"
        Check ((Field threadCards).ContainsKey($sent)) ("Missing queued post $sent in $peer "+(Field threadError).Text)
        Check ((Field threadCards)[$sent].Tag.Outgoing) 'Wrong chat card'
        RunUI SetOfficeView @($true)
        Pump 200
    }
    RefreshRoster
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Fast chat preview unavailable'
    AwaitPreview
    Pump 3500
    Check ((Field deskGrace).IsEnabled -and (Field deskSeconds) -ge 1 -and (Field deskSeconds) -le 2) 'Expected five-second undo period'
    for($n=0;$n -lt 200 -and (Field deskGrace).IsEnabled;$n++) {Pump 50}
    Check (!(Field deskGrace).IsEnabled) 'Countdown did not finish'
    CheckChat 'ABCD1234'
    [IO.File]::WriteAllText("$MailboxRoot/airdrop-confirm",'')
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Group chat preview unavailable'
    AwaitPreview
    $offline.Button.IsChecked=$true
    (Field deskOffline).IsChecked=$true
    Click (Field deskOffline)
    Click (Field deskConfirm)
    CheckChat 'all'
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Direct chat preview unavailable'
    AwaitPreview
    Click (Field deskConfirm)
    CheckChat 'ABCD1234'
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Navigation race preview unavailable'
    AwaitPreview
    $previous=Field deskDelivery
    Click (Field deskConfirm)
    RunUI SetOfficeView @($false)
    RunUI SelectConversation @('1234ABCD')
    AwaitSend
    Check ($previous -ne (Field deskDelivery) -and $app.ConversationId -ceq '1234ABCD') 'Missing send or stole navigation from another chat'
    RunUI SetOfficeView @($true)
    Pump 200
    Check ((Drop-On $ready.Name) -eq 'Copy') 'Hidden window preview unavailable'
    AwaitPreview
    $previous=Field deskDelivery
    Click (Field deskConfirm)
    $window.Hide()
    AwaitSend
    Check ($previous -ne (Field deskDelivery) -and !$window.IsVisible -and (Field showingMap)) 'Missing send or hidden map was redirected'
    'PASS physical edge, offline consent, clipboard, draft, pin and grace guards, group and direct chat posts, navigation races'
} finally {
    $type.GetField('composerExit',$flags).SetValue($app,$true)
    if($window){$window.Close()}
    if($ps){$ps.Dispose()}
    $backend.Dispose()
    $path=[IO.Path]::GetFullPath($fixture)
    if([IO.Path]::GetDirectoryName($path) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
       [IO.Path]::GetFileName($path) -match '^desk-airdrop-[0-9a-f-]{36}$' -and [IO.Directory]::Exists($path)){[IO.Directory]::Delete($path,$true)}
}
