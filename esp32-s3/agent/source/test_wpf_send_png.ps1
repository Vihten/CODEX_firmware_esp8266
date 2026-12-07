#requires -Version 5.1
param([string]$TestExe)
$ErrorActionPreference='Stop'
if (!$TestExe) {
    $stage=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('png-send-build-'+[guid]::NewGuid()))).FullName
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
$fixture=[IO.Directory]::CreateDirectory((Join-Path $env:TEMP ('png-send-'+[guid]::NewGuid()))).FullName
$app.Root=Join-Path $fixture 'mailbox'
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
function Field($name){ ,$type.GetField($name,$flags).GetValue($app) }
function Invoke-Composer($name,[object[]]$argsForMethod=@()){ $type.GetMethod($name,$flags).Invoke($app,$argsForMethod) }
function Check($ok,$why){if (!$ok){throw "$why. Status [$((Field composerStatus).Text)]"}}
function Wait-For([scriptblock]$condition,$why){
    $watch=[Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{},'Background')
        if (& $condition) {return}
        Start-Sleep -Milliseconds 10
    } while ($watch.Elapsed.TotalSeconds -lt 12)
    throw "$why. Status [$((Field composerStatus).Text)]"
}
function Click($control) {
    Check $control.IsEnabled 'Disabled fixture button'
    $control.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
}
$backend=[RunspaceFactory]::CreateRunspace()
try {
    $backend.Open()
    $backend.SessionStateProxy.SetVariable('InstallDirectory',$PSScriptRoot)
    $backend.SessionStateProxy.SetVariable('MailboxRoot',$app.Root)
    $shell=[PowerShell]::Create()
    try {
        $shell.Runspace=$backend
        $null=$shell.AddScript({
            $ErrorActionPreference='Stop'
            . (Join-Path $InstallDirectory 'agent_chat_ui.ps1') -MailboxRoot $MailboxRoot
            . (Join-Path $InstallDirectory 'wpf/Bridge.ps1')
            Initialize-ChatMailbox $MailboxRoot
            $peer=@{id='00000002';name='Test peer';fingerprint=('AB'*32);trusted=$true;online=$true}
            Write-ChatObject "$MailboxRoot/trusted/00000002.json" $peer
            Write-ChatObject "$MailboxRoot/roster.json" @{self_id='FFFFFFFF';self_name='Me';self_fingerprint=('CD'*32);agents=@($peer);candidates=@()}
        },$false).Invoke()
        if ($shell.Streams.Error.Count){throw $shell.Streams.Error[0]}
    } finally {$shell.Dispose()}
    $type.GetField('backend',$flags).SetValue($app,$backend)
    [Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new())
    Invoke-Composer BuildComposer
    $window=Field composerWindow
    $window.Show()
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    # Set up recipients before reproducing a mailbox without the optional unread directory.
    $unread=[IO.Directory]::CreateDirectory((Join-Path $app.Root 'unread'))
    Invoke-Composer ApplyComposerRoster @(($app.Call('composer-roster',@())))
    $seat=(Field composerSeats) | Where-Object Id -ceq '00000002'
    $seat.Button.IsChecked=$true
    $png=Join-Path $fixture 'sample.png'
    $image=[Windows.Media.Imaging.BitmapSource]::Create(2,1,96,96,[Windows.Media.PixelFormats]::Bgra32,$null,[byte[]](0,0,255,255,0,255,0,255),8)
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($image))
    $stream=[IO.File]::Create($png)
    try {$encoder.Save($stream)} finally {$stream.Dispose()}
    function Attach-Png($data) {
        Invoke-Composer PasteAttachment @($data.PSObject.BaseObject)
        Wait-For { (Field composerSources).Count -eq 1 -and (Field composerSources)[0].HasThumbnail -and
            !(Field composerSaving) -and !(Field composerBusy) } 'PNG chip did not become ready'
        Check ((Field composerText).Text -ceq '') 'Unexpected caption'
    }
    $data=[Windows.DataObject]::new()
    $data.SetData([Windows.DataFormats]::FileDrop,[string[]]@($png),$false)
    Attach-Png $data
    [IO.Directory]::Delete($unread.FullName)
    Click (Field composerSend)
    Wait-For { !(Field composerBusy) -and !(Field composerPolling) } 'Send or subsequent roster poll did not finish'
    Check ((Field composerSources).Count -eq 0 -and (Field composerFiles).Children.Count -eq 0) 'Published PNG remained in draft'
    Check ((Field composerStatus).Text -ceq '') 'Send showed an error after publication'
    $queued=@(Get-ChildItem "$($app.Root)/outbox" -Filter '*.json')
    Check ($queued.Count -eq 1) 'Expected one published message'
    $msg=[IO.File]::ReadAllText($queued[0].FullName) | ConvertFrom-Json
    Check ($msg.text -ceq '' -and $msg.sources.Count -eq 1 -and $msg.sources[0].Path -ceq $png -and
        $msg.recipient_ids.Count -eq 1 -and $msg.recipient_ids[0] -ceq $seat.Id) 'Wrong queued PNG payload'
    $bitmapData=[Windows.DataObject]::new()
    $bitmapData.SetData([Windows.DataFormats]::Bitmap,$image,$false)
    Attach-Png $bitmapData
    $cached=(Field composerSources)[0].Path
    Check ([IO.Path]::GetDirectoryName($cached) -ieq (Join-Path $app.Root 'clipboard-images')) 'Bitmap did not use the clipboard PNG writer'
    Click (Field composerSend)
    Wait-For { !(Field composerBusy) -and !(Field composerPolling) } 'Clipboard PNG send did not finish'
    $messageId=Field composerDelivery
    Check ((Field composerStatus).Text -ceq '' -and (Field composerFiles).Children.Count -eq 0 -and
        (Field composerSources).Count -eq 0 -and (Test-Path "$($app.Root)/outbox/$messageId.json")) 'Pasted PNG did not publish and clear'
    $clipboardMessage=Get-Content "$($app.Root)/outbox/$messageId.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    Check ($clipboardMessage.text -ceq '' -and $clipboardMessage.sources.Count -eq 1 -and
        $clipboardMessage.sources[0].Path -ceq $cached -and $clipboardMessage.recipient_ids[0] -ceq $seat.Id) 'Incorrect pasted PNG envelope'
    # Fail a real send after the preview was created. The backend reason must survive reconciliation.
    Attach-Png $data
    [IO.File]::Delete($png)
    Click (Field composerSend)
    Wait-For { !(Field composerBusy) -and !(Field composerPolling) } 'Rejected send did not settle'
    Check ((Field composerSources).Count -eq 1 -and (Field composerStatus).Text.Contains($png)) 'Genuine send failure hidden or replaced'
    $chip=(Field composerFiles).Children[0]
    function Find-Remove($element){
        if ($element -is [Windows.Controls.Button]) {return $element}
        foreach ($child in [Windows.LogicalTreeHelper]::GetChildren($element)){
            if ($child -is [Windows.DependencyObject]) {Find-Remove $child}
        }
    }
    Click (Find-Remove $chip)
    Check ((Field composerSources).Count -eq 0 -and (Field composerFiles).Children.Count -eq 0 -and
        (Field composerStatus).Text -ceq '' -and !(Field composerSend).IsEnabled) 'Removing failed PNG left stale state'
    Check (@(Get-ChildItem "$($app.Root)/outbox" -Filter '*.json').Count -eq 2) 'Failed or removed chip queued another message'
    $missingDelivery=[guid]::NewGuid().ToString()
    $type.GetField('composerOrigin',$flags).SetValue($app,$missingDelivery)
    Invoke-Composer SetComposerDelivery @($missingDelivery)
    $app.PollComposer()
    Wait-For { !(Field composerPolling) } 'Missing delivery poll did not return'
    Check ((Field composerStatus).Text.Length -gt 0) 'Genuine poll failure was hidden'
    $type.GetField('composerOrigin',$flags).SetValue($app,$null)
    $app.PollComposer()
    Wait-For { !(Field composerPolling) } 'Successful follow-up poll did not return'
    Check ((Field composerStatus).Text -ceq '') 'Recovered poll error remained visible'
    'PASS real WPF send button, captionless file and clipboard PNGs, missing source recovery and chip removal'
} finally {
    if ($window) {$type.GetField('composerExit',$flags).SetValue($app,$true);$window.Close()}
    $backend.Dispose()
    [IO.Directory]::Delete($fixture,$true)
}
