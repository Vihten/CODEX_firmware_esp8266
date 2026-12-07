#requires -Version 5.1
param([Parameter(Mandatory)][string]$Wrapper,[string]$TestExe)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$root=Join-Path ([IO.Path]::GetTempPath()) ('clipboard-test-'+[guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($root)
try {
    if (!$TestExe) {
    $scriptText=[IO.File]::ReadAllText($Wrapper)
    $encoded=[regex]::Match($scriptText,'\$packedExe = ''([A-Za-z0-9+/=]+)''').Groups[1].Value
    [IO.File]::WriteAllBytes("$root/OfficeChat.exe",[Convert]::FromBase64String($encoded))
    & powershell.exe -ExecutionPolicy RemoteSigned -NoProfile -STA -File $PSCommandPath -Wrapper $Wrapper -TestExe "$root/OfficeChat.exe"
    if ($LASTEXITCODE) { throw "Clipboard test failed" }
    return
    }
    $asm=[Reflection.Assembly]::LoadFrom($TestExe)
    $type=$asm.GetType('OfficeChat.ChatApp',$true)
    $static=[Reflection.BindingFlags]'Static,NonPublic'
    $instance=[Reflection.BindingFlags]'Instance,NonPublic'
    $getImage=$type.GetMethod('ClipboardBitmap',$static)
    $save=$type.GetMethod('SaveClipboardBitmap',$static)
    $bitmap=[Windows.Media.Imaging.BitmapSource]::Create(1,1,96,96,[Windows.Media.PixelFormats]::Bgra32,$null,[byte[]](0,0,255,255),4)
    $bitmap.Freeze()
    $saved=$save.Invoke($null,@($root.PSObject.BaseObject,$bitmap.PSObject.BaseObject))
    $bytes=[IO.File]::ReadAllBytes($saved)
    foreach($format in 'PNG','image/png',[Windows.DataFormats]::Bitmap) {
        $data=New-Object Windows.DataObject
        if($format -eq 'PNG') {$data.SetData($format,[IO.MemoryStream]::new($bytes),$false)}
        elseif($format -eq 'image/png') {$data.SetData($format,$bytes,$false)}
        else {$data.SetData($format,$bitmap,$false)}
        $decoded=$getImage.Invoke($null,@($data.PSObject.BaseObject))
        if ($decoded.PixelWidth -ne 1 -or $decoded.PixelHeight -ne 1) {throw "Decode failed for $format"}
    }
    if ($saved -cne $save.Invoke($null,@($root.PSObject.BaseObject,$bitmap.PSObject.BaseObject))) {throw 'Repeated paste duplicated the image'}
    $ui=[Windows.Application]::new()
    $ui.ShutdownMode='OnExplicitShutdown'
    $app=[Activator]::CreateInstance($type)
    $app.Root=$root
    $backend=[Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $backend.Open()
    $mock=[PowerShell]::Create(); $mock.Runspace=$backend; [void]$mock.AddScript({function global:Invoke-WpfChatAction { '{"ok":true,"data":{}}' }}).Invoke(); $mock.Dispose()
    $type.GetField('backend',$instance).SetValue($app,$backend)
    [Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new())
    $type.GetMethod('BuildComposer',$instance).Invoke($app,@())
    $type.GetField('composerLoaded',$instance).SetValue($app,$true)
    $type.GetField('showingMap',$instance).SetValue($app,$true)
    $paste=$type.GetMethod('PasteAttachment',$instance)
    $sources=$type.GetField('composerSources',$instance).GetValue($app)
    function Wait-Sources($count) {
        $watch=[Diagnostics.Stopwatch]::StartNew()
        while ($sources.Count -ne $count) {
            [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{},'Background')
            if($watch.Elapsed.TotalSeconds -gt 6){throw "Expected $count attachments, got $($sources.Count) - $($type.GetField('composerStatus',$instance).GetValue($app).Text)"}
            Start-Sleep -Milliseconds 10
        }
    }
    function Get-PreviewControls($element) {
        if ($element -is [Windows.Controls.Button] -or $element -is [Windows.Controls.TextBox]) { $element }
        for ($i=0; $i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($element); $i++) {
            Get-PreviewControls ([Windows.Media.VisualTreeHelper]::GetChild($element,$i))
        }
    }

    function Save-Preview($dialog) {
        $visual=[Windows.Media.VisualTreeHelper]::GetChild($dialog,0)
        $image=[Windows.Media.Imaging.RenderTargetBitmap]::new(
            [int][Math]::Ceiling($visual.RenderSize.Width),[int][Math]::Ceiling($visual.RenderSize.Height),
            96,96,[Windows.Media.PixelFormats]::Pbgra32)
        $image.Render($visual)
        $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($image))
        $path=$env:OFFICE_CHAT_PREVIEW_SCREENSHOT
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        $stream=[IO.File]::Create($path)
        try { $encoder.Save($stream) } finally { $stream.Dispose() }
    }

    function Invoke-PreviewPaste($data,$action,$caption,[switch]$Capture) {
        $state=@{done=$false; error=$null}
        $watch=[Diagnostics.Stopwatch]::StartNew()
        $timer=[Windows.Threading.DispatcherTimer]::new()
        $timer.Interval=[TimeSpan]::FromMilliseconds(50)
        $tick=[EventHandler]{
            $dialog=$null
            try {
                $dialog=$ui.Windows | Where-Object { $_.IsVisible -and $_ -ne $composerWindow } | Select-Object -First 1
                if (!$dialog) {
                    if ($watch.Elapsed.TotalSeconds -gt 6) { throw 'Attachment preview did not open' }
                    return
                }
                $timer.Stop()
                if ($dialog.Title -cne 'Вкладення') { throw "Unexpected preview title: $($dialog.Title)" }
                $dialog.UpdateLayout()
                $controls=@(Get-PreviewControls $dialog)
                $buttons=@{}
                foreach ($label in 'До чернетки','Надіслати','Скасувати') {
                    $matchesForLabel=@($controls | Where-Object { $_ -is [Windows.Controls.Button] -and $_.Content -ceq $label })
                    if ($matchesForLabel.Count -ne 1) { throw "Expected one '$label' button" }
                    $buttons[$label]=$matchesForLabel[0]
                }
                $boxes=@($controls | Where-Object { $_ -is [Windows.Controls.TextBox] -and [Windows.Automation.AutomationProperties]::GetAutomationId($_) -ceq 'AttachmentCaption' })
                if ($boxes.Count -ne 1) { throw 'Expected one AttachmentCaption text box' }
                if ($null -ne $caption) { $boxes[0].Text=$caption }
                if ($Capture -and $env:OFFICE_CHAT_PREVIEW_SCREENSHOT) {
                    try { $dialog.UpdateLayout(); Save-Preview $dialog }
                    catch { Write-Warning "Preview screenshot failed: $_" }
                }
                if (!$buttons[$action].IsEnabled) { throw "Disabled preview action: $action" }
                $buttons[$action].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
                if ($dialog.IsVisible) { throw "Preview remained open after '$action'" }
            } catch {
                $state.error=$_
                if ($dialog -and $dialog.IsVisible) { $dialog.Close() }
            }
            $state.done=$true
            $timer.Stop()
        }
        $timer.add_Tick($tick)
        $timer.Start()
        try {
            $paste.Invoke($app,@($data.PSObject.BaseObject))
            while (!$state.done) {
                [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{},'Background')
                Start-Sleep -Milliseconds 10
            }
            if ($state.error) { throw $state.error }
        } finally {
            $timer.Stop()
            $timer.remove_Tick($tick)
        }
    }

    $composerWindow=$type.GetField('composerWindow',$instance).GetValue($app)
    $composerText=$type.GetField('composerText',$instance).GetValue($app)
    $composerWindow.Show()
    $data=New-Object Windows.DataObject
    $data.SetData([Windows.DataFormats]::FileDrop,[string[]]@($saved,$root),$false)
    Invoke-PreviewPaste $data 'До чернетки' $null
    Wait-Sources 2
    if($sources[0].Path -cne $saved -or $sources[1].Kind -ne 'folder'){throw 'Clipboard file list lost order or folder'}

    $composerText.Text='Original composer text'
    $originalPaths=@($sources | ForEach-Object { $_.Path })
    $data=New-Object Windows.DataObject
    $data.SetData('PNG',$bytes,$false)
    Invoke-PreviewPaste $data 'Скасувати' 'Discard this caption'
    if ($composerText.Text -cne 'Original composer text' -or $sources.Count -ne 2 -or
        $sources[0].Path -cne $originalPaths[0] -or $sources[1].Path -cne $originalPaths[1]) {
        throw 'Cancel changed the draft text or attachments'
    }
    $accepted='Accepted image caption'
    Invoke-PreviewPaste $data 'До чернетки' $accepted -Capture
    Wait-Sources 3
    if ($composerText.Text -cne $accepted) { throw 'Draft did not accept the edited preview caption' }
    if(![IO.File]::Exists($sources[2].Path)){throw 'Missing clipboard attachment'}
    'PASS modal file/folder and PNG paste, cancel preserves draft, edited caption accepted, clipboard formats and image deduplication'
} finally {
    if($backend){$backend.Dispose()}
    [IO.Directory]::Delete($root,$true)
}
