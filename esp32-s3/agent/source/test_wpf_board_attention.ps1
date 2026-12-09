#requires -Version 5.1
param([string]$TestExe,[string]$ScreenshotDirectory)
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
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -TestExe $exe @capture
        if ($LASTEXITCODE) {throw "Composer test failed ($LASTEXITCODE)"}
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
function Select-Pad($radio) {
    # OnClick exercises the radio toggle and routed click just like keyboard activation.
    $radio.GetType().GetMethod('OnClick',$flags).Invoke($radio,@())
}
function Assert-ControlBounds($surface,$control,$id) {
    Check ($control.IsVisible -and $control.IsEnabled -and $control.ActualWidth -gt 0 -and $control.ActualHeight -gt 0) "Unavailable $id"
    $box=$control.TransformToAncestor($surface).TransformBounds([Windows.Rect]::new($control.RenderSize))
    Check ($box.Left -ge -1 -and $box.Top -ge -1 -and $box.Right -le $surface.ActualWidth+1 -and
        $box.Bottom -le $surface.ActualHeight+1) "$id outside composer at $($window.Width): $box"
    $center=[Windows.Point]::new($box.Left+$box.Width/2,$box.Top+$box.Height/2)
    $hit=$surface.InputHitTest($center)
    Check ($hit -and ($hit -eq $control -or $control.IsAncestorOf($hit))) "$id covered at $($window.Width)"
    return $box
}
function Capture($window,$name) {
    # Advance WPF render ticks so the screenshot includes the settled map or conversation.
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Render)
        Start-Sleep -Milliseconds 16
    } while ($clock.ElapsedMilliseconds -lt 450)
    $surface=$window.Content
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
    $window.WindowStartupLocation='Manual'
    $window.Left=-24000
    $window.Show()
    $window.UpdateLayout()
    $gain=Control $window 'BoardSettingsButton'
    $link=Control $window 'BoardSoundSettings'
    Check ($link.IsVisible -and $link.IsEnabled) 'Missing board conversation sound action'
    Click $link
    $window.UpdateLayout()
    $select=@{}
    $preview=@{}
    foreach ($id in 'fart','bell','pulse','rise','mute') {
        $select[$id]=Control $window "BoardSelect_$id"
        Check ($select[$id] -is [Windows.Controls.RadioButton] -and $select[$id].Focusable) "Missing sound radio $id"
        if ($id -ne 'mute') {
            $preview[$id]=Control $window "BoardPreview_$id"
            Check ($preview[$id] -is [Windows.Controls.Button] -and $preview[$id].Focusable) "Missing preview button $id"
        }
    }
    Check (!(Control $window 'BoardPreview_mute')) 'Mute has a preview'
    Check ($select.fart.IsChecked -and (Snapshot).board_sound -ceq 'fart') 'Wrong default sound'
    foreach ($id in 'pulse','rise','mute','fart','bell') {
        Select-Pad $select[$id]
        $checked=@($select.Keys | Where-Object { $select[$_].IsChecked })
        Check ($checked.Count -eq 1 -and $checked[0] -ceq $id -and (Snapshot).board_sound -ceq $id) "Wrong selection for $id"
        Check (!(Field boardPreview) -and !(Field boardPreviewStream)) "Selecting $id played a preview"
    }
    $savedSound=Snapshot
    Click (Control $window 'BoardSettingsClose')
    Check (!$gain.IsChecked) 'Close button left overlay open'
    Invoke-Composer SelectConversation @($peer.id)
    Check (!$link.IsVisible -and !(Snapshot).PSObject.Properties['board_sound']) 'Peer draft contains board sound'
    Invoke-Composer SelectConversation @('board')
    Check ($select.bell.IsChecked -and (Snapshot).board_sound -ceq 'bell') 'Parked sound-only draft lost'
    $gain.IsChecked=$false
    Click $link
    Select-Pad $select.rise
    Invoke-Composer ApplyComposerDraft @((Data $savedSound))
    Invoke-Composer UpdateComposerControls
    Check ($select.bell.IsChecked -and (Snapshot).board_sound -ceq 'bell') 'Saved sound failed to restore'
    foreach ($width in 520,900) {
        $window.Width=$width
        foreach ($view in 'map','chat') {
            $gain.IsChecked=$false
            Invoke-Composer SetOfficeView @(($view -eq 'map'))
            $window.UpdateLayout()
            Check ($link.IsVisible -and $link.IsEnabled) "Missing sound action in $view"
            Click $link
            $window.UpdateLayout()
            Check ($window.ActualWidth -eq $width -and $select.bell.IsChecked) "Wrong viewport or selection in $view"
            $panel=Control $window 'BoardSettingsPanel'
            $levels=Control $panel 'BoardSettingsLevels'
            $soundPads=Control $panel 'BoardSoundPads'
            $left=$levels.TransformToAncestor($panel).TransformBounds([Windows.Rect]::new($levels.RenderSize))
            $right=$soundPads.TransformToAncestor($panel).TransformBounds([Windows.Rect]::new($soundPads.RenderSize))
            $panelBox=[Windows.Rect]::new($panel.RenderSize)
            Check ($panelBox.Contains($left) -and $panelBox.Contains($right) -and $left.Right -le $right.Left -and [Math]::Abs($left.Top-$right.Top) -le 1 -and
                $left.Width -gt 0 -and $right.Width -gt 0) "Overlay columns overlap or stack in $view at $width"
            $null=Assert-ControlBounds $window.Content (Control $panel 'BoardSettingsClose') 'BoardSettingsClose'
            $pads=@{}
            foreach ($id in $select.Keys) {
                $nameBox=Assert-ControlBounds $window.Content $select[$id] "BoardSelect_$id"
                if ($preview.ContainsKey($id)) {
                    $pads[$id]=Assert-ControlBounds $window.Content $preview[$id] "BoardPreview_$id"
                    Check ($nameBox.Top -ge $pads[$id].Bottom-1 -and $nameBox.Left -lt $pads[$id].Right -and
                        $nameBox.Right -gt $pads[$id].Left) "Name detached from $id pad"
                }
            }
            Check ($pads.fart.Right -le $pads.bell.Left -and $pads.pulse.Right -le $pads.rise.Left -and
                $pads.fart.Bottom -le $pads.pulse.Top -and [Math]::Abs($pads.fart.Top-$pads.bell.Top) -le 1 -and
                [Math]::Abs($pads.pulse.Top-$pads.rise.Top) -le 1 -and [Math]::Abs($pads.fart.Left-$pads.pulse.Left) -le 1 -and
                [Math]::Abs($pads.bell.Left-$pads.rise.Left) -le 1) "Expected two columns of sound pads in $view at $width"
            foreach ($id in 'BoardVolumeSlider','BoardTextSpeedSlider') {
                $null=Assert-ControlBounds $window.Content (Control $window $id) $id
            }
            Capture $window "board-settings-$view-$width.png"
        }
    }
    $slider=Control $window 'BoardVolumeSlider'
    $percent=Control $window 'BoardVolumePercent'
    $path=Join-Path $app.Root 'board-chime-volume.txt'
    Check ($slider.Value -eq 200 -and $percent.Text -ceq '200%' -and !(Test-Path $path)) 'Default gain or read-only opening failed'
    Check ($slider.Focusable -and [Windows.Automation.AutomationProperties]::GetName($slider) -and $slider.Minimum -eq 0 -and $slider.Maximum -eq 400) 'Inaccessible gain range'
    $speed=Control $window 'BoardTextSpeedSlider'
    $speedPercent=Control $window 'BoardTextSpeedPercent'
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
    Check ($escape.Handled -and !$gain.IsChecked -and !$slider.IsVisible -and $link.IsKeyboardFocused) 'Escape did not return focus to conversation sound link'
    [IO.File]::WriteAllText($path,'73')
    $gain.IsChecked=$true
    Check ($slider.Value -eq 73 -and $speed.Value -eq 399) 'Reopen ignored stored gain'
    $window.Width=$window.MinWidth
    $window.UpdateLayout()
    Check ($slider.ActualWidth -gt 75 -and $gain.ActualWidth -ge 32) 'Compact gain control clipped'
    Check ($speed.ActualWidth -eq $slider.ActualWidth -and $speedPercent.ActualWidth -gt 20) 'Compact speed control clipped'
    Select-Pad $select.mute
    foreach ($id in 'fart','bell','pulse','rise') {
        Click $preview[$id]
        $stream=Field boardPreviewStream
        $expected=$type.Assembly.GetType('OfficeChat.BoardSounds')::Wave($id,73)
        Check ((Field boardPreview) -and $stream -and [Convert]::ToBase64String($stream.ToArray()) -ceq [Convert]::ToBase64String($expected)) "Wrong preview waveform or gain for $id"
        Check ($select.mute.IsChecked -and (Snapshot).board_sound -ceq 'mute') "Previewing $id changed selection"
    }
    $gain.IsChecked=$false
    Check (!$stream.CanRead -and !(Field boardPreview)) 'Closing settings retained preview'
    Check (!$stream.CanRead -and !(Field boardPreview)) 'Closing retained preview resources'
    [IO.File]::WriteAllText($path,'401')
    [IO.File]::WriteAllText($speedPath,'49')
    $gain.IsChecked=$true
    Check ($slider.Value -eq 200 -and $speed.Value -eq 100 -and [IO.File]::ReadAllText($speedPath) -ceq '49' -and [IO.File]::ReadAllText($path) -ceq '401') 'Invalid gain fallback mutated storage'
    $gain.IsChecked=$false
    $window.Width=900
    $button=Field composerAttention
    Check ($button.Visibility -eq 'Visible' -and $button.IsEnabled) 'Board picker unavailable'
    Click $button
    $menu=Field attentionMenu
    Check ($menu.Items.Count -eq 1 -and $menu.Items[0].Header -ceq $peer.name) 'Incorrect eligible peers'
    $item=$menu.Items[0]
    Check ($item.IsCheckable -and !$item.IsChecked) 'Expected unchecked peer'
    $item.IsChecked=$true
    $item.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
    $menu.IsOpen=$false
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
    Click $button
    $menu=Field attentionMenu
    $menu.Items[$menu.Items.Count-1].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
    $menu.IsOpen=$false
    Check (!(Snapshot).attention_recipients -and (Field composerSend).IsEnabled) 'Cannot remove stale selection'
    Invoke-Composer ApplyComposerDraft @((Data $draft))
    Invoke-Composer UpdateComposerControls
    (Field composerBoard).IsChecked=$false
    (Field composerBoard).IsChecked=$true
    Check (!(Snapshot).attention_recipients) 'Board toggle retained attention'
    Invoke-Composer ApplyComposerDraft @((Data $draft))
    Invoke-Composer ResetComposerDraft
    Check (!(Snapshot).attention_recipients -and (Snapshot).board_sound -ceq 'fart') 'Reset retained board settings'
    $draft.PSObject.Properties.Remove('board_sound')
    Invoke-Composer ApplyComposerDraft @((Data $draft))
    Check ((Snapshot).board_sound -ceq 'fart') 'Legacy draft default'
    'PASS board sound presets, local preview, draft isolation, map and conversation actions, narrow and normal layouts; board volume and text speed ranges, keyboard, persistence, failed save and compact layout; board picker eligibility, count, snapshot, parked restore, pin rotation, board toggle and reset'
} finally {
    if ($window) {$type.GetField('composerExit',$flags).SetValue($app,$true);$window.Close()}
    [IO.Directory]::Delete($app.Root,$true)
}
