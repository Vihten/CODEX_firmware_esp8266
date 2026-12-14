#requires -Version 5.1
param([string]$PreviewPath,[string]$Fixture,[string]$GifFixture)

$ErrorActionPreference='Stop'
if (!$Fixture) {
    $stage=[IO.Directory]::CreateDirectory((Join-Path $env:TEMP ('inline-png-'+[guid]::NewGuid()))).FullName
    try {
        & "$PSScriptRoot/wpf/build.ps1" -OutputDirectory $stage -CompactWallpaper
        $wrapper=[IO.File]::ReadAllText((Join-Path $stage 'agent_chat_ui.ps1'))
        $encoded=[regex]::Match($wrapper,'\$packedExe = ''([A-Za-z0-9+/=]+)''').Groups[1].Value
        if (!$encoded) { throw 'Missing packed WPF executable' }
        [IO.File]::WriteAllBytes((Join-Path $stage 'OfficeChat.exe'),[Convert]::FromBase64String($encoded))
        $options=@()
        if ($PreviewPath) { $options=@('-PreviewPath',[IO.Path]::GetFullPath($PreviewPath)) }
        if ($GifFixture) { $options+=@('-GifFixture',[IO.Path]::GetFullPath($GifFixture)) }
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -Fixture $stage @options
        if ($LASTEXITCODE) { throw "Inline PNG fixture failed ($LASTEXITCODE)" }
    } finally { [IO.Directory]::Delete($stage,$true) }
    return
}

Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Drawing,System.Web.Extensions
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
function ById($node,$id,[switch]$All) {
    if (!$node) { return }
    if ([Windows.Automation.AutomationProperties]::GetAutomationId($node) -ceq $id) { return $node }
    for ($i=0;$i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($node);$i++) {
        $found=ById ([Windows.Media.VisualTreeHelper]::GetChild($node,$i)) $id -All:$All
        if ($found) { if (!$All) { return $found }; $found }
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
function New-Row($name,$peer,[bool]$outgoing,$order,$caption) {
    $id=[guid]::NewGuid().ToString()
    if ($outgoing) { $id="sent-$id" }
    @{id=$id;conversation_id=$peer;outgoing=$outgoing;sender_name='Олексій';text=$caption;
      received=[DateTimeOffset]::Now.Date.AddHours(9).AddMinutes($order).ToString('o')
      items=@(@{name=$name;key='0';kind='file'})}
}
function Render-Pane {
    $window.UpdateLayout()
    $image=[Windows.Media.Imaging.RenderTargetBitmap]::new([int][math]::Ceiling($surface.ActualWidth),
        [int][math]::Ceiling($surface.ActualHeight),96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $image.Render($surface)
    return $image
}
function Check-Pixels($snapshot,$image,$left,$right) {
    # Coordinates on the decoded image map into the captured conversation pane.
    # The probes are far from resampling edges and do not depend on window DPI.
    $width=[Math]::Min($image.ActualWidth,$image.ActualHeight*180/80)
    foreach ($probe in @(@(-0.25,$left),@(0.25,$right))) {
        $point=$image.TranslatePoint([Windows.Point]::new($image.ActualWidth/2+$probe[0]*$width,$image.ActualHeight/2),$surface)
        $pixel=[byte[]]::new(4)
        $snapshot.CopyPixels([Windows.Int32Rect]::new([int]$point.X,[int]$point.Y,1,1),$pixel,4,0)
        $observed='#{0:X2}{1:X2}{2:X2}' -f $pixel[2],$pixel[1],$pixel[0]
        Check ($observed -ceq $probe[1]) "Rendered bubble pixel $observed should be $($probe[1])"
    }
}
$direct='12345678'
$fallback='87654321'
$incoming=New-Row 'morning.png' $direct $false 1 'Ранкова палітра'
$outgoing=New-Row 'evening.png' $direct $true 2 'Вечірній варіант'
$missing=New-Row 'missing.png' $fallback $false 1 ''
$invalid=New-Row 'invalid.png' $fallback $true 2 ''
$document=New-Row 'notes.txt' $fallback $false 3 ''
$mixed=New-Row 'morning.png' '11223344' $true 1 ''
$mixed.items+=@(@{name='notes.txt';key='1';kind='file'},@{name='evening.png';key='2';kind='file'})
$incomingGif=New-Row 'giphy-regression.gif' '23456789' $false 1 ''
$incomingGif.items+=@{name='notes.txt';key='1';kind='file'}
$outgoingGif=New-Row 'giphy-regression.gif' '23456789' $true 2 ''
$outgoingGif.items[0].size=26636
$invalidGif=New-Row 'invalid.gif' $fallback $false 4 ''
$rows=@($incoming,$outgoing,$missing,$invalid,$document,$mixed,$incomingGif,$outgoingGif,$invalidGif)
New-Swatch 'morning.png' '#1E8279' '#F3BC65'
New-Swatch 'evening.png' '#665AA5' '#D87773'
[IO.File]::WriteAllBytes((Join-Path $Fixture 'invalid.png'),[byte[]](137,80,78,71,13,10,26,10))
[IO.File]::WriteAllText((Join-Path $Fixture 'notes.txt'),'Plain text fixture')
[IO.File]::WriteAllBytes((Join-Path $Fixture 'invalid.gif'),[byte[]](71,73,70,56,57,97))
# Clipboard imports use content-addressed PNG names. Keep a valid and a corrupt example.
foreach ($row in $incoming,$invalid) {
    $original=Join-Path $Fixture $row.items[0].name
    $row.items[0].name="Зображення-$((Get-FileHash $original -Algorithm SHA256).Hash).png"
    [IO.File]::Copy($original,(Join-Path $Fixture $row.items[0].name))
}
$paths=@{}
foreach ($row in $rows) {
    foreach ($item in $row.items) { $paths["$($row.id)/$($item.key)"]=Join-Path $Fixture $item.name }
}
$calls=[Collections.Concurrent.ConcurrentDictionary[string,int]]::new()
$rs=[RunspaceFactory]::CreateRunspace()
try {
    $rs.Open()
    foreach ($key in 'rows','paths','calls') { $rs.SessionStateProxy.SetVariable($key,(Get-Variable $key -ValueOnly)) }
    $init=[PowerShell]::Create()
    try {
        $init.Runspace=$rs
        $null=$init.AddScript({
            function global:Invoke-WpfChatAction($Action,$Arguments) {
                switch ($Action) {
                    ConversationSnapshot { $data=@{messages=$rows} }
                    ImagePreviewPath {
                        $id="$($Arguments[0])/$($Arguments[1])"
                        if ($Arguments.Count -ne 2 -or !$paths.ContainsKey($id)) { throw 'Unexpected image route' }
                        $calls[$id]=1+$calls[$id]
                        if (![IO.File]::Exists($paths[$id])) { return '{"ok":false,"error":"Fixture file missing"}' }
                        $data=@{path=$paths[$id]}
                    }
                    default { throw "Unexpected action $Action" }
                }
                @{ok=$true;data=$data} | ConvertTo-Json -Depth 8 -Compress
            }
        },$false).Invoke()
    } finally { $init.Dispose() }
    $type=[Reflection.Assembly]::LoadFrom((Join-Path $Fixture 'OfficeChat.exe')).GetType('OfficeChat.ChatApp',$true)
    $layoutFlags=[Reflection.BindingFlags]'Instance,NonPublic'
    $liquidFixture=[Activator]::CreateInstance($type,$true)
    $liquidHost=[Windows.Controls.Grid]::new()
    $liquidField=[Windows.Controls.Border]::new()
    $liquidLayer=[Windows.Controls.Canvas]::new()
    $null=$liquidHost.Children.Add($liquidField)
    $null=$liquidHost.Children.Add($liquidLayer)
    $type.GetField('composerFieldFrame',$layoutFlags).SetValue($liquidFixture,$liquidField)
    $type.GetField('liquidLayer',$layoutFlags).SetValue($liquidFixture,$liquidLayer)
    foreach ($dimensions in @(@(680,150),@(240,40))) {
        $size=[Windows.Size]::new($dimensions[0],$dimensions[1])
        $liquidHost.Measure($size)
        $liquidHost.Arrange([Windows.Rect]::new($size))
        $pill=$type.GetMethod('LiquidPill',$layoutFlags).Invoke($liquidFixture,@())
        Check ($pill.Width -eq [Math]::Min(300,$size.Width) -and $pill.Height -eq [Math]::Min(48,$size.Height)) 'Attachment animation grew with the editor'
        Check ($pill.Bottom -eq $size.Height -and $pill.Left+$pill.Right -eq $size.Width) 'Attachment animation lost its anchor'
    }
    if (!$GifFixture) {
        $flags=[Reflection.BindingFlags]'Static,NonPublic'
        $gif=$type.GetMethod('FindBundledGifs',$flags).Invoke($null,@('rocket'))[0]
        $GifFixture=$type.GetMethod('SaveBundledGif',$flags).Invoke($null,@($Fixture,$gif))
    }
    [IO.File]::Copy($GifFixture,(Join-Path $Fixture 'giphy-regression.gif'))
    $workers=$type.GetField('previewWorkers',[Reflection.BindingFlags]'Static,NonPublic').GetValue($null)
    $capacity=$workers.CurrentCount
    $app=[Activator]::CreateInstance($type,$true)
    $app.Root=$Fixture
    $type.GetField('backend','Instance,NonPublic').SetValue($app,$rs)
    $pane=$app.BuildConversationPane()
    $surface=[Windows.Controls.Grid]::new()
    $surface.Background=[Windows.Media.Brushes]::White
    $null=$surface.Children.Add($pane)
    $window=[Windows.Window]::new()
    $window.Width=640; $window.Height=745; $window.Content=$surface; $window.ShowInTaskbar=$false
    $select=$type.GetProperty('ConversationId').GetSetMethod($true)
    $select.Invoke($app,@($direct))
    $window.Show()
    Wait-For {
        foreach ($row in $incoming,$outgoing) {
            $bubble=ById $pane $row.id
            if (!$bubble -or $bubble.Opacity -lt 1) { return $false }
            $img=ById $bubble 'InlineImagePreview'
            if (!$img -or !$img.IsVisible -or !$img.Source -or !$img.ActualWidth) { return $false }
        }
        return $true
    } 'Incoming and outgoing inline PNGs did not render'
    foreach ($row in $incoming,$outgoing) {
        $bubble=ById $pane $row.id
        $expected=if ($row.outgoing) { 'Right' } else { 'Left' }
        Check ($bubble.HorizontalAlignment -eq $expected) 'Image in wrong bubble direction'
        Check ($calls.ContainsKey("$($row.id)/0")) 'Image did not use attachment path resolver'
    }
    $clipboardCard=ById $pane $incoming.id
    $clipboardImage=ById $clipboardCard 'InlineImagePreview'
    $name=$incoming.items[0].name
    Check (!(ById $clipboardCard 'AttachmentName').IsVisible) 'Successful clipboard preview exposes hash caption'
    Check ([Windows.Automation.AutomationProperties]::GetName($clipboardImage) -ceq $name) 'Clipboard image lost its accessible name'
    foreach ($row in $incoming,$outgoing) {
        $bubble=ById $pane $row.id
        $button=ById $bubble 'OpenAttachment'
        $actions=ById $bubble 'ChatImageActions'
        Check ($button.IsVisible -and !$button.ToolTip -and (ById $actions 'RevealAttachment')) 'Image lost its open or reveal action'
        if (!$actions.Parent.IsMouseOver -and !$actions.Parent.IsKeyboardFocusWithin) {
            Check ($actions.Opacity -eq 0 -and !$actions.IsHitTestVisible) 'File actions cover the image at rest'
        }
        Check (!(ById $bubble 'AttachmentName') -and !(ById $bubble 'AttachmentSize') -and !(ById $bubble 'FileGlyph')) 'Image exposes attachment chrome'
    }
    $capture=Render-Pane
    Check-Pixels $capture (ById (ById $pane $incoming.id) 'InlineImagePreview') '#1E8279' '#F3BC65'
    Check-Pixels $capture (ById (ById $pane $outgoing.id) 'InlineImagePreview') '#665AA5' '#D87773'
    $select.Invoke($app,@($fallback))
    $app.RefreshConversation()
    Wait-For { $calls.ContainsKey("$($missing.id)/0") -and $calls.ContainsKey("$($invalid.id)/0") -and
        $calls.ContainsKey("$($invalidGif.id)/0") -and (ById $pane $document.id) } 'Fallback attachment rows did not load'
    # Wait for decode and then drain UI continuations before inspecting fallback.
    Wait-For { $workers.CurrentCount -eq $capacity } 'Preview workers did not finish'
    Wait-For { $true } 'Dispatcher did not drain'
    Check (!$calls.ContainsKey("$($document.id)/0")) 'Non-image attachment requested image decoding'
    foreach ($row in $missing,$invalid,$document,$invalidGif) {
        $bubble=ById $pane $row.id
        $preview=ById $bubble 'InlineImagePreview'
        $name=ById $bubble 'AttachmentName'
        Check (!$preview -or !$preview.IsVisible) "Unusable preview visible for $($row.items[0].name)"
        if ($row -eq $document) {
            Check ($name.IsVisible -and $name.Text.Replace([string][char]0x200B,'') -ceq $row.items[0].name) 'Fallback file name missing'
        } else {
            Check (!$name -and (ById $bubble 'ImageUnavailable').IsVisible) 'Unavailable image shows file metadata or no fallback'
        }
        Check ((ById $bubble 'OpenAttachment').IsVisible -and (ById $bubble 'RevealAttachment').IsVisible) 'Fallback file controls missing'
    }
    $window.Width=360
    $select.Invoke($app,@($mixed.conversation_id))
    $app.RefreshConversation()
    Wait-For {
        $card=ById $pane $mixed.id
        $images=@(ById $card 'InlineImagePreview' -All | Where-Object { $_.IsVisible -and $_.Source -and $_.ActualWidth })
        $card -and $card.Opacity -eq 1 -and $images.Count -eq 2
    } 'Mixed message did not render both images'
    $narrow=Render-Pane
    $card=ById $pane $mixed.id
    $buttons=@(ById $card 'OpenAttachment' -All)
    $reveals=@(ById $card 'RevealAttachment' -All)
    Check ($buttons.Count -eq 3 -and $reveals.Count -eq 3) 'Mixed message lost an attachment action'
    Check (!$calls.ContainsKey("$($mixed.id)/1")) 'Ordinary mixed item requested a preview'
    $bounds=[Windows.Rect]::new($surface.RenderSize)
    $lastBottom=0
    for ($i=0;$i -lt 3;$i++) {
        $button=$buttons[$i]
        $label=ById $button 'AttachmentName'
        if ($i -eq 1) {
            Check ($label.IsVisible -and [Windows.Automation.AutomationProperties]::GetName($label) -ceq $mixed.items[$i].name) 'Ordinary attachment label missing'
        } else { Check (!$label) 'Image filename visible in a mixed message' }
        $rect=$button.TransformToAncestor($surface).TransformBounds([Windows.Rect]::new($button.RenderSize))
        Check ($button.IsVisible -and $bounds.Contains($rect) -and $rect.Top -ge $lastBottom-0.5) 'Mixed rows overlap or exceed the viewport'
        $lastBottom=$rect.Bottom
        $reveal=$reveals[$i]
        $actionBounds=$reveal.TransformToAncestor($surface).TransformBounds([Windows.Rect]::new($reveal.RenderSize))
        Check ($reveal.IsVisible -and $bounds.Contains($actionBounds)) 'Mixed row clips its reveal action'
        $image=ById $button 'InlineImagePreview'
        if ($i -eq 1) { Check (!$image) 'Ordinary file rendered as an image'; continue }
        $picture=$image.TransformToAncestor($surface).TransformBounds([Windows.Rect]::new($image.RenderSize))
        Check ($rect.Contains($picture) -and [Math]::Abs($picture.Width-$picture.Height*180/80) -le 1) 'Narrow preview clipped or distorted'
        if ($i -eq 0) { Check-Pixels $narrow $image '#1E8279' '#F3BC65' }
        else { Check-Pixels $narrow $image '#665AA5' '#D87773' }
    }
    $window.Width=640
    $window.Height=850
    $select.Invoke($app,@($incomingGif.conversation_id))
    $app.RefreshConversation()
    Wait-For {
        foreach ($row in $incomingGif,$outgoingGif) {
            $img=ById (ById $pane $row.id) 'InlineImagePreview'
            if (!$img -or !$img.IsVisible -or !$img.Source) { return $false }
        }
        return $true
    } 'Incoming and outgoing GIF did not render'
    foreach ($row in $incomingGif,$outgoingGif) {
        $bubble=ById $pane $row.id
        $gifButton=@(ById $bubble 'OpenAttachment' -All | Where-Object { ById $_ 'InlineImagePreview' })[0]
        Check ($gifButton -and !(ById $gifButton 'AttachmentSize') -and !(ById $gifButton 'FileGlyph') -and
            !(ById $gifButton 'AttachmentName')) 'GIF shows a file icon, filename or byte count'
    }
    $incomingCard=ById $pane $incomingGif.id
    Check (@(ById $incomingCard 'AttachmentName' -All | Where-Object IsVisible).Count -eq 1) 'Mixed GIF message lost the ordinary attachment'
    $animatedImage=ById (ById $pane $outgoingGif.id) 'InlineImagePreview'
    $motion=$type.Assembly.GetType('OfficeChat.Motion',$true).GetProperty('Enabled').GetValue($null)
    if ($motion) {
        $firstFrame=$animatedImage.Source
        Wait-For { ![object]::ReferenceEquals($animatedImage.Source,$firstFrame) } 'GIF frames did not advance'
    }
    $serializer=[Web.Script.Serialization.JavaScriptSerializer]::new()
    $toastRow=$serializer.DeserializeObject(($incomingGif | ConvertTo-Json -Depth 8 -Compress))
    $entry=[Activator]::CreateInstance($type.GetNestedType('JournalEntry',[Reflection.BindingFlags]::NonPublic),@($toastRow))
    $type.GetMethod('ShowInboxToast',[Reflection.BindingFlags]'Instance,NonPublic').Invoke($app,@($entry))
    $toast= @([Windows.PresentationSource]::CurrentSources |
        ForEach-Object { $_.RootVisual } | Where-Object { $_ -and [Windows.Automation.AutomationProperties]::GetAutomationId($_) -eq 'IncomingToast' })[0]
    Wait-For {
        $img=ById $toast 'InlineImagePreview'
        $img -and $img.IsVisible -and $img.Source
    } 'Notification did not render the incoming GIF'
    $toast.Close()
    $toast=$null
    $urgentFlag=([string][char]0x2063)+[char]0x27E6+'u'+[char]0x27E7+[char]0x2063
    foreach ($row in $incoming,$outgoingGif,$invalidGif) {
        $urgent=@{}+$row
        $urgent.text=$urgentFlag+$row.text
        $data=$serializer.DeserializeObject(($urgent | ConvertTo-Json -Depth 8 -Compress))
        $entry=[Activator]::CreateInstance($type.GetNestedType('JournalEntry',[Reflection.BindingFlags]::NonPublic),@($data))
        Check $entry.Urgent 'Urgent wire flag was not recognized'
        $type.GetMethod('ShowInboxToast',[Reflection.BindingFlags]'Instance,NonPublic').Invoke($app,@($entry))
        $toast= @([Windows.PresentationSource]::CurrentSources |
            ForEach-Object { $_.RootVisual } | Where-Object { $_ -and [Windows.Automation.AutomationProperties]::GetAutomationId($_) -eq 'UrgentBanner' })[0]
        Check (($null -ne (ById $toast 'UrgentText')) -eq ($row.text.Length -gt 0)) 'Urgent caption does not match message text'
        if ($row -eq $invalidGif) {
            Wait-For { (ById $toast 'ImageUnavailable').IsVisible } 'Urgent window lost its malformed-image fallback'
        } else {
            Wait-For {
                $img=ById $toast 'InlineImagePreview'
                $toast.Opacity -eq 1 -and $img -and $img.IsVisible -and $img.Source -and $img.ActualWidth
            } 'Urgent window did not render the attached image'
            if ($row -eq $outgoingGif -and $motion) {
                $img=ById $toast 'InlineImagePreview'
                $firstFrame=$img.Source
                Wait-For { ![object]::ReferenceEquals($img.Source,$firstFrame) } 'Urgent GIF frames did not advance'
            }
        }
        Check (!(ById $toast 'AttachmentName') -and !(ById $toast 'AttachmentSize')) 'Urgent media displays file metadata'
        $open=ById $toast 'UrgentOpenConversation'
        $openAt=$open.PointToScreen([Windows.Point]::new(0,$open.ActualHeight))
        $workArea=[Windows.SystemParameters]::WorkArea
        $dpi=[Windows.Media.VisualTreeHelper]::GetDpi($toast)
        Check ($open.IsVisible -and $openAt.Y/$dpi.DpiScaleY -le $workArea.Bottom+1) 'Urgent action fell outside the work area'
        $toast.Close()
        $toast=$null
    }
    if ($PreviewPath) {
        $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($capture))
        $stream=[IO.File]::Create($PreviewPath)
        try { $encoder.Save($stream) } finally { $stream.Dispose() }
    }
    'PASS compact attachment animation, inline PNG/GIF, regular and urgent notifications, malformed-image fallback, and mixed attachments'
} finally {
    if ($toast) { $toast.Close() }
    if ($window) { $window.Close() }
    $rs.Dispose()
}
