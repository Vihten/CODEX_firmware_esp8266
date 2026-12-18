#requires -Version 5.1
param([string]$PreviewPath,[string]$HoverPath,[string]$BoardPreviewPath,[string]$Fixture,[switch]$MediaOnly,[switch]$LiveLink)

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
        if($MediaOnly){$options+='-MediaOnly'}
        if($LiveLink){$options+='-LiveLink'}
        if ($PreviewPath) { $options=@('-PreviewPath',[IO.Path]::GetFullPath($PreviewPath)) }
        if ($BoardPreviewPath) { $options+=@('-BoardPreviewPath',[IO.Path]::GetFullPath($BoardPreviewPath)) }
        if ($HoverPath) { $options+=@('-HoverPath',[IO.Path]::GetFullPath($HoverPath)) }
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
function Receive-Attachment([string[]]$filenames) {
    $id=[guid]::NewGuid().ToString()
    $batch=Join-Path $downloads 'Офісний чат'
    if ($filenames.Count -gt 1) { $batch=Join-Path $batch "Transfer $id" }
    $null=[IO.Directory]::CreateDirectory($batch)
    $files=@(foreach ($filename in $filenames) {
        $path=Join-Path $batch $filename
        [IO.File]::Copy((Join-Path $fixture $filename),$path)
        @{name=$filename;size=([IO.FileInfo]$path).Length;sha256=(Get-FileHash $path).Hash.ToLowerInvariant();path=$path;directory=$false}
    })
    Write-Json (Join-Path $mailbox "inbox/$id.json") @{id=$id;sender_id=$peer.id;sender_name=$peer.name;
        sender_fingerprint=$peer.fingerprint;text='';manifest_sha256=('a'*64);attachment=$files[0];attachments=$files}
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
function Save-Png($bitmap,$path) {
    if (!$path) { return }
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create($path)
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}
function Center($element) {
    $element.TranslatePoint([Windows.Point]::new($element.ActualWidth/2,$element.ActualHeight/2),$toast)
}
# Resizing or a late picture decode re-anchors the popup to the screen corner. Aim only once it stops moving.
function Wait-Anchored {
    $script:anchorLast=$null; $script:anchorSteady=0
    Wait-For {
        $toast.UpdateLayout()
        $now='{0},{1},{2},{3}' -f $toast.Left,$toast.Top,$toast.ActualWidth,$toast.ActualHeight
        if ($now -eq $script:anchorLast) { $script:anchorSteady++ } else { $script:anchorSteady=0 }
        $script:anchorLast=$now
        $script:anchorSteady -ge 3
    } 'Popup kept moving'
}
function Move-Pointer($point) {
    $p=$toast.PointToScreen($point)
    [Windows.Forms.Cursor]::Position=[Drawing.Point]::new([int]$p.X,[int]$p.Y)
    [Windows.Input.Mouse]::Synchronize()
}
function Hits($element) {
    $hit=$toast.InputHitTest((Center $element))
    $hit -and ($hit -eq $element -or $element.IsAncestorOf($hit))
}
# Verify the native target before injecting a desktop click.
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class ToastInput {
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X,Y; }
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
}
"@
function Click-Control($id) {
    $button=FindControl $toast $id
    $center=Center $button
    Move-Pointer $center
    Wait-For { $button.IsMouseOver -and (Hits $button) } "Cannot click $id"
    $position=[Windows.Forms.Cursor]::Position
    $point=[ToastInput+Point]::new()
    $point.X=$position.X
    $point.Y=$position.Y
    $handle=[Windows.Interop.WindowInteropHelper]::new($toast).Handle
    Check ([ToastInput]::WindowFromPoint($point) -eq $handle) "Unexpected native target for $id"
    [ToastInput]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
    [ToastInput]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
}
function Check-NoConversation {
    Check (!$type.GetField('composerWindow','Instance,NonPublic').GetValue($app)) 'Control click opened the conversation'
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
        # The resolver only requests Downloads after accepting the PNG descriptor.
        function global:Get-WpfPreviewDownloads {
            [IO.File]::WriteAllText((Join-Path $MailboxRoot 'preview-requested'),'')
            $fixtureDownloads
        }
        $global:downloadsResolver=(Get-Command Get-ChatDownloadsDirectory).ScriptBlock
        function global:Get-ChatDownloadsDirectory { & $global:downloadsResolver $fixtureDownloads }
    },$false).Invoke()
    if($bootstrap.HadErrors){throw ($bootstrap.Streams.Error -join [Environment]::NewLine)}
    $type.GetField('backend','NonPublic,Instance').SetValue($app,$rs)
    $peer=@{id='00000002';name='Marta';fingerprint='AB'*32;trusted=$true;online=$true}
    $null=[IO.Directory]::CreateDirectory((Join-Path $mailbox 'trusted'))
    Write-Json (Join-Path $mailbox 'roster.json') @{self_id='00000001';self_fingerprint='CD'*32;agents=@($peer)}
    Write-Json (Join-Path $mailbox "trusted/$($peer.id).json") $peer

    if ($MediaOnly) {
        Add-Type -AssemblyName System.Web.Extensions
        $flags=[Reflection.BindingFlags]'Instance,NonPublic'
        $serializer=[Web.Script.Serialization.JavaScriptSerializer]::new()
        $entryType=$type.GetNestedType('JournalEntry',[Reflection.BindingFlags]::NonPublic)
        function Close-FixtureToast {
            $toast.Close()
            Wait-For { !$toast.IsVisible } 'Toast still visible'
        }
        function Check-Media {
            Wait-For {
                $img=FindControl $toast 'InlineImagePreview'
                $img.IsVisible -and $img.Source -and $img.ActualHeight -gt 0 -and $toast.Content.Opacity -eq 1
            } 'Media did not render'
        }
        New-Swatch 'photo.png' '#1E8279' '#F3BC65'
        $toast=Receive-Attachment 'photo.png'
        Check-Media
        $toast.UpdateLayout()
        $file=Get-ChildItem "$mailbox/seen" -File | Select-Object -First 1
        $row=@{id=$file.BaseName;sender_name='Колега';text='';items=@(@{key='0';name='photo.png';kind='file'})}
        function Make-Entry($row) {
            $data=$serializer.DeserializeObject(($row | ConvertTo-Json -Depth 5))
            [Activator]::CreateInstance($entryType,[object[]]@($data))
        }
        function Show-QuietUrgent($row) {
            $banner=$type.GetMethod('BuildUrgentBanner',$flags).Invoke($app,@((Make-Entry $row)))
            $banner.ShowActivated=$false
            $banner.ShowInTaskbar=$false
            $banner.Show()
            $banner
        }
        Check (!(FindControl $toast 'AttachmentName').IsVisible) 'Photo still has file caption'
        Close-FixtureToast
        # Only the verified receiver cache can supply the next presentation.
        $downloaded=Join-Path $downloads 'Офісний чат/photo.png'
        [IO.File]::Move($downloaded,(Join-Path $fixture 'moved-photo.png'))
        $type.GetMethod('ShowInboxToast',$flags).Invoke($app,@((Make-Entry $row)))
        $toast=$type.GetField('inboxToast',$flags).GetValue($app)
        Check-Media
        Close-FixtureToast
        $toast=Show-QuietUrgent $row
        Check-Media
        Close-FixtureToast
        $bitmap=[Drawing.Bitmap]::new(80,64)
        try {$bitmap.Save("$fixture/clip.gif",[Drawing.Imaging.ImageFormat]::Gif)} finally {$bitmap.Dispose()}
        $toast=Receive-Attachment 'clip.gif'
        Check-Media
        Close-FixtureToast
        New-Swatch 'second.png' '#1E8279' '#F3BC65'
        $toast=Receive-Attachment @('second.png','clip.gif')
        Check-Media
        Close-FixtureToast
        $row=@{id=[guid]::NewGuid().ToString();sender_name='Колега';text='https://example.org:8443/info'}
        if($LiveLink){$row.text='https://github.com/'}
        foreach($urgent in $false,$true) {
            if($urgent){$toast=Show-QuietUrgent $row; $key='UrgentLinkPreview'}
            else {
                $type.GetMethod('ShowInboxToast',$flags).Invoke($app,@((Make-Entry $row)))
                $toast=$type.GetField('inboxToast',$flags).GetValue($app)
                $key='ToastLinkPreview'
            }
            Wait-For { (FindControl $toast $key).IsVisible -and $toast.Content.Opacity -eq 1 } 'Missing notification link'
            $link=FindControl $toast $key
            if($LiveLink) {
                Wait-For { $link.Child.Content.Children[0].Background.ImageSource.PixelWidth -gt 0 } 'Missing remote thumbnail'
                $toast.UpdateLayout()
                Save-Png (Capture) "$fixture/$key.png"
            }
            Close-FixtureToast
        }
        'PASS photo, urgent photo, GIF, two attachments, standard and urgent link previews'
        return
    }
    $savedPointer=[Windows.Forms.Cursor]::Position
    [IO.File]::WriteAllText((Join-Path $fixture 'broken.png'),'Invalid PNG payload')
    [IO.File]::WriteAllText((Join-Path $fixture 'notes.txt'),'File fallback')
    foreach ($filename in 'notes.txt','broken.png') {
        $toast=Receive-Attachment $filename
        Wait-For { $toast.Content.Opacity -eq 1 } 'Fallback popup did not settle'
        if ($filename -eq 'broken.png') {
            $workers=$type.GetField('previewWorkers','NonPublic,Static').GetValue($null)
            Wait-For {
                [IO.File]::Exists((Join-Path $mailbox 'preview-requested')) -and $workers.CurrentCount -eq 2
            } 'Corrupt PNG did not complete the production preview attempt'
            Check (!(FindControl $toast 'InlineImagePreview').IsVisible) 'Broken PNG displayed an image'
        }
        $label=FindControl $toast 'AttachmentName'
        Check ($label.IsVisible -and $label.Text.Replace([string][char]0x200B,'') -ceq $filename) 'File fallback lost its filename'
        foreach ($id in 'FileGlyph','AttachmentSize','OpenAttachment','RevealAttachment','ToastReply') {
            Check ((FindControl $toast $id).IsVisible) "File fallback lost $id"
        }
        $toast.Close()
        Wait-For { !$toast.IsVisible } 'File popup did not close'
    }
    New-Swatch 'palette.png' '#1E8279' '#F3BC65'
    $toast=Receive-Attachment 'palette.png'
    Wait-For {
        $img=FindControl $toast 'InlineImagePreview'
        $toast.Content.Opacity -eq 1 -and $img.IsVisible -and $img.Source -and $img.ActualWidth -gt 0
    } 'Incoming PNG did not render in the popup'
    $image=FindControl $toast 'InlineImagePreview'
    $reply=FindControl $toast 'ToastReply'
    foreach ($id in 'AttachmentName','FileGlyph','AttachmentSize') {
        Check (!(FindControl $toast $id).IsVisible) "Decoded image still shows $id"
    }
    $rail=FindControl $toast 'ToastActions'
    $buttons=@('ToastClose','RevealAttachment','CopyAttachment' | ForEach-Object { FindControl $toast $_ })
    Move-Pointer ([Windows.Point]::new(-32,-32))
    Wait-For { !$toast.IsMouseOver -and $rail.Opacity -eq 0 -and $reply.Opacity -eq 0 } 'Rail or reply visible at rest'
    Check (!(Hits $reply)) 'Hidden reply intercepts input'
    foreach ($button in $buttons) {
        Check ($button -and !(Hits $button)) 'Idle rail has a missing button or intercepts input'
    }
    foreach ($width in 320,260) {
        $toast.Width=$width
        Wait-For { [math]::Abs($toast.ActualWidth-$width) -lt 1 } "Popup did not resize to $width"
        $toast.UpdateLayout()
        $picture=Bounds $image
        $action=Bounds $reply
        # The hidden rail no longer reserves a column: the picture spans the card's content width.
        Check ($picture.Width -ge ($toast.Content.ActualWidth-20-24)*0.95) "Image does not fill the popup at width $width"
        $bounds=[Windows.Rect]::new($toast.Content.RenderSize)
        # The reply key floats over the picture's bottom-right corner, inside the card.
        # Bounds include the hidden key's small entry offset, so allow it below the corner by that much.
        Check ($bounds.Contains($picture) -and $bounds.Contains($action) -and $action.Left -gt $picture.Left+$picture.Width/2 -and
            $action.Top -gt $picture.Top+$picture.Height/2 -and [math]::Abs($action.Right-$picture.Right) -le 12 -and
            [math]::Abs($action.Bottom-$picture.Bottom) -le 12) "Image or reply clipped at width $width (image $picture, reply $action)"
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
    $toast.Width=320
    Wait-For { $toast.ActualWidth -eq 320 } 'Default width did not restore'
    Wait-Anchored
    Save-Png $preview $PreviewPath
    foreach ($target in (FindControl $toast 'ToastSender'),$image,$reply) {
        Move-Pointer (Center $target)
        Wait-For { $target.IsMouseOver -and !$rail.IsMouseOver -and $rail.Opacity -eq 1 -and $reply.Opacity -eq 1 } 'Hover outside rail did not reveal actions'
    }
    $lastBottom=0
    foreach ($button in $buttons) {
        $box=Bounds $button
        $picture=Bounds $image
        Check ((Hits $button) -and $box.Top -ge $lastBottom -and $box.Right -ge $picture.Right-1 -and
            $box.Left -gt $picture.Left+$picture.Width/2) 'Incorrect action rail order, position or hit target'
        $lastBottom=$box.Bottom
    }
    Move-Pointer (Center $image)
    Wait-For { $image.IsMouseOver } 'Image hover lost'
    Save-Png (Capture) $HoverPath
    Move-Pointer ([Windows.Point]::new(-32,-32))
    Wait-For { $rail.Opacity -eq 0 } 'Leaving popup did not hide actions'
    [void]$toast.Activate()
    [void](FindControl $toast 'ToastSender').Focus()
    $next=[Windows.Input.TraversalRequest]::new([Windows.Input.FocusNavigationDirection]::Next)
    $visited=@()
    for ($i=0;$i -lt 20 -and $visited.Count -lt 3;$i++) {
        $current=[Windows.Input.Keyboard]::FocusedElement
        Check ($current -and $current.MoveFocus($next)) 'Keyboard navigation stopped before reaching rail'
        $focused=[Windows.Input.Keyboard]::FocusedElement
        if ($buttons -contains $focused) {
            Check (!$toast.IsMouseOver -and $rail.Opacity -eq 1) 'Keyboard focus failed to reveal actions'
            $visited+=[Windows.Automation.AutomationProperties]::GetAutomationId($focused)
        }
    }
    Check (($visited -join ',') -ceq 'ToastClose,RevealAttachment,CopyAttachment') 'Incorrect keyboard traversal order'
    Click-Control 'ToastReply'
    Wait-For { (FindControl $toast 'ReplyText').IsKeyboardFocused } 'Reply click did not focus the inline editor'
    Check-NoConversation
    Click-Control 'ToastClose'
    Wait-For { !$toast.IsVisible } 'Close click did not dismiss popup'
    Check-NoConversation

    # Both attachment commands open an item chooser on a multi-file delivery.
    $toast=Receive-Attachment @('palette.png','notes.txt')
    # The popup grows and re-anchors once the picture decodes. Point at it only after it has settled.
    Wait-For {
        $img=FindControl $toast 'InlineImagePreview'
        $img -and $img.IsVisible -and $img.Source -and $img.ActualWidth -gt 0
    } 'Multi-file picture did not render'
    Wait-For { $toast.Content.Opacity -eq 1 } 'Multi-file popup did not settle'
    Wait-Anchored
    foreach ($id in 'RevealAttachment','CopyAttachment') {
        Move-Pointer (Center (FindControl $toast 'ToastSender'))
        Wait-For { (FindControl $toast 'ToastActions').IsHitTestVisible } 'Multi-file rail did not appear'
        Click-Control $id
        $menu=$null
        Wait-For {
            foreach ($source in [Windows.PresentationSource]::CurrentSources) {
                $node=$source.RootVisual
                if ($node -and $node.GetType().Name -eq 'PopupRoot') {
                    $candidate=[Windows.LogicalTreeHelper]::GetParent($node)
                    if ($candidate.Child -is [Windows.Controls.ContextMenu]) { $script:menu=$candidate.Child }
                }
            }
            $menu -and $menu.IsOpen
        } "$id did not open its chooser"
        $names=@($menu.Items | ForEach-Object { [Windows.Automation.AutomationProperties]::GetName($_) })
        Check (($names -join ',') -ceq 'palette.png,notes.txt') "$id lost attachment identity"
        Check ($menu.PlacementTarget -eq (FindControl $toast $id) -and $menu.Items.Count -eq 2) "$id opened the wrong chooser"
        Check ($toast.IsVisible) "$id dismissed the popup"
        Check-NoConversation
        $menu.IsOpen=$false
    }
    $toast.Close()
    $sep=[string][char]0x2063
    $noticeId=[guid]::NewGuid().ToString()
    Write-Json (Join-Path $mailbox "inbox/$noticeId.json") @{id=$noticeId;sender_id=$peer.id;sender_name=$peer.name;
        sender_fingerprint=$peer.fingerprint;text=($sep+'⟦b⟧'+$sep+'Зверніть увагу на табло')}
    $app.PollInbox()
    $toast=$type.GetField('inboxToast','Instance,NonPublic').GetValue($app)
    $toast.UpdateLayout()
    Check ($toast.Title -ceq 'Зверніть увагу на табло' -and $toast.ActualHeight -lt 110) 'Board notice must be compact'
    Check ((FindControl $toast 'BoardNoticeTitle').Text -ceq $toast.Title) 'Missing generic board notice'
    Check (!(FindControl $toast 'ToastSender') -and !(FindControl $toast 'ToastReply')) 'Board notice exposed sender controls'
    Check-NoConversation
    if ($BoardPreviewPath) { Wait-For { $toast.Content.Opacity -eq 1 } 'Notice did not settle'; Save-Png (Capture) $BoardPreviewPath }
    $toast.Close()
    $probe=[PowerShell]::Create()
    try {
        $probe.Runspace=$rs
        $null=$probe.AddScript({param($id) @((Get-WpfJournal).messages | Where-Object id -ceq $id).Count }).AddArgument($noticeId)
        $result=@($probe.Invoke())
        Check (!$probe.HadErrors -and $result.Count -eq 1 -and $result[0] -eq 0) 'Board notice leaked into history'
        Check (!(Test-Path (Join-Path $mailbox "unread/$noticeId.json"))) 'Notice added an unread badge'
    } finally { $probe.Dispose() }
    'PASS compact board notice without message copy or unread ticket'
    'PASS image metadata, corrupt fallback, rendered pixels, resize, idle and hover hits, keyboard traversal and independent clicks'
} finally {
    if ($toast -and $toast.IsVisible) { $toast.Close() }
    if ($savedPointer) { [Windows.Forms.Cursor]::Position=$savedPointer }
    if ($bootstrap) { $bootstrap.Dispose() }
    if ($rs) { $rs.Dispose() }
}
