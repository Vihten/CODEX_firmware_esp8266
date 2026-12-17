#requires -Version 5.1
param([string]$TestExe,[string]$ScreenshotDirectory,[ValidateSet(520,900)][int]$ComposerWidth=900)
$ErrorActionPreference='Stop'
if (!$TestExe) {
    $stage=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('attention-test-'+[guid]::NewGuid()))).FullName
    try {
        & (Join-Path $PSScriptRoot 'wpf/build.ps1') -OutputDirectory $stage
        $wrapper=[IO.File]::ReadAllText((Join-Path $stage 'agent_chat_ui.ps1'))
        $encoded=[regex]::Match($wrapper, '\$packedExe = ''([A-Za-z0-9+/=]+)''').Groups[1].Value
        if (!$encoded) {throw 'Missing packed WPF executable'}
        $exe=Join-Path $stage 'OfficeChat.exe'
        [IO.File]::WriteAllBytes($exe,[Convert]::FromBase64String($encoded))
        $capture = if ($ScreenshotDirectory) { @('-ScreenshotDirectory',$ScreenshotDirectory) } else { @() }
        foreach ($width in 520,900) {
            & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -TestExe $exe -ComposerWidth $width @capture
            if ($LASTEXITCODE) {throw "Composer test failed at width $width ($LASTEXITCODE)"}
        }
    } finally {
        [IO.Directory]::Delete($stage,$true)
    }
    return
}

Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$app.Root=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('attention-input-'+[guid]::NewGuid()))).FullName
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
function Field($name) {$type.GetField($name,$flags).GetValue($app)}
function Invoke-Composer($name,[object[]]$parameters=@()) {
    $type.GetMethod($name,$flags).Invoke($app,$parameters)
}
function Check($condition,$reason) {if (!$condition) {throw $reason}}
$serializer=[Web.Script.Serialization.JavaScriptSerializer]::new()
function Data($value) {$serializer.DeserializeObject(($value | ConvertTo-Json -Depth 8 -Compress))}
function Snapshot { (Invoke-Composer ComposerSnapshot @('')) | ConvertFrom-Json }
function Click($button) {$button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))}
function Control($node,$id) {
    if ([Windows.Automation.AutomationProperties]::GetAutomationId($node) -ceq $id) { return $node }
    for ($i=0; $i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($node); $i++) {
        $found=Control ([Windows.Media.VisualTreeHelper]::GetChild($node,$i)) $id
        if ($null -ne $found) {return $found}
    }
}
function Activate-Control($button) {
    $button.GetType().GetMethod('OnClick',$flags).Invoke($button,@())
}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class BoardPickerMouse {
    [StructLayout(LayoutKind.Sequential)] struct Point { public int X,Y; }
    [StructLayout(LayoutKind.Sequential)] struct MouseInput {
        public int X,Y; public uint Data,Flags,Time; public UIntPtr Extra;
    }
    [StructLayout(LayoutKind.Sequential)] struct Input { public uint Type; public MouseInput Mouse; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd,System.Text.StringBuilder text,int size);
    [DllImport("user32.dll")] static extern IntPtr GetThreadDpiAwarenessContext();
    [DllImport("user32.dll")] static extern int GetAwarenessFromDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] static extern uint SendInput(uint count, Input[] inputs, int size);
    public static void Click(IntPtr popup,int x,int y) {
        Point p;
        if (!GetCursorPos(out p) || Math.Abs(p.X-x)>1 || Math.Abs(p.Y-y)>1)
            throw new InvalidOperationException(String.Format("Pointer moved before fixture click: expected {0},{1}; got {2},{3}",x,y,p.X,p.Y));
        IntPtr hit=WindowFromPoint(p);
        if (hit!=popup) {
            uint pid; GetWindowThreadProcessId(hit,out pid);
            var name=new System.Text.StringBuilder(256); GetClassName(hit,name,name.Capacity);
            throw new InvalidOperationException(String.Format("Picker at {0},{1}: expected HWND {2:X}, hit {3:X} class {4} PID {5}, DPI awareness {6}",
                x,y,popup.ToInt64(),hit.ToInt64(),name,pid,GetAwarenessFromDpiAwarenessContext(GetThreadDpiAwarenessContext())));
        }
        if (GetAsyncKeyState(1)<0)
            throw new InvalidOperationException("Mouse button is already pressed");
        var inputs=new Input[2];
        inputs[0].Mouse.Flags=2; inputs[1].Mouse.Flags=4;
        if (SendInput(2,inputs,Marshal.SizeOf(typeof(Input)))!=2)
            throw new InvalidOperationException("Native mouse input was not delivered");
    }
}
"@
function Pump-PickerInput {
    $frame=[Windows.Threading.DispatcherFrame]::new()
    $null=$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{$frame.Continue=$false})
    [Windows.Threading.Dispatcher]::PushFrame($frame)
}
function Click-PickerControl($id) {
    Check ($id -cin 'BoardSelect_pipe','BoardCurrentPreview','BoardPreview_clap','BoardAttention') "Unexpected native input target $id"
    $popup=Field boardSettingsPopup
    $button=Control $popup.Child $id
    Check ($popup.IsOpen -and $button.IsVisible -and $button.IsEnabled) "Cannot click $id"
    $center=[Windows.Point]::new($button.ActualWidth/2,$button.ActualHeight/2)
    $screen=$button.PointToScreen($center)
    $position=[Drawing.Point]::new([int]$screen.X,[int]$screen.Y)
    $previewPad=$id -cin 'BoardCurrentPreview','BoardPreview_clap'
    if ($previewPad) { $beforeHover=$button.Content.RenderTransform }
    [Windows.Forms.Cursor]::Position=$position
    [Windows.Input.Mouse]::Synchronize()
    $hover=[Diagnostics.Stopwatch]::StartNew()
    do {
        Pump-PickerInput
        if ($button.IsMouseOver) {break}
        Start-Sleep -Milliseconds 10
    } while ($hover.ElapsedMilliseconds -lt 1200)
    $hit=$popup.Child.InputHitTest($popup.Child.PointFromScreen([Windows.Point]::new($position.X,$position.Y)))
    Check ($hit -eq $button -or ($hit -and $button.IsAncestorOf($hit))) "Fixture hit test missed $id at $position"
    $source=[Windows.PresentationSource]::FromVisual($popup.Child)
    if ($previewPad) {
        $beforePress=$button.Content.RenderTransform
        Check ($beforePress -eq $beforeHover) "Hover animated $id before the press"
    }
    $receipt=@{clicked=$false}
    $handler=[Windows.RoutedEventHandler]{$receipt.clicked=$true}
    $button.Add_Click($handler)
    try {
        [BoardPickerMouse]::Click($source.Handle,$position.X,$position.Y)
        $clock=[Diagnostics.Stopwatch]::StartNew()
        do {
            Pump-PickerInput
            if (!$receipt.clicked) {Start-Sleep -Milliseconds 10}
        } while (!$receipt.clicked -and $clock.ElapsedMilliseconds -lt 1500)
        Check $receipt.clicked "Native click did not reach $id (board=$withBoard, open=$($popup.IsOpen), hover=$($button.IsMouseOver), target=$([Windows.Input.Mouse]::DirectlyOver))"
        if ($previewPad) { Assert-HaloMotion $button $beforePress 'mouse' }
    } finally { $button.Remove_Click($handler) }
}
function Assert-HaloMotion($button,$previous,$inputName) {
    $motionEnabled=$type.Assembly.GetType('OfficeChat.Motion').GetProperty('Enabled').GetValue($null)
    $current=$button.Content.RenderTransform
    if ($motionEnabled) {
        Check ($current -ne $previous -and $current -is [Windows.Media.TransformGroup] -and
            $current.Children[0] -is [Windows.Media.ScaleTransform] -and $current.Children[0].HasAnimatedProperties) "Missing halo scale animation on $inputName"
    } else {
        Check ($current -eq $previous) "Unexpected halo motion on $inputName with animations disabled"
    }
}
function Test-PickerMouse($withBoard) {
    # Allow the opening animation to settle before translating to screen coordinates.
    $popup=Field boardSettingsPopup
    $settle=[Diagnostics.Stopwatch]::StartNew()
    do { Pump-PickerInput; Start-Sleep -Milliseconds 10 } while ($settle.ElapsedMilliseconds -lt 450)
    Check (!$select.pipe.IsChecked -and !(Field boardPreview)) 'Expected an unselected pipe and silent preview'
    Click-PickerControl BoardSelect_pipe
    Check ($select.pipe.IsChecked -and !(Field boardPreview)) 'Native selection failed or started playback'
    foreach ($sample in 'pipe','clap') {
        if ($sample -eq 'pipe') {Click-PickerControl BoardCurrentPreview} else {Click-PickerControl BoardPreview_clap}
        $stream=Field boardPreviewStream
        $expected=$type.Assembly.GetType('OfficeChat.BoardSounds')::Wave($sample,200)
        Check ((Field boardPreview) -and $stream -and [Convert]::ToBase64String($stream.ToArray()) -ceq
            [Convert]::ToBase64String($expected)) "Native preview did not play $sample"
        Check ($popup.IsOpen -and $select.pipe.IsChecked) "Native preview changed selection or dismissed the picker"
    }
    $pad=$preview.clap
    $beforeSpace=$pad.Content.RenderTransform
    $space=[Windows.Input.KeyEventArgs]::new([Windows.Input.Keyboard]::PrimaryDevice,
        [Windows.PresentationSource]::FromVisual($pad),0,[Windows.Input.Key]::Space)
    $space.RoutedEvent=[Windows.Input.Keyboard]::PreviewKeyDownEvent
    $pad.RaiseEvent($space)
    Assert-HaloMotion $pad $beforeSpace 'Space'
    $snap=Snapshot
    if ($withBoard) {Check ($snap.board_sound -ceq 'pipe') 'Board snapshot lost native selection'}
    else {Check (!$snap.PSObject.Properties['board_sound']) 'Peer snapshot included a board sound'}
}
function Get-SettingsPopup($opener) {
    $popup=Field boardSettingsPopup
    Check ($popup -is [Windows.Controls.Primitives.Popup] -and $popup.IsOpen) 'Settings popup did not open'
    $actualId=[Windows.Automation.AutomationProperties]::GetAutomationId($popup.PlacementTarget)
    $openerId=[Windows.Automation.AutomationProperties]::GetAutomationId($opener)
    Check ($popup.PlacementTarget -eq $opener -and $popup.Placement -eq 'Bottom') "Expected Bottom at $openerId, got $($popup.Placement) at $actualId"
    Check (!$popup.StaysOpen -and $popup.AllowsTransparency) 'Expected transparent, auto-closing picker'
    $popup.Child.UpdateLayout()
    $popupSource=[Windows.PresentationSource]::FromVisual($popup.Child)
    $ownerSource=[Windows.PresentationSource]::FromVisual($window.Content)
    Check ($popupSource -and $ownerSource -and $popupSource -ne $ownerSource) 'Settings share the composer presentation source'
    $null=Assert-ControlBounds $window.Content $opener 'Composer opener behind popup'
    return $popup
}
function Close-SettingsPopup($popup) {
    Click (Control $popup.Child 'BoardSettingsClose')
    $popup.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Background)
    Check (!$popup.IsOpen -and !$gain.IsChecked) 'Close button left settings open'
}
function Assert-PickerFrame($shell,$reference) {
    Check ($shell -is [Windows.Controls.Border] -and $shell.Padding -eq $reference.Padding -and
        $shell.Background.Color.A -eq 0) 'Missing transparent avatar picker shell'
    $frame=$shell.Child
    $expected=$reference.Child
    Check ($frame -is [Windows.Controls.Border] -and $frame.CornerRadius -eq $expected.CornerRadius -and
        $frame.BorderThickness -eq $expected.BorderThickness) 'Avatar picker frame geometry changed'
    foreach ($property in 'Background','BorderBrush','Effect') {
        Check ($frame.$property -and [Windows.Markup.XamlWriter]::Save($frame.$property) -ceq
            [Windows.Markup.XamlWriter]::Save($expected.$property)) "Settings frame differs from avatar picker: $property"
    }
}
function Assert-ControlBounds($surface,$control,$id) {
    Check ($control.IsVisible -and $control.IsEnabled -and $control.ActualWidth -gt 0 -and $control.ActualHeight -gt 0) "Unavailable $id"
    $box=$control.TransformToAncestor($surface).TransformBounds([Windows.Rect]::new($control.RenderSize))
    Check ($box.Left -ge -1 -and $box.Top -ge -1 -and $box.Right -le $surface.ActualWidth+1 -and
        $box.Bottom -le $surface.ActualHeight+1) "$id outside its surface at $($window.Width): $box"
    $center=[Windows.Point]::new($box.Left+$box.Width/2,$box.Top+$box.Height/2)
    $hit=$surface.InputHitTest($center)
    Check ($hit -and ($hit -eq $control -or $control.IsAncestorOf($hit))) "$id covered at $($window.Width)"
    return $box
}
function Get-ComposerSamples($surface) {
    $width=[int]$surface.ActualWidth
    $height=[int]$surface.ActualHeight
    $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new($width,$height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($surface)
    $pixel=[byte[]]::new(4)
    for ($y=20;$y -lt $height;$y+=32) {
        for ($x=20;$x -lt $width;$x+=32) {
            $bitmap.CopyPixels([Windows.Int32Rect]::new($x,$y,1,1),$pixel,4,0)
            if ($pixel[3] -eq 255) { [int]$pixel[0]+$pixel[1]+$pixel[2] } else { -1 }
        }
    }
}
function Capture($surface,$name) {
    # Let the picker animation settle before rendering its transparent child.
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $surface.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Render)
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
# Native input shares the interactive desktop between fixture processes.
$mouseLock=[Threading.Mutex]::new($false,'Local\OfficeChatBoardPickerMouseFixture')
$ownsMouse=$false
try {
    try { $ownsMouse=$mouseLock.WaitOne(30000) } catch [Threading.AbandonedMutexException] { $ownsMouse=$true }
    Check $ownsMouse 'Another board picker fixture is using the pointer'
    Invoke-Composer BuildComposer
    # Keep the reflection harness local to the sender controls.
    $type.GetField('threadLoading',$flags).SetValue($app,$true)
    $window=Field composerWindow
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    $peer=@{id='00000001';fingerprint=('AB'*32);name='Нестор';enabled=$true}
    $self=@{id='00000002';fingerprint=('CD'*32);name='Влад';enabled=$true}
    $offline=@{id='00000003';fingerprint=('EF'*32);name='Саша';enabled=$false}
    $board=@{id='board';name='Табло';enabled=$true}
    $roster=@{ready=$true;self_id=$self.id;seats=@($peer,$self,$offline,$board)}
    function Publish {Invoke-Composer ApplyComposerRoster @((Data $roster))}
    Publish
    Invoke-Composer SelectConversation @('board')
    $window.ShowInTaskbar=$false
    $window.Topmost=$true
    $window.WindowStartupLocation='Manual'
    $window.Width=$ComposerWidth
    $savedPointer=[Windows.Forms.Cursor]::Position
    $window.Left=[Windows.SystemParameters]::WorkArea.Left+8
    $window.Top=[Windows.SystemParameters]::WorkArea.Top+8
    $window.Show()
    $window.UpdateLayout()
    $gain=Control $window 'BoardSettingsButton'
    Check ($gain.IsVisible -and $gain.IsEnabled) 'Missing board settings speaker'
    $initial=Field boardSettingsPopup
    Check ($initial -is [Windows.Controls.Primitives.Popup] -and !$initial.IsOpen) 'Expected a closed settings popup at startup'
    Invoke-Composer ToggleSelfPicker @($gain)
    $avatar=Field selfPicker
    Check ($avatar.IsOpen) 'Avatar picker frame reference unavailable'
    $reference=$avatar.Child
    $reference.UpdateLayout()
    $accessory=Control $reference 'AccessoryNone0'
    $beforeEnter=$accessory.Content.RenderTransform
    $enter=[Windows.Input.MouseEventArgs]::new([Windows.Input.Mouse]::PrimaryDevice,0)
    $enter.RoutedEvent=[Windows.Input.Mouse]::MouseEnterEvent
    $accessory.RaiseEvent($enter)
    Assert-HaloMotion $accessory $beforeEnter 'avatar hover'
    $avatar.IsOpen=$false
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Background)
    $before=@(Get-ComposerSamples $window.Content)
    Activate-Control $gain
    $popup=Get-SettingsPopup $gain
    $after=@(Get-ComposerSamples $window.Content)
    $darker=0
    $opaque=0
    for ($i=0;$i -lt $before.Count;$i++) {
        if ($before[$i] -lt 0 -or $after[$i] -lt 0) {continue}
        $opaque++
        if ($before[$i]-$after[$i] -gt 30) {$darker++}
    }
    Check ($opaque -gt 0 -and $darker -lt $opaque/2) 'Opening settings darkened the composer'
    Assert-PickerFrame $popup.Child $reference
    $select=@{}
    $preview=@{}
    $sounds=@('note','duet','chord','echo','meow','fart','siren','pipe','gay','pig','clap','ahh','blyat')
    foreach ($id in ($sounds + 'mute')) {
        $select[$id]=Control $popup.Child "BoardSelect_$id"
        Check ($select[$id] -is [Windows.Controls.RadioButton] -and $select[$id].Focusable) "Missing sound radio $id"
        if ($id -ne 'mute') {
            $preview[$id]=Control $popup.Child "BoardPreview_$id"
            Check ($preview[$id] -is [Windows.Controls.Button] -and $preview[$id].Focusable) "Missing preview button $id"
        }
    }
    Check (!(Control $popup.Child 'BoardPreview_mute')) 'Mute has a preview'
    Check ($select.note.IsChecked -and (Snapshot).board_sound -ceq 'note') 'Wrong default sound'
    foreach ($id in 'note','duet','chord','echo','meow','pipe','clap','mute','gay','pig','ahh','blyat','fart','siren') {
        Activate-Control $select[$id]
        $checked=@($select.Keys | Where-Object { $select[$_].IsChecked })
        Check ($checked.Count -eq 1 -and $checked[0] -ceq $id -and (Snapshot).board_sound -ceq $id) "Wrong selection for $id"
        Check (!(Field boardPreview) -and !(Field boardPreviewStream)) "Selecting $id played a preview"
        $current=Control $popup.Child 'BoardCurrentPreview'
        Check ($current.IsEnabled -eq ($id -ne 'mute') -and
            [Windows.Automation.AutomationProperties]::GetName($current) -ceq [Windows.Automation.AutomationProperties]::GetName($select[$id]).Replace('Обрати: ','Прослухати: ')) "Selected sound preview out of sync: $id"
    }
    Check (!(Invoke-Composer HasComposerDraft)) 'A sound preference alone created a draft'
    (Field composerText).Text='Board draft'
    $savedSound=Snapshot
    Close-SettingsPopup $popup
    Check (!$popup.IsOpen -and $window.IsVisible) 'Close button did not dismiss only settings'
    Invoke-Composer SelectConversation @($peer.id)
    Check (!(Snapshot).PSObject.Properties['board_sound']) 'Peer draft contains board sound'
    Activate-Control $gain
    $popup=Get-SettingsPopup $gain
    Test-PickerMouse $false
    Close-SettingsPopup $popup
    Invoke-Composer SelectConversation @('board')
    Check ($select.siren.IsChecked -and (Snapshot).board_sound -ceq 'siren') 'Parked draft lost its original sound'
    Activate-Control $gain
    $popup=Get-SettingsPopup $gain
    Test-PickerMouse $true
    Invoke-Composer ApplyComposerDraft @((Data $savedSound))
    Invoke-Composer UpdateComposerControls
    Check ($select.siren.IsChecked -and (Snapshot).board_sound -ceq 'siren') 'Saved sound failed to restore'
    foreach ($view in 'map','chat') {
        if ($popup.IsOpen) { Close-SettingsPopup $popup }
        Invoke-Composer SetOfficeView @(($view -eq 'map'))
        $window.UpdateLayout()
        Check (!(Control $window 'BoardSoundSettings') -and !(Control $window 'BoardAttention')) "Unexpected footer action in $view"
        Check ($gain.IsVisible -and $gain.IsEnabled) "Missing settings speaker in $view"
        Activate-Control $gain
        $popup=Get-SettingsPopup $gain
        Check ($window.ActualWidth -eq $ComposerWidth -and $select.siren.IsChecked) "Wrong viewport or selection in $view"
        $panel=Control $popup.Child 'BoardSettingsPanel'
        $levels=Control $panel 'BoardSettingsLevels'
        $attention=Control $levels 'BoardAttention'
        $attentionBox=Assert-ControlBounds $popup.Child $attention 'BoardAttention'
        foreach ($id in 'BoardVolumeSlider','BoardTextSpeedSlider') {
            $sliderBox=Assert-ControlBounds $popup.Child (Control $levels $id) $id
            Check ($attentionBox.Top -ge $sliderBox.Bottom) "Attention overlaps $id in $view"
        }
        $soundPads=Control $panel 'BoardSoundPads'
        $left=$levels.TransformToAncestor($panel).TransformBounds([Windows.Rect]::new($levels.RenderSize))
        $right=$soundPads.TransformToAncestor($panel).TransformBounds([Windows.Rect]::new($soundPads.RenderSize))
        $panelBox=[Windows.Rect]::new($panel.RenderSize)
        Check ($panelBox.Contains($left) -and $panelBox.Contains($right) -and $left.Right -le $right.Left -and [Math]::Abs($left.Top-$right.Top) -le 1 -and
            $left.Width -gt 0 -and $right.Width -gt 0) "Settings columns overlap or stack in $view at $ComposerWidth"
        $null=Assert-ControlBounds $popup.Child (Control $panel 'BoardSettingsClose') 'BoardSettingsClose'
        $pads=@{}
        foreach ($id in $select.Keys) {
            $nameBox=Assert-ControlBounds $popup.Child $select[$id] "BoardSelect_$id"
            if ($preview.ContainsKey($id)) {
                $pads[$id]=Assert-ControlBounds $popup.Child $preview[$id] "BoardPreview_$id"
                Check ($nameBox.Top -ge $pads[$id].Bottom-1 -and $nameBox.Left -lt $pads[$id].Right -and
                    $nameBox.Right -gt $pads[$id].Left) "Name detached from $id pad"
            }
        }
        $muteBox=Assert-ControlBounds $popup.Child $select.mute 'BoardSelect_mute'
        Check ($muteBox.Bottom -le $pads.note.Top+1) 'Mute should precede all sound pads'
        $columns=if ($ComposerWidth -eq 520) {3} else {4}
        for ($i=0;$i -lt $sounds.Count;$i++) {
            $box=$pads[$sounds[$i]]
            $col=$i % $columns
            Check ([Math]::Abs($box.Left-$pads[$sounds[$col]].Left) -le 1 -and
                ($col -eq 0 -or ($pads[$sounds[$i-1]].Right -le $box.Left -and [Math]::Abs($pads[$sounds[$i-1]].Top-$box.Top) -le 1)) -and
                ($i -lt $columns -or $pads[$sounds[$i-$columns]].Bottom -le $box.Top)) "Unexpected pad $i in $view at $ComposerWidth"
        }
        Capture $popup.Child "board-settings-$view-$ComposerWidth.png"
    }
    $slider=Control $popup.Child 'BoardVolumeSlider'
    $percent=Control $popup.Child 'BoardVolumePercent'
    $path=Join-Path $app.Root 'board-chime-volume.txt'
    Check ($slider.Value -eq 200 -and $percent.Text -ceq '200%' -and !(Test-Path $path)) 'Default gain or read-only opening failed'
    Check ($slider.Focusable -and [Windows.Automation.AutomationProperties]::GetName($slider) -and $slider.Minimum -eq 0 -and $slider.Maximum -eq 400) 'Inaccessible gain range'
    $speed=Control $popup.Child 'BoardTextSpeedSlider'
    $speedPercent=Control $popup.Child 'BoardTextSpeedPercent'
    $speedPath=Join-Path $app.Root 'board-text-speed.txt'
    Check ($gain.ToolTip -ceq 'Параметри табло' -and [Windows.Automation.AutomationProperties]::GetName($gain) -ceq $gain.ToolTip) 'Entrypoint must describe both settings'
    Check ($speed.Focusable -and [Windows.Automation.AutomationProperties]::GetName($speed) -ceq 'Швидкість тексту на табло') 'Speed accessibility'
    Check ($speed.Minimum -eq 50 -and $speed.Maximum -eq 400 -and $speed.Value -eq 100 -and $speedPercent.Text -ceq '100%' -and !(Test-Path $speedPath)) 'Default text speed'
    [Windows.Controls.Slider]::MinimizeValue.Execute($null,$speed)
    Check ([IO.File]::ReadAllText($speedPath) -ceq '50' -and $speedPercent.Text -ceq '50%') 'Minimum text speed'
    [Windows.Controls.Slider]::MaximizeValue.Execute($null,$speed)
    Check ([Convert]::ToBase64String([IO.File]::ReadAllBytes($speedPath)) -ceq 'NDAw' -and !(Test-Path $path)) 'Speed changed volume or file format'
    [Windows.Controls.Slider]::DecreaseSmall.Execute($null,$speed)
    Check ([IO.File]::ReadAllText($speedPath) -ceq '399') 'Keyboard speed adjustment'
    [Windows.Controls.Slider]::MinimizeValue.Execute($null,$slider)
    Check ([IO.File]::ReadAllText($path) -ceq '0' -and $percent.Text -ceq '0%') 'Keyboard mute failed'
    [Windows.Controls.Slider]::MaximizeValue.Execute($null,$slider)
    Check ([Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) -ceq 'NDAw') 'Maximum gain was not plain ASCII'
    [Windows.Controls.Slider]::DecreaseSmall.Execute($null,$slider)
    Check ([IO.File]::ReadAllText($path) -ceq '399') 'Keyboard fine adjustment failed'
    $locked=[IO.File]::Open($path,'Open','Read','Read')
    try {
        $slider.Value=120
        Check ($slider.Value -eq 399 -and [IO.File]::ReadAllText($path) -ceq '399') 'Failed save lost previous gain'
    } finally {$locked.Dispose()}
    $source=[Windows.PresentationSource]::FromVisual($slider)
    $escape=[Windows.Input.KeyEventArgs]::new([Windows.Input.Keyboard]::PrimaryDevice,$source,0,[Windows.Input.Key]::Escape)
    $escape.RoutedEvent=[Windows.Input.Keyboard]::PreviewKeyDownEvent
    [void]$speed.Focus()
    $speed.RaiseEvent($escape)
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Background)
    Check ($escape.Handled -and !$popup.IsOpen -and $gain.IsKeyboardFocused) 'Escape did not return focus to the settings speaker'
    [IO.File]::WriteAllText($path,'73')
    Activate-Control $gain
    $popup=Get-SettingsPopup $gain
    Check ($slider.Value -eq 73 -and $speed.Value -eq 399) 'Reopen ignored stored gain'
    $window.Width=$window.MinWidth
    $window.UpdateLayout()
    Check ($slider.ActualWidth -gt 75 -and $gain.ActualWidth -ge 32) 'Compact gain control clipped'
    Check ($speed.ActualWidth -eq $slider.ActualWidth -and $speedPercent.ActualWidth -gt 20) 'Compact speed control clipped'
    Activate-Control $select.mute
    $waveforms=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($id in $sounds) {
        Click $preview[$id]
        $stream=Field boardPreviewStream
        $expected=$type.Assembly.GetType('OfficeChat.BoardSounds')::Wave($id,73)
        $actual=[Convert]::ToBase64String($stream.ToArray())
        Check ((Field boardPreview) -and $actual -ceq [Convert]::ToBase64String($expected)) "Wrong preview waveform or gain for $id"
        Check (!$waveforms.ContainsKey($actual)) "$id played the same sample as $($waveforms[$actual])"
        $waveforms[$actual]=$id
        Check ($select.mute.IsChecked -and (Snapshot).board_sound -ceq 'mute') "Previewing $id changed selection"
    }
    Close-SettingsPopup $popup
    Check (!$stream.CanRead -and !(Field boardPreview)) 'Closing settings retained preview'
    [IO.File]::WriteAllText($path,'401')
    [IO.File]::WriteAllText($speedPath,'49')
    Activate-Control $gain
    $popup=Get-SettingsPopup $gain
    Check ($slider.Value -eq 200 -and $speed.Value -eq 100 -and [IO.File]::ReadAllText($speedPath) -ceq '49' -and [IO.File]::ReadAllText($path) -ceq '401') 'Invalid gain fallback mutated storage'
    $button=Control $popup.Child 'BoardAttention'
    Check ($popup.IsOpen -and $button.IsVisible -and $button.IsEnabled) 'Attention action unavailable inside settings'
    Click-PickerControl 'BoardAttention'
    $menu=Field attentionMenu
    Check ($popup.IsOpen -and $menu.IsOpen -and $menu.PlacementTarget -eq $button) 'Opening the attention menu dismissed settings or lost its anchor'
    Check ($menu.Items.Count -eq 1 -and $menu.Items[0].Header -ceq $peer.name) 'Incorrect eligible peers'
    $item=$menu.Items[0]
    Check ($item.IsCheckable -and !$item.IsChecked) 'Expected unchecked peer'
    Activate-Control $item
    Pump-PickerInput
    Check ($popup.IsOpen) 'Selecting an attention recipient dismissed settings'
    Close-SettingsPopup $popup
    $draft=Snapshot
    Check ($draft.attention_recipients.Count -eq 1 -and $draft.attention_recipients[0].fingerprint -ceq $peer.fingerprint -and $draft.attention_recipients[0].id -ceq $peer.id) 'Missing pinned recipient'
    Check ($draft.recipients.Count -eq 1 -and $draft.recipients[0].id -eq 'board' -and $button.Content -match '1') 'Attention changed delivery targets or count'
    Invoke-Composer SelectConversation @($peer.id)
    Check ($button.Visibility -eq 'Collapsed' -and !(Snapshot).attention_recipients) 'Selection leaked to direct draft'
    Invoke-Composer SelectConversation @('board')
    Check ((Snapshot).attention_recipients[0].id -ceq $peer.id -and (Field composerText).IsEnabled) 'Parked board selection lost'
    (Field composerText).Text='Board test'
    Check ((Field composerSend).IsEnabled) 'Restored valid draft cannot send'
    $peer.fingerprint='FE'*32
    Publish
    Check (!(Field composerSend).IsEnabled -and (Snapshot).attention_recipients[0].fingerprint -ceq ('AB'*32)) 'Changed pin accepted'
    Activate-Control $gain
    $popup=Get-SettingsPopup $gain
    Activate-Control (Control $popup.Child 'BoardAttention')
    $menu=Field attentionMenu
    Activate-Control $menu.Items[$menu.Items.Count-1]
    Pump-PickerInput
    Check (!(Snapshot).attention_recipients -and (Field composerSend).IsEnabled) 'Cannot remove stale selection'
    Close-SettingsPopup $popup
    Invoke-Composer ApplyComposerDraft @((Data $draft))
    Invoke-Composer UpdateComposerControls
    (Field composerBoard).IsChecked=$false
    (Field composerBoard).IsChecked=$true
    Check (!(Snapshot).attention_recipients) 'Board toggle retained attention'
    Invoke-Composer ApplyComposerDraft @((Data $draft))
    Invoke-Composer ResetComposerDraft
    Check (!(Snapshot).attention_recipients -and (Snapshot).board_sound -ceq 'mute') 'Reset did not restore the selected default or clear attention'
    $restart=[Activator]::CreateInstance($type)
    $restart.Root=$app.Root
    $null=$type.GetMethod('BuildComposer',$flags).Invoke($restart,@())
    Check ($type.GetField('BoardSound',$flags).GetValue($restart) -ceq 'mute') 'Fresh composer lost last selected sound'
    foreach ($retired in 'bell','pulse','rise') {
        Check (!(Control $popup.Child "BoardSelect_$retired") -and !(Control $popup.Child "BoardPreview_$retired")) "Retired pad $retired still visible"
        $draft.board_sound=$retired
        Invoke-Composer ApplyComposerDraft @((Data $draft))
        Check ((Snapshot).board_sound -ceq 'fart' -and $select.fart.IsChecked) "Retired draft sound $retired did not normalize to fart"
    }
    $draft.PSObject.Properties.Remove('board_sound')
    Invoke-Composer ApplyComposerDraft @((Data $draft))
    Check ((Snapshot).board_sound -ceq 'fart') 'Legacy draft default'
    Activate-Control $gain
    $popup=Get-SettingsPopup $gain
    $window.Hide()
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Background)
    Check (!$popup.IsOpen) 'Settings remained visible with the composer hidden'
    $window.Show()
    Check (!$popup.IsOpen) 'Showing the composer reopened settings without a request'
    Activate-Control $gain
    $popup=Get-SettingsPopup $gain
    $type.GetField('composerExit',$flags).SetValue($app,$true)
    $window.Close()
    Check (!$popup.IsOpen -and !$window.IsVisible) 'Closing the composer left settings open'
    'PASS native selection and preview with and without a board recipient; avatar picker frame, anchored popup lifecycle, speaker in both views, popup bounds and captures; board sound presets, local preview, draft isolation, map and conversation actions, narrow and normal layouts; board volume and text speed ranges, keyboard, persistence, failed save and compact layout; popup attention menu eligibility, count, snapshot, parked restore, pin rotation, board toggle and reset'
} finally {
    if ($window -and $window.IsLoaded) {$type.GetField('composerExit',$flags).SetValue($app,$true);$window.Close()}
    if ($savedPointer) { [Windows.Forms.Cursor]::Position=$savedPointer }
    if ($ownsMouse) { $mouseLock.ReleaseMutex() }
    $mouseLock.Dispose()
    [IO.Directory]::Delete($app.Root,$true)
}
