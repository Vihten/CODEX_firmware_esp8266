#requires -Version 5.1
param([Parameter(Mandatory)][string]$Wrapper,[string]$TestExe)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Web.Extensions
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
    $mock=[PowerShell]::Create()
    $mock.Runspace=$backend
    [void]$mock.AddScript({
        function global:Invoke-WpfChatAction($Action,$Arguments) {
            if ($Action -eq 'composer-send') { $global:sent=$true }
            '{"ok":true,"data":{}}'
        }
    }).Invoke()
    $mock.Dispose()
    $type.GetField('backend',$instance).SetValue($app,$backend)
    [Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new())
    $type.GetMethod('BuildComposer',$instance).Invoke($app,@())
    $type.GetField('composerLoaded',$instance).SetValue($app,$true)
    function Field($name) { ,$type.GetField($name,$instance).GetValue($app) }
    function Wait-Until($condition,$reason) {
        $watch=[Diagnostics.Stopwatch]::StartNew()
        do {
            [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{},'Background')
            if (& $condition) { return }
            Start-Sleep -Milliseconds 10
        } while ($watch.Elapsed.TotalSeconds -lt 8)
        throw "$reason. Composer status: $((Field composerStatus).Text)"
    }
    function Find-Control($element,$controlType) {
        if ($element -is $controlType) { $element; return }
        foreach ($child in [Windows.LogicalTreeHelper]::GetChildren($element)) {
            if ($child -is [Windows.DependencyObject]) { Find-Control $child $controlType }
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

    $composerWindow=Field composerWindow
    $composerText=Field composerText
    $files=Field composerFiles
    if ($files -isnot [Windows.Controls.WrapPanel]) { throw 'Expected composerFiles to be a WrapPanel' }
    $sources=Field composerSources
    $paste=$type.GetMethod('PasteAttachment',$instance)
    $serializer=[Web.Script.Serialization.JavaScriptSerializer]::new()
    $peer=@{id='00000002';name='Test peer';enabled=$true;fingerprint=('AB'*32)}
    $roster=$serializer.DeserializeObject((@{ready=$true;seats=@($peer)} | ConvertTo-Json -Depth 4))
    $type.GetMethod('ApplyComposerRoster',$instance).Invoke($app,@($roster))
    $type.GetMethod('SelectConversation',$instance).Invoke($app,@($peer.id))
    $composerWindow.Show()
    $draft='Original composer text'
    $composerText.Text=$draft
    if (!(Field composerSend).IsEnabled) { throw 'Expected a sendable draft before paste' }

    # Close unexpected dialogs even if ShowDialog enters a nested dispatcher loop.
    $dialogs=[Collections.Generic.List[string]]::new()
    $guard=[Windows.Threading.DispatcherTimer]::new()
    $guard.Interval=[TimeSpan]::FromMilliseconds(25)
    $guard.add_Tick({
        foreach ($window in @($ui.Windows)) {
            if ($window -ne $composerWindow -and $window.IsVisible) {
                $dialogs.Add($window.Title)
                $window.Close()
            }
        }
    })
    $guard.Start()
    function Assert-Draft {
        if ($composerText.Text -cne $draft) { throw 'Paste or removal changed draft text' }
        if ($backend.SessionStateProxy.GetVariable('sent')) { throw 'Attachment edit sent the draft' }
    }
    function Paste-Inline($data,$count) {
        $paste.Invoke($app,@($data.PSObject.BaseObject))
        Wait-Until {
            if ($dialogs.Count) { throw "Paste opened a dialog: $($dialogs[0])" }
            $sources.Count -eq $count -and $files.Children.Count -eq $count -and
                !(Field composerBusy) -and !(Field composerSaving)
        } "Expected $count inline attachments"
        Assert-Draft
    }

    $file=Join-Path $root 'notes.txt'
    [IO.File]::WriteAllText($file,'notes')
    $folder=[IO.Directory]::CreateDirectory((Join-Path $root 'documents')).FullName
    $data=[Windows.DataObject]::new()
    $data.SetData([Windows.DataFormats]::FileDrop,[string[]]@($file,$folder),$false)
    Paste-Inline $data 2
    $data=[Windows.DataObject]::new()
    $data.SetData('PNG',$bytes,$false)
    Paste-Inline $data 3
    if ($sources[0].Path -cne $file -or $sources[1].Path -cne $folder -or $sources[1].Kind -ne 'folder') {
        throw 'Pasted file or folder lost its path, kind or position'
    }
    $imagePath=$sources[2].Path
    if (![IO.File]::Exists($imagePath)) { throw 'Missing pasted image file' }
    $removeButtons=foreach ($chip in $files.Children) {
        if ($chip -isnot [Windows.Controls.Border]) { throw 'Expected a Border for each attachment' }
        $buttons=@(Find-Control $chip ([Windows.Controls.Button]))
        if ($buttons.Count -ne 1) { throw 'Expected one remove button per attachment' }
        $buttons[0]
    }
    Wait-Until {
        $thumbnails=@(Find-Control $files.Children[2] ([Windows.Controls.Image]))
        @($thumbnails | Where-Object { $_.Source -is [Windows.Media.Imaging.BitmapSource] -and $_.Source.PixelWidth -gt 0 }).Count -eq 1
    } 'Pasted image thumbnail did not load'
    if ($env:OFFICE_CHAT_PREVIEW_SCREENSHOT) {
        $composerWindow.UpdateLayout()
        Save-Preview $composerWindow
    }

    $removeButtons[1].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
    Wait-Until { !(Field composerBusy) -and !(Field composerSaving) } 'Removal did not finish'
    if ($files.Children.Count -ne 2 -or $sources.Count -ne 2 -or
        $sources[0].Path -cne $file -or $sources[1].Path -cne $imagePath -or
        !(Find-Control $files.Children[1] ([Windows.Controls.Image]))) {
        throw 'Removing the folder did not preserve the file and image chips'
    }
    Assert-Draft
    'PASS inline file, folder and image paste, loaded thumbnail, individual removal and unsent draft'
} finally {
    if ($guard) { $guard.Stop() }
    if ($composerWindow) { $type.GetField('composerExit',$instance).SetValue($app,$true); $composerWindow.Close() }
    if($backend){$backend.Dispose()}
    [IO.Directory]::Delete($root,$true)
}
