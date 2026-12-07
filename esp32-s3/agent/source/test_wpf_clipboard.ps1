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
    $data=New-Object Windows.DataObject
    $data.SetData([Windows.DataFormats]::FileDrop,[string[]]@($saved,$root),$false)
    $paste.Invoke($app,@($data.PSObject.BaseObject))
    Wait-Sources 2
    if($sources[0].Path -cne $saved -or $sources[1].Kind -ne 'folder'){throw 'Clipboard file list lost order or folder'}
    $data=New-Object Windows.DataObject
    $data.SetData('PNG',$bytes,$false)
    $paste.Invoke($app,@($data.PSObject.BaseObject))
    Wait-Sources 3
    if(![IO.File]::Exists($sources[2].Path)){throw 'Missing clipboard attachment'}
    'PASS Explorer files/folders, browser PNG stream, PNG bytes, bitmap, draft attachments and image deduplication'
} finally {
    if($backend){$backend.Dispose()}
    [IO.Directory]::Delete($root,$true)
}
