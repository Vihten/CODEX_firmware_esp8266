#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestExe,[string]$ScreenshotDirectory)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$app.Root=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('upload-size-'+[guid]::NewGuid()))).FullName
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
function Field($name) {$type.GetField($name,$flags).GetValue($app)}
function Invoke-Composer($name,[object[]]$parameters=@()) {
    $type.GetMethod($name,$flags).Invoke($app,$parameters)
}
function Check($condition,$reason) {if (!$condition) {throw $reason}}
$serializer=[Web.Script.Serialization.JavaScriptSerializer]::new()
function Data($value) {$serializer.DeserializeObject(($value | ConvertTo-Json -Depth 8 -Compress))}
function Capture($surface,$name) {
    # Pump background timers as well as composition frames.
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $surface.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
        Start-Sleep -Milliseconds 16
    } while ($clock.ElapsedMilliseconds -lt 450)
    $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new([int]$surface.ActualWidth,[int]$surface.ActualHeight,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($surface)
    if (!$ScreenshotDirectory) {return}
    [void][IO.Directory]::CreateDirectory($ScreenshotDirectory)
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $ScreenshotDirectory $name))
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}
try {
    Invoke-Composer BuildComposer
    $type.GetField('threadLoading',$flags).SetValue($app,$true)
    $window=Field composerWindow
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    $window.ShowInTaskbar=$false
    $window.ShowActivated=$false
    $window.Width=900
    $window.Show()
    $now=[DateTimeOffset]::UtcNow
    $week=$type.GetMethod('AiMonday',[Reflection.BindingFlags]'NonPublic,Static').Invoke($null,@($now)).ToString('yyyyMMdd')
    $t=$now.ToUnixTimeSeconds()
    $people=@('Влад','Олексій','Дімасік','Саша','Микола','Олег')
    $seats=@(foreach($i in 1..6){
        $id=$i.ToString('X8')
        $stats="$week,$(56000000*$i),$(2300000*(7-$i)),$(1570000014L*$i),650009992,38,59,$t"
        if($i -eq 4){$stats=''}
        if($i -eq 3){$stats="$week,0,-1,1000000,-1,-1,-1,$t"}
        @{id=$id;name=$people[$i-1];fingerprint=('AB'*32);enabled=($i -ne 2);status='У мережі';ai_stats=$stats}
    })
    $roster=@{ready=$true;self_id=$seats[1].id;seats=$seats;map_seats=$seats}
    Invoke-Composer ApplyComposerRoster @((Data $roster))
    Invoke-Composer SetOfficeView @($true)
    $window.UpdateLayout()
    $editor=Field composerText
    $slot=$editor.Parent
    foreach($width in 1220,900,640) {
        $window.Width=$width
        $window.UpdateLayout()
        $before=$slot.RenderSize
        $name=if ($width -eq 900) {'plan.png'} else {('document-'*17)+'image.png'}
        Invoke-Composer PlayUploadSent @($name)
        $window.UpdateLayout()
        $hostPanel=$slot.Children[$slot.Children.Count-1]
        Check ($hostPanel -is [Windows.Controls.Canvas]) 'Missing overlay (check Windows animation settings)'
        $view=$hostPanel.Children[0]
        Check ($slot.RenderSize -eq $before) 'Upload changed editor layout'
        Check ($view.ActualWidth -le 252 -and $view.ActualHeight -le 38 -and $view.ActualWidth -le $slot.ActualWidth) 'Upload overflow'
        "Window $width editor $before overlay $($view.RenderSize)"
        Capture (Field composerFieldFrame) "field-$width.png"
        Capture (Field composerFieldFrame) "send-$width.png"
        if($width -eq 1220) {
            $window.Width=630
            $window.UpdateLayout()
            Capture (Field composerFieldFrame) 'resize.png'
            Check ($view.ActualWidth -le $slot.ActualWidth) 'Resize overflow'
        }
    }
    Check (@($slot.Children | Where-Object {$_ -is [Windows.Controls.Canvas] -and $_.Children[0] -is [Windows.Controls.Viewbox]}).Count -eq 1) 'Overlapping animations'
    $editor.Text='next'
    Check ($null -eq (Field dismissUpload)) 'Typing did not dismiss'
    $editor.Text=''
    Invoke-Composer PlayUploadSent @('test.zip')
    foreach ($i in 1..6) {Capture (Field composerFieldFrame) "phase-$i.png"}
    Check ($null -eq (Field dismissUpload) -and (Field composerHint).Opacity -eq 1) 'Animation failed to clean up'
    'PASS compact upload, resize, replacement, typing and completion'
} finally {
    $type.GetField('composerExit',$flags).SetValue($app,$true)
    if($window){$window.Close()}
    [IO.Directory]::Delete($app.Root,$true)
}
