#requires -Version 5.1
param([string]$PreviewPath,[string]$Fixture)

$ErrorActionPreference='Stop'
if (!$Fixture) {
    $stage=[IO.Directory]::CreateDirectory((Join-Path $env:TEMP ('toast-png-'+[guid]::NewGuid()))).FullName
    try {
        & "$PSScriptRoot/wpf/build.ps1" -OutputDirectory $stage -CompactWallpaper
        $wrapper=[IO.File]::ReadAllText((Join-Path $stage 'agent_chat_ui.ps1'))
        $encoded=[regex]::Match($wrapper,'\$packedExe = ''([A-Za-z0-9+/=]+)''').Groups[1].Value
        if (!$encoded) { throw 'Missing packed WPF executable' }
        [IO.File]::WriteAllBytes((Join-Path $stage 'OfficeChat.exe'),[Convert]::FromBase64String($encoded))
        $options=@()
        if ($PreviewPath) { $options=@('-PreviewPath',[IO.Path]::GetFullPath($PreviewPath)) }
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -Fixture $stage @options
        if ($LASTEXITCODE) { throw "Toast PNG fixture failed ($LASTEXITCODE)" }
    } finally { [IO.Directory]::Delete($stage,$true) }
    return
}

Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Drawing,System.Windows.Forms
$dispatcher=[Windows.Threading.Dispatcher]::CurrentDispatcher
[Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new($dispatcher))
function Wait-For([scriptblock]$condition,$message) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $frame=[Windows.Threading.DispatcherFrame]::new()
        $null=$dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{$frame.Continue=$false})
        [Windows.Threading.Dispatcher]::PushFrame($frame)
        if (& $condition) { return }
        Start-Sleep -Milliseconds 20
    } while ($clock.Elapsed.TotalSeconds -lt 12)
    throw $message
}
function Check($condition,$message) { if (!$condition) { throw $message } }
function FindControl($element,[string]$id) {
    if([Windows.Automation.AutomationProperties]::GetAutomationId($element) -eq $id){ return $element }
    for($i=0;$i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($element);$i++){
        $found=FindControl ([Windows.Media.VisualTreeHelper]::GetChild($element,$i)) $id
        if($found){return $found}
    }
}
function New-Swatch($name,$left,$right) {
    $bitmap=[Drawing.Bitmap]::new(180,80)
    $graphics=[Drawing.Graphics]::FromImage($bitmap)
    $brush=[Drawing.SolidBrush]::new([Drawing.ColorTranslator]::FromHtml($right))
    try {
        $graphics.Clear([Drawing.ColorTranslator]::FromHtml($left))
        $graphics.FillRectangle($brush,90,0,90,80)
        $bitmap.Save((Join-Path $Fixture $name),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $brush.Dispose(); $graphics.Dispose(); $bitmap.Dispose() }
}
function Write-Json($path,$data) {
    [IO.File]::WriteAllText($path,($data | ConvertTo-Json -Depth 6))
}
function Receive-Attachment($filename) {
    $id=[guid]::NewGuid().ToString()
    $batch=Join-Path $downloads 'Офісний чат'
    $null=[IO.Directory]::CreateDirectory($batch)
    $path=Join-Path $batch $filename
    [IO.File]::Copy((Join-Path $fixture $filename),$path)
    $file=@{name=$filename;size=([IO.FileInfo]$path).Length;sha256=(Get-FileHash $path).Hash.ToLowerInvariant();path=$path;directory=$false}
    Write-Json (Join-Path $mailbox "inbox/$id.json") @{id=$id;sender_id=$peer.id;sender_name=$peer.name;
        sender_fingerprint=$peer.fingerprint;text='';manifest_sha256=('a'*64);attachment=$file;attachments=@($file)}
    $app.PollInbox()
    $window=$type.GetField('inboxToast','Instance,NonPublic').GetValue($app)
    Check ($window.IsVisible -and [IO.File]::Exists((Join-Path $mailbox "seen/$id.json"))) 'Incoming popup was not shown and acknowledged'
    Check (!$type.GetField('composerWindow','Instance,NonPublic').GetValue($app)) 'Chat opened while receiving attachment'
    $window.UpdateLayout()
    return $window
}
function Bounds($control) {
    Check ($control.IsVisible -and $control.ActualWidth -gt 0 -and $control.ActualHeight -gt 0) 'Expected visible, measured control'
    $control.TransformToAncestor($toast.Content).TransformBounds([Windows.Rect]::new($control.RenderSize))
}
function Capture {
    $root=$toast
    $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new([int][math]::Ceiling($root.ActualWidth),
        [int][math]::Ceiling($root.ActualHeight),96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($root)
    return $bitmap
}
function Check-Pixel($bitmap,$rect,$fraction,$expected) {
    $pixel=[byte[]]::new(4)
    $x=[int]($rect.Left+$rect.Width*$fraction)
    $y=[int]($rect.Top+$rect.Height/2)
    $bitmap.CopyPixels([Windows.Int32Rect]::new($x,$y,1,1),$pixel,4,0)
    $rgb='{0:X2}{1:X2}{2:X2}' -f $pixel[2],$pixel[1],$pixel[0]
    Check ($rgb -ceq $expected) "Expected rendered popup pixel $expected at ($x,$y), saw $rgb"
}
try {
    $asm=[Reflection.Assembly]::LoadFrom((Join-Path $fixture 'OfficeChat.exe'))
    $type=$asm.GetType('OfficeChat.ChatApp')
    $app=[Activator]::CreateInstance($type,$true)
    $mailbox=Join-Path $fixture 'mailbox'
    $downloads=Join-Path $fixture 'Downloads'
    $app.Root=$mailbox
    $rs=[RunspaceFactory]::CreateRunspace()
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('InstallDirectory',$PSScriptRoot)
    $rs.SessionStateProxy.SetVariable('MailboxRoot',$mailbox)
    $rs.SessionStateProxy.SetVariable('fixtureDownloads',$downloads)
    $bootstrap=[PowerShell]::Create()
    $bootstrap.Runspace=$rs
    $null=$bootstrap.AddScript({
        $ErrorActionPreference='Stop'
        . (Join-Path $InstallDirectory 'agent_chat_ui.ps1') -MailboxRoot $MailboxRoot
        . (Join-Path $InstallDirectory 'wpf/Bridge.ps1')
        Initialize-ChatMailbox $MailboxRoot
        # Redirect only the Downloads location through the production resolver's fixture argument.
        function global:Get-WpfPreviewDownloads { $fixtureDownloads }
        $global:downloadsResolver=(Get-Command Get-ChatDownloadsDirectory).ScriptBlock
        function global:Get-ChatDownloadsDirectory { & $global:downloadsResolver $fixtureDownloads }
    },$false).Invoke()
    if($bootstrap.HadErrors){throw ($bootstrap.Streams.Error -join [Environment]::NewLine)}
    $type.GetField('backend','NonPublic,Instance').SetValue($app,$rs)
    $peer=@{id='00000002';name='Marta';fingerprint='AB'*32;trusted=$true;online=$true}
    $null=[IO.Directory]::CreateDirectory((Join-Path $mailbox 'trusted'))
    Write-Json (Join-Path $mailbox 'roster.json') @{self_id='00000001';self_fingerprint='CD'*32;agents=@($peer)}
    Write-Json (Join-Path $mailbox "trusted/$($peer.id).json") $peer

    [IO.File]::WriteAllText((Join-Path $fixture 'notes.txt'),'File fallback')
    $toast=Receive-Attachment 'notes.txt'
    $label=FindControl $toast 'AttachmentName'
    Check ($label.IsVisible -and $label.Text.Replace([string][char]0x200B,'') -ceq 'notes.txt') 'File fallback lost its filename'
    foreach ($id in 'OpenAttachment','RevealAttachment','ToastReply') {
        Check ((FindControl $toast $id).IsVisible) "File fallback lost $id"
    }
    $toast.Close()

    Wait-For { !$toast.IsVisible } 'File popup did not close'
    New-Swatch 'palette.png' '#1E8279' '#F3BC65'
    $toast=Receive-Attachment 'palette.png'
    Wait-For {
        $img=FindControl $toast 'InlineImagePreview'
        $toast.Content.Opacity -eq 1 -and $img.IsVisible -and $img.Source -and $img.ActualWidth -gt 0
    } 'Incoming PNG did not render in the popup'
    $image=FindControl $toast 'InlineImagePreview'
    $reply=FindControl $toast 'ToastReply'
    foreach ($width in 320,260) {
        $toast.Width=$width
        Wait-For { [math]::Abs($toast.ActualWidth-$width) -lt 1 } "Popup did not resize to $width"
        $toast.UpdateLayout()
        $picture=Bounds $image
        $action=Bounds $reply
        $bounds=[Windows.Rect]::new($toast.Content.RenderSize)
        Check ($bounds.Contains($picture) -and $bounds.Contains($action) -and $picture.Bottom -le $action.Top) "Image or reply clipped at width $width"
        $hwnd=[Windows.Interop.WindowInteropHelper]::new($toast).Handle
        $work=[Windows.Forms.Screen]::FromHandle($hwnd).WorkingArea
        $origin=$toast.PointToScreen([Windows.Point]::new(0,0))
        $end=$toast.PointToScreen($bounds.BottomRight)
        Check ($origin.X -ge $work.Left -and $origin.Y -ge $work.Top -and $end.X -le $work.Right+1 -and $end.Y -le $work.Bottom+1) "Popup outside monitor work area at width $width"
        $renderedPicture=$image.TransformToAncestor($toast).TransformBounds([Windows.Rect]::new($image.RenderSize))
        $bitmap=Capture
        Check-Pixel $bitmap $renderedPicture 0.25 '1E8279'
        Check-Pixel $bitmap $renderedPicture 0.75 'F3BC65'
        if ($width -eq 320) { $preview=$bitmap }
    }
    if ($PreviewPath) {
        $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($preview))
        $stream=[IO.File]::Create($PreviewPath)
        try { $encoder.Save($stream) } finally { $stream.Dispose() }
    }
    'PASS incoming popup PNG pixels, reply, resized bounds and file fallback with chat closed'
} finally {
    if ($toast -and $toast.IsVisible) { $toast.Close() }
    if ($bootstrap) { $bootstrap.Dispose() }
    if ($rs) { $rs.Dispose() }
}
