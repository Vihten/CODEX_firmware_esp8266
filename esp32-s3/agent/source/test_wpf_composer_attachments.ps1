#requires -Version 5.1
param([string]$TestExe)
$ErrorActionPreference='Stop'
if (!$TestExe) {
    $stage=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('composer-test-'+[guid]::NewGuid()))).FullName
    try {
        & (Join-Path $PSScriptRoot 'wpf/build.ps1') -OutputDirectory $stage
        $wrapper=[IO.File]::ReadAllText((Join-Path $stage 'agent_chat_ui.ps1'))
        $encoded=[regex]::Match($wrapper, '\$packedExe = ''([A-Za-z0-9+/=]+)''').Groups[1].Value
        if (!$encoded) {throw 'Missing packed WPF executable'}
        $exe=Join-Path $stage 'OfficeChat.exe'
        [IO.File]::WriteAllBytes($exe,[Convert]::FromBase64String($encoded))
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -TestExe $exe
        if ($LASTEXITCODE) {throw "Composer test failed ($LASTEXITCODE)"}
    } finally {
        [IO.Directory]::Delete($stage,$true)
    }
    return
}

Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$app.Root=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('composer-input-'+[guid]::NewGuid()))).FullName
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
function Field($name) {$type.GetField($name,$flags).GetValue($app)}
function Invoke-Composer($name,[object[]]$parameters=@()) {
    $type.GetMethod($name,$flags).Invoke($app,$parameters)
}
function Check($condition,$reason) {if (!$condition) {throw $reason}}
function Click-Composer($button) {
    Check $button.IsEnabled 'Attempted to click a disabled control'
    $button.GetType().GetMethod('OnClick',$flags).Invoke($button,@())
}
function Pump([scriptblock]$until) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{},'Background')
        if (& $until) {return}
        Start-Sleep -Milliseconds 10
    } while ($timer.Elapsed.TotalSeconds -lt 8)
    throw 'WPF dispatcher timed out'
}
$serializer=[Web.Script.Serialization.JavaScriptSerializer]::new()
function BridgeData($value) {$serializer.DeserializeObject(($value | ConvertTo-Json -Depth 8 -Compress))}
$backend=[Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
$backend.Open()
$type.GetField('backend',$flags).SetValue($app,$backend)
$script=[Management.Automation.PowerShell]::Create()
$script.Runspace=$backend
[void]$script.AddScript({
    function global:Invoke-WpfChatAction($Action,$Arguments) {
        if ($Action -eq 'composer-roster') {return $global:rosterResponse}
        if ($Action -eq 'composer-send') {
            $global:sentDraft=$Arguments[0]
            return '{"ok":true,"data":{"id":"11111111-1111-4111-8111-111111111111"}}'
        }
        '{"ok":true,"data":{}}'
    }
}).Invoke()
[Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new())
try {
    Invoke-Composer BuildComposer
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    $longName=('project-summary-'*6)+'final.xlsx'
    $file=Join-Path $app.Root $longName
    $stream=[IO.File]::Create($file)
    try {$stream.SetLength(100MB+1)} finally {$stream.Dispose()}
    $folder=[IO.Directory]::CreateDirectory((Join-Path $app.Root 'documents')).FullName
    $other=Join-Path $app.Root 'notes.txt'
    [IO.File]::WriteAllText($other,'notes')
    $sibling=[IO.Directory]::CreateDirectory((Join-Path $app.Root 'second')).FullName
    $sameName=Join-Path $sibling 'notes.txt'
    [IO.File]::WriteAllText($sameName,'different notes')
    $peer=@{id='00000002';name='Тестовий агент';status='У мережі';color='#385876';unread=3;fingerprint=('AB'*32);enabled=$true}
    $board=@{id='board';name='Табло';enabled=$true}
    Invoke-Composer ApplyComposerRoster @((BridgeData @{ready=$true;seats=@($peer,$board)}))
    $peer2=@{id='00ABCDEF';name=$peer.name;status='Очікує мережу';fingerprint=('CD'*32);enabled=$true}
    $self=@{id='00000ABC';name='Влад';fingerprint=('FA'*32);status='Ви';enabled=$false}
    $roster=BridgeData @{ready=$true;self_id=$self.id;seats=@($peer,$peer2,$board,$self);map_seats=@($self,$board)}
    # SendComposer polls the roster immediately after publication.
    $backend.SessionStateProxy.SetVariable('rosterResponse',$serializer.Serialize(@{ok=$true;data=$roster}))
    Invoke-Composer ApplyComposerRoster @($roster)
    $seat=(Field composerSeats) | Where-Object Id -eq $peer.id
    Check ($seat.Title.Text -ceq $peer.name -and $seat.Color.Background -and $seat.Unread.Text -eq '3') 'Dynamic peer, color or unread missing'
    $offline=(Field composerSeats) | Where-Object Id -eq $peer2.id
    Check ($seat.Initial.Text -ceq 'Т' -and $seat.Presence.Background -eq (Field Accent) -and
        $offline.Presence.Background -eq [Windows.Media.Brushes]::Transparent) 'Agent initial and online/offline indicators are indistinguishable'
    Check ($app.ConversationId -ceq '') 'Unexpected default conversation'
    $known=BridgeData @{conversations=@(
        @{id='00FF0001';name='Архів';color='#325D85';unread=2;enabled=$true;fingerprint=('AA'*32);last_message=1770000000001},
        @{id=$peer2.id;last_message=1770000000003},
        @{id='all';last_message=1770000000002},@{id='board';last_message=1770000000004})}
    $enumerator=$type.GetMethod('DetailRows',[Reflection.BindingFlags]'Static,NonPublic').Invoke($null,@($known,'conversations'))
    Invoke-Composer ApplyComposerHistory @(,$enumerator)
    $group=Field composerAll
    $boardTop=Field composerBoardTop
    Check ($group.Parent -eq $boardTop.Parent -and $group.Parent -ne (Field composerRoster) -and
        $group.Visibility -eq 'Visible' -and $boardTop.Visibility -eq 'Visible' -and
        [Windows.Automation.AutomationProperties]::GetAutomationId($group) -ceq 'SeatAll' -and
        [Windows.Automation.AutomationProperties]::GetAutomationId($boardTop) -ceq 'SeatBoardTop') 'Group and board must stay pinned above the peer list'
    $ordered=@((Field composerRoster).Children | Where-Object Visibility -eq 'Visible' | ForEach-Object {[Windows.Automation.AutomationProperties]::GetAutomationId($_)})
    Check (($ordered -join '/') -ceq "Seat$($peer2.id)/Seat00FF0001/Seat$($peer.id)") 'Rail ignored last_message for live or history-only peers'
    $window=Field composerWindow
    $window.WindowStartupLocation='Manual'
    $window.Left=-30000
    $window.Top=-30000
    $window.ShowActivated=$false
    $window.ShowInTaskbar=$false
    $window.Show()
    $window.UpdateLayout()
    $shell=$window.Content
    $width=$window.Width
    $height=$window.Height
    Invoke-Composer SetOfficeView @($true)
    $own=(Field mapDesks) | Where-Object Name -ceq 'Влад'
    Check ($own.Detail.Text -ceq 'Ваш стіл' -and $own.Button.BorderThickness.Left -ge 2 -and !$own.Button.IsEnabled) 'Local desk lost its marker or is selectable'
    Check ($shell -eq $window.Content -and (Field composerRoster).Parent -and (Field officeMap).Visibility -eq 'Visible') 'Broadcast replaced the shell'
    Click-Composer $seat.Button
    Check ($app.ConversationId -ceq $peer.id -and (Field officeMap).Visibility -eq 'Collapsed' -and
        $window.Width -eq $width -and $window.Height -eq $height -and $window.Content -eq $shell) 'Selecting a rail peer failed to return to the thread at identical bounds'
    Check ((Field headerInitial).Text -ceq 'Т' -and (Field headerStatus).Text -ceq 'У мережі') 'Header lost peer avatar or status'
    Check ((Field composerClear).Content -ceq 'Очистити') 'Draft clear action has no visible label'
    Click-Composer (Field composerBoard)
    $pins=Invoke-Composer ComposerSnapshot @('')
    Invoke-Composer SetOfficeView @($true)
    Check ((Invoke-Composer ComposerSnapshot @('')) -ceq $pins) 'Opening broadcast erased recipient-only draft'
    $mapped=$peer.Clone(); $mapped.name='Нестор'
    Invoke-Composer ApplyComposerRoster @((BridgeData @{ready=$true;self_id=$self.id;seats=@($peer,$peer2,$board,$self);map_seats=@($mapped,$board,$self)}))
    # The previous peer and board already cover every mapped desk. Start from an empty selection.
    Invoke-Composer ClearMapSelection
    Click-Composer (Field mapEveryone)
    $mappedPins=Invoke-Composer ComposerSnapshot @('')
    Check ((Field composerSelection).Count -eq 2 -and (Field composerSelection)[$peer.id] -ceq $peer.fingerprint -and
        (Field composerSelection).ContainsKey('board') -and (Field pinnedDesks)[$peer.id] -ceq $mapped.name) 'Mapped broadcast lost its peer pin or board'
    Click-Composer $group
    Check ($app.ConversationId -ceq 'all' -and !(Field showingMap) -and (Invoke-Composer ComposerSnapshot @('')) -ceq $mappedPins -and !(Field composerSelection).ContainsKey($peer2.id)) 'Opening group widened mapped recipients or dropped the supplemental board'
    $boardChat=(Field composerSeats) | Where-Object Id -eq 'board'
    Check ($boardChat.Button.Visibility -eq 'Collapsed') 'Board duplicated in the scrolling rail'
    Click-Composer $boardTop
    Check ($app.ConversationId -ceq 'board' -and (Field composerSelection).ContainsKey('board') -and !(Field composerAttach).IsEnabled) 'Board history row did not open a board-bound text thread'
    $archived=(Field composerSeats) | Where-Object Id -eq '00FF0001'
    Check ($archived.Button.IsEnabled -and !$archived.Eligible) 'History-only peer missing or trusted by history metadata'
    Click-Composer $archived.Button
    Check ($app.ConversationId -ceq '00FF0001' -and (Field composerSelection).Count -eq 0) 'History peer failed to open through toggle automation'
    Click-Composer $archived.Button
    Check ($app.ConversationId -ceq '00FF0001' -and $archived.Button.IsChecked) 'Second click closed the active conversation'
    Check ((Field composerClear).ToolTip -ceq 'Очистити чернетку' -and
        [Windows.Automation.AutomationProperties]::GetName((Field composerClear)) -ceq (Field composerClear).ToolTip) 'Clear draft action missing accessible caption'
    foreach ($conversation in @('', $peer.id, 'all')) {
        Invoke-Composer SelectConversation @($conversation)
        $toggle=Field composerBoard
        Check $toggle.IsEnabled "Board toggle unavailable in '$conversation'"
        Click-Composer $toggle
        (Field composerText).Text='board dispatch'
        $expectedThread=if ($conversation) {$conversation} else {'board'}
        $expectedIds=switch ($expectedThread) {'board' {'board'} 'all' {@($peer.id,$peer2.id,'board')} default {@($peer.id,'board')}}
        $expectedIds=($expectedIds | Sort-Object) -join ','
        Click-Composer $offline.Button
        $held=(Field parkedDrafts)[$expectedThread] | ConvertFrom-Json
        Check ($app.ConversationId -ceq $peer2.id -and !(Field composerSend).IsEnabled -and !(Field composerText).Text -and
            $held.text -ceq 'board dispatch' -and $held.conversation_id -ceq $expectedThread -and
            (($held.recipients.id | Sort-Object) -join ',') -ceq $expectedIds) "Navigating retargeted '$expectedThread'"
        Invoke-Composer SelectConversation @($expectedThread)
        Check ((Field composerSend).IsEnabled -and (Field composerText).Text -ceq 'board dispatch' -and
            !(Field parkedDrafts).ContainsKey($expectedThread)) "Board draft not restored for '$expectedThread'"
        Click-Composer (Field composerSend)
        Pump {!(Field composerBusy) -and !(Field composerPolling) -and !(Field composerSaving) -and !(Field threadLoading)}
        Check ((Field composerStatus).Text -ceq '') 'Queue hint remained after publication'
        $published=$backend.SessionStateProxy.GetVariable('sentDraft') | ConvertFrom-Json
        Check ($published.conversation_id -ceq $expectedThread -and (($published.recipients.id | Sort-Object) -join ',') -ceq $expectedIds) "Wrong published recipients for '$expectedThread'"
    }
    Invoke-Composer SelectConversation @('all')
    Check ($app.ConversationId -ceq 'all' -and (Field composerSelection).Count -eq 2) 'Group lost a duplicate-name peer or implicitly included board'
    Invoke-Composer SelectConversation @($peer.id)
    (Field composerText).Text='pinned draft'
    Invoke-Composer SelectConversation @($peer2.id)
    $held=(Field parkedDrafts)[$peer.id] | ConvertFrom-Json
    Check ($app.ConversationId -ceq $peer2.id -and !(Field composerSend).IsEnabled -and !(Field composerText).Text -and
        $held.text -ceq 'pinned draft' -and $held.conversation_id -ceq $peer.id -and $held.recipients[0].id -ceq $peer.id -and
        $held.recipients[0].fingerprint -ceq $peer.fingerprint) 'Viewing another chat retargeted the draft'
    Invoke-Composer SelectConversation @($peer.id)
    $changed=$peer.Clone()
    $changed.fingerprint='EF'*32
    Invoke-Composer ApplyComposerRoster @((BridgeData @{ready=$true;seats=@($changed,$board)}))
    Check (!(Field composerSend).IsEnabled -and (Field composerSelection)[$peer.id] -ceq $peer.fingerprint) 'Changed identity inherited the draft'
    Invoke-Composer ApplyComposerRoster @($roster)
    Check ((Field composerSend).IsEnabled) 'Restoring the bound identity did not restore send'
    $legacy=BridgeData @{text='draft';recipients=@($peer);attachment=@{Name=$longName;Path=$file}}
    Invoke-Composer ApplyComposerDraft @($legacy)
    Invoke-Composer ProbeComposerFile
    Pump {!(Field composerProbing)}
    Check ((Field composerSources)[0].Available) 'Legacy file larger than 100 MiB failed to restore'

    $window.Width=540
    $window.UpdateLayout()
    $drop=[Windows.DataObject]::new()
    $drop.SetData([Windows.DataFormats]::FileDrop,[string[]]@($file,$folder,$other,$sameName,$other))
    $recipient=$seat.Button
    $ctor=[Windows.DragEventArgs].GetConstructors($flags)[0]
    $event=$ctor.Invoke(@($drop,[Windows.DragDropKeyStates]::None,[Windows.DragDropEffects]::Copy,$recipient,[Windows.Point]::new(1,1)))
    # Let the normal drag preview establish its canvas coordinates before drop.
    foreach($route in @([Windows.DragDrop]::PreviewDragEnterEvent,[Windows.DragDrop]::PreviewDragOverEvent)) {
        $hover=$ctor.Invoke(@($drop,[Windows.DragDropKeyStates]::None,[Windows.DragDropEffects]::Copy,$recipient,[Windows.Point]::new(1,1)))
        $hover.RoutedEvent=$route
        $recipient.RaiseEvent($hover)
        Check ($hover.Handled -and $hover.Effects -eq 'Copy') 'Composer refused the file drag'
    }
    Pump {!(Field liquidOn) -or ![double]::IsNaN([Windows.Controls.Canvas]::GetLeft((Field liquidDoc)))}
    $event.RoutedEvent=[Windows.DragDrop]::PreviewDropEvent
    $recipient.RaiseEvent($event)
    Pump {!(Field composerBusy) -and !(Field composerSaving)}
    $snapshot=Invoke-Composer ComposerSnapshot @('') | ConvertFrom-Json
    Check ($event.Handled -and $event.Effects -eq 'Copy' -and $snapshot.attachments.Count -eq 4) 'Window drop lost entries or duplicated the old file'
    Check ($snapshot.attachments[1].Kind -eq 'folder' -and $snapshot.attachments[2].Name -eq 'notes.txt') 'Mixed selection lost type, extension or order'
    Check ((Field composerSend).IsEnabled -and !(Field composerBoard).IsEnabled) 'Recipient eligibility changed for a mixed selection'
    Check ($snapshot.attachments[2].Path -ceq $other -and $snapshot.attachments[3].Path -ceq $sameName -and
        $snapshot.attachments[3].Name -ceq 'notes.txt') 'Distinct files with the same name must retain their original paths and basenames'
    $label=(Field composerSources)[0].Label
    $window.UpdateLayout()
    Check ($label.Text -ceq $longName -and $label.TextWrapping -eq 'Wrap' -and $label.ActualHeight -gt $label.FontSize*2) 'Long filename with extension did not wrap'
    $restored=BridgeData $snapshot
    Invoke-Composer ApplyComposerDraft @($restored)
    [IO.File]::Delete($other)
    Invoke-Composer ProbeComposerFile
    Pump {!(Field composerProbing)}
    Check ((Field composerSources)[1].Available -and !(Field composerSources)[2].Available) 'Restore missed folder or missing-file state'
    Check (!(Field composerSend).IsEnabled) 'Missing source permitted send'
    function Find-RemoveButton($element) {
        if ($element -is [Windows.Controls.Button]) { $element; return }
        foreach ($child in [Windows.LogicalTreeHelper]::GetChildren($element)) {
            if ($child -is [Windows.DependencyObject]) { Find-RemoveButton $child }
        }
    }
    $chip=(Field composerFiles).Children[2]
    Check ($chip -is [Windows.Controls.Border]) 'Expected a Border for the missing file chip'
    $buttons=@(Find-RemoveButton $chip)
    Check ($buttons.Count -eq 1) 'Expected one remove button in the missing file chip'
    $remove=$buttons[0]
    Click-Composer $remove
    Check ((Field composerSources).Count -eq 3 -and (Field composerSend).IsEnabled) 'Individual removal failed'

    $id=[guid]::NewGuid().ToString()
    Invoke-Composer SetComposerDelivery @($id)
    $target=@{id='00000002';name='Влад';state='pending';file_phase='sending';file_bytes=2000;file_total=9000;bytes_per_second=1000;can_cancel=$true}
    Invoke-Composer ApplyComposerReceipts @((BridgeData @{id=$id;targets=@($target)}))
    $formatter=$type.GetMethod('ComposerReceiptText',[Reflection.BindingFlags]'Static,NonPublic')
    $label=$formatter.Invoke($null,@((BridgeData $target)))
    $expected=$type.GetMethod('FormatTransferProgress').Invoke($null,@([long]2000,[long]9000,[double]1000))
    Check ($label -ceq "✓ надсилання · $expected") 'Active transfer omitted progress or queued indicator'
    $target.state='uncertain'
    Check ($formatter.Invoke($null,@((BridgeData $target))) -ceq 'доставку не підтверджено') 'Stale transfer phase masked uncertain delivery'
    $target.state='failed'
    $target.file_error='peer-update-required'
    Check ($formatter.Invoke($null,@((BridgeData $target))).Contains('оновіть агент на ПК отримувача')) 'Missing peer update guidance'
    $target.state='delivered'
    Check ($formatter.Invoke($null,@((BridgeData $target))) -ceq '✓✓ доставлено') 'Delivered message repeated completed byte counts'
    $type.GetField('composerOrigin',$flags).SetValue($app,$id)
    Invoke-Composer ApplyComposerReceipts @((BridgeData @{id=$id;targets=@($target)}))
    Check (!(Field composerSelection).ContainsKey($target.id)) 'Recovered draft retained a delivered target'
    'WPF composer attachment tests passed.'
} finally {
    if ($window) {$type.GetField('composerExit',$flags).SetValue($app,$true);$window.Close()}
    $script.Dispose()
    $backend.Dispose()
    [IO.Directory]::Delete($app.Root,$true)
}
