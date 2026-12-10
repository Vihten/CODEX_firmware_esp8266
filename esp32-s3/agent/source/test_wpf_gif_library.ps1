#requires -Version 5.1
param([Parameter(Mandatory)][string]$PackageDirectory,[switch]$LiveCommons)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$stage=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('office-gif-test-'+[guid]::NewGuid()))).FullName
$popup=$null
$window=$null
try {
    $wrapper=[IO.File]::ReadAllText((Join-Path $PackageDirectory 'agent_chat_ui.ps1'))
    $match=[regex]::Match($wrapper,'\$packedExe = ''([A-Za-z0-9+/=]+)''')
    if (!$match.Success) { throw 'Missing packed chat' }
    $exe=Join-Path $stage 'OfficeChat.exe'
    [IO.File]::WriteAllBytes($exe,[Convert]::FromBase64String($match.Groups[1].Value))
    $assembly=[Reflection.Assembly]::Load([IO.File]::ReadAllBytes($exe))
    $type=$assembly.GetType('OfficeChat.ChatApp',$true)
    $flags=[Reflection.BindingFlags]'NonPublic,Static'
    $app=[Activator]::CreateInstance($type)
    $app.Root=$stage
    $env:OFFICECHAT_GIPHY_KEY=$null
    $items=$type.GetMethod('FindBundledGifs',$flags).Invoke($null,@(''))
    if ($items.Count -ne 15) { throw 'Bundled GIF catalog is incomplete' }
    $fileInfo=@{mime='image/gif';duration=1.2;size=100000;url='https://upload.wikimedia.org/wikipedia/commons/test.gif';
        extmetadata=@{LicenseShortName=@{value='CC0'}}}
    $static=@{}+$fileInfo
    $static.Remove('duration')
    $restricted=@{}+$fileInfo
    $restricted.extmetadata=@{LicenseShortName=@{value='CC BY 4.0'}}
    $foreign=@{}+$fileInfo
    $foreign.url='https://example.com/wikipedia/commons/test.gif'
    $json=@{query=@{pages=@(
        @{pageid=1;title='File:Valid.gif';imageinfo=@($fileInfo)}
        @{pageid=2;title='File:Static.gif';imageinfo=@($static)}
        @{pageid=3;title='File:Byline required.gif';imageinfo=@($restricted)}
        @{pageid=4;title='File:Foreign.gif';imageinfo=@($foreign)}
    )}}|ConvertTo-Json -Depth 8 -Compress
    $parsed=$type.GetMethod('ParseCommonsGifs',$flags).Invoke($null,@($json.psobject.BaseObject))
    if ($parsed.Count -ne 1 -or $parsed[0].Title -cne 'Valid') { throw 'Commons search accepted an unsupported result' }
    foreach ($item in $items) {
        $preview=$type.GetMethod('PreviewBundledGif',$flags).Invoke($null,@($item))
        if ($preview.Frames.Count -lt 2) { throw "Invalid animation: $($item.Title)" }
        $arguments=[object[]]@($stage,$item)
        $file=$type.GetMethod('SaveBundledGif',$flags).Invoke($null,$arguments)
        if ($file -cne $type.GetMethod('SaveBundledGif',$flags).Invoke($null,$arguments)) { throw 'GIF attachment path changed' }
        $stream=[IO.File]::OpenRead($file)
        try {
            $history=$type.GetMethod('DecodeHistoryGif',$flags).Invoke($null,@($stream,560))
            if ($history.Frames.Count -lt 2) { throw "GIF cannot play in history: $file" }
        } finally { $stream.Dispose() }
    }
    [Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new())
    $window=[Windows.Window]::new()
    $window.Width=470
    $window.Height=100
    $window.Top=540
    $anchor=[Windows.Controls.Button]::new()
    $anchor.Content='GIF'
    $window.Content=$anchor
    $window.Show()
    $popup=$type.GetMethod('BuildGifPanel',[Reflection.BindingFlags]'NonPublic,Instance').Invoke($app,@($anchor))
    $popup.IsOpen=$true
    $stack=$popup.Child.Children[0].Child.Children[1]
    $tiles=$stack.Children[2].Child.Content
    function Wait-Picker([scriptblock]$condition) {
        $timer=[Diagnostics.Stopwatch]::StartNew()
        while ($timer.Elapsed.TotalSeconds -lt 20) {
            [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{},'Background')
            if (& $condition) { return }
            Start-Sleep -Milliseconds 15
        }
        throw 'GIF picker timed out'
    }
    $labels=@($items | ForEach-Object Title)
    Wait-Picker {
        @($tiles.Children | Where-Object {$_.IsEnabled -and [Windows.Automation.AutomationProperties]::GetName($_) -cin $labels}).Count -eq 15
    }
    if ($LiveCommons) {
        Wait-Picker { @($tiles.Children | Where-Object {$_.IsEnabled -and [Windows.Automation.AutomationProperties]::GetName($_) -ceq 'Dog galloping'}).Count -eq 1 }
        $token=[Threading.CancellationToken]::None
        $dogQuery=-join [char[]]@(0x441,0x43e,0x431,0x430,0x43a,0x430)
        $found=$type.GetMethod('SearchCommonsGifs',$flags).Invoke($null,@($dogQuery,$token.psobject.BaseObject))
        if ($found.Count -lt 1) { throw 'Live Commons search produced no animated GIFs' }
        $actual=@($found | Where-Object Title -CEQ 'Dog galloping')[0]
        if (!$actual) { throw 'Live search omitted the test GIF' }
        $file=$type.GetMethod('SaveCommonsGif',$flags).Invoke($null,@($stage,$actual.psobject.BaseObject))
        if (!(Test-Path -LiteralPath $file) -or [IO.Path]::GetExtension($file) -ne '.gif') { throw 'Commons GIF was not saved as an attachment' }
    }
    $stack.Children[0].Child.Children[0].Text='rocket'
    $matchItem=@($items | Where-Object Id -CEQ 'rocket')[0]
    Wait-Picker {
        $local=@($tiles.Children | Where-Object {[Windows.Automation.AutomationProperties]::GetName($_) -cin $labels})
        $local.Count -eq 1 -and $local[0].IsEnabled -and [Windows.Automation.AutomationProperties]::GetName($local[0]) -ceq $matchItem.Title
    }
    $popup.IsOpen=$false
    Wait-Picker { $tiles.Children.Count -eq 0 }
    'PASS GIF picker, attachment files, animated history and popup cleanup without GIPHY'
    if ($LiveCommons) { 'PASS live Wikimedia Commons preview, Ukrainian search and GIF download without a key' }
} finally {
    if ($popup) { $popup.IsOpen=$false }
    if ($window) { $window.Close() }
    [IO.Directory]::Delete($stage,$true)
}
