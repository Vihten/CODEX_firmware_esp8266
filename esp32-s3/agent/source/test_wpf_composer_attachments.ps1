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
        if ($Action -eq 'composer-cancel') {$global:cancelArgs=$Arguments -join '/'}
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
    $peer=@{id='00000002';name='Влад';fingerprint=('AB'*32);enabled=$true}
    $board=@{id='board';name='Табло';enabled=$true}
    Invoke-Composer ApplyComposerRoster @((BridgeData @{ready=$true;seats=@($peer,$board)}))
    $legacy=BridgeData @{text='draft';recipients=@($peer);attachment=@{Name=$longName;Path=$file}}
    Invoke-Composer ApplyComposerDraft @($legacy)
    Invoke-Composer ProbeComposerFile
    Pump {!(Field composerProbing)}
    Check ((Field composerSources)[0].Available) 'Legacy file larger than 100 MiB failed to restore'

    $window=Field composerWindow
    $window.Show()
    $window.Width=540
    $window.UpdateLayout()
    $drop=[Windows.DataObject]::new()
    $drop.SetData([Windows.DataFormats]::FileDrop,[string[]]@($file,$folder,$other,$sameName,$other))
    $recipient=(Field composerSeats)[0].Button
    $ctor=[Windows.DragEventArgs].GetConstructors($flags)[0]
    $event=$ctor.Invoke(@($drop,[Windows.DragDropKeyStates]::None,[Windows.DragDropEffects]::Copy,$recipient,[Windows.Point]::new(1,1)))
    $event.RoutedEvent=[Windows.DragDrop]::PreviewDropEvent
    $recipient.RaiseEvent($event)
    Pump {!(Field composerBusy) -and !(Field composerSaving)}
    $snapshot=Invoke-Composer ComposerSnapshot | ConvertFrom-Json
    Check ($event.Handled -and $snapshot.attachments.Count -eq 4) 'Window drop lost entries or duplicated the old file'
    Check ($snapshot.attachments[1].Kind -eq 'folder' -and $snapshot.attachments[2].Name -eq 'notes.txt') 'Mixed selection lost type, extension or order'
    Check ((Field composerSend).IsEnabled -and !(Field composerAll).IsEnabled) 'Recipient eligibility changed for a mixed selection'
    Check ($snapshot.attachments[2].Path -ceq $other -and $snapshot.attachments[3].Path -ceq $sameName -and
        $snapshot.attachments[3].Name -ceq 'notes.txt') 'Distinct files with the same name must retain their original paths and basenames'
    $label=(Field composerSources)[0].Label
    Check ($label.Text -ceq $longName -and $label.TextWrapping -eq 'Wrap' -and $label.ActualHeight -gt $label.FontSize*2) 'Long filename with extension did not wrap'
    $restored=BridgeData $snapshot
    Invoke-Composer ApplyComposerDraft @($restored)
    [IO.File]::Delete($other)
    Invoke-Composer ProbeComposerFile
    Pump {!(Field composerProbing)}
    Check ((Field composerSources)[1].Available -and !(Field composerSources)[2].Available) 'Restore missed folder or missing-file state'
    Check (!(Field composerSend).IsEnabled) 'Missing source permitted send'
    $remove=(Field composerFiles).Children[2].Children[0]
    $remove.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
    Check ((Field composerSources).Count -eq 3 -and (Field composerSend).IsEnabled) 'Individual removal failed'

    $id=[guid]::NewGuid().ToString()
    Invoke-Composer SetComposerDelivery @($id)
    $target=@{id='00000002';name='Влад';state='pending';file_phase='sending';file_bytes=2000;file_total=9000;bytes_per_second=1000;can_cancel=$true}
    Invoke-Composer ApplyComposerReceipts @((BridgeData @{id=$id;targets=@($target)}))
    $row=(Field composerRows)[$target.id]
    $expected=$type.GetMethod('FormatTransferProgress').Invoke($null,@([long]2000,[long]9000,[double]1000))
    Check ($row.Label.Text.Contains("надсилання · $expected") -and $row.Cancel.IsVisible) 'Receipt omitted progress or cancel'
    $window.Hide()
    $row.Cancel.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
    Pump {$row.Cancel.IsEnabled}
    Check ($backend.SessionStateProxy.GetVariable('cancelArgs') -ceq "$id/$($target.id)") 'Wrong cancellation target'
    $target.state='cancelled'
    $target.can_cancel=$false
    Invoke-Composer ApplyComposerReceipts @((BridgeData @{id=$id;targets=@($target)}))
    Check ($row.Label.Text.Contains('скасовано') -and $row.Cancel.Visibility -eq 'Collapsed') 'Cancellation state missing'
    'WPF composer attachment tests passed.'
} finally {
    if ($window) {$type.GetField('composerExit',$flags).SetValue($app,$true);$window.Close()}
    $script.Dispose()
    $backend.Dispose()
    [IO.Directory]::Delete($app.Root,$true)
}
