#requires -Version 5.1
param([string]$TestExe)
$ErrorActionPreference = 'Stop'

if (!$TestExe) {
    $stage = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('toast-nav-' + [guid]::NewGuid()))).FullName
    try {
        & (Join-Path $PSScriptRoot 'wpf/build.ps1') -OutputDirectory $stage -CompactWallpaper
        $wrapper = [IO.File]::ReadAllText((Join-Path $stage 'agent_chat_ui.ps1'))
        $packed = [regex]::Match($wrapper, '\$packedExe = ''([A-Za-z0-9+/=]+)''').Groups[1].Value
        if (!$packed) { throw 'Missing packed WPF executable' }
        $exe = Join-Path $stage 'OfficeChat.exe'
        [IO.File]::WriteAllBytes($exe, [Convert]::FromBase64String($packed))
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -TestExe $exe
        if ($LASTEXITCODE) { throw "Toast navigation test failed ($LASTEXITCODE)" }
    } finally {
        [IO.Directory]::Delete($stage, $true)
    }
    return
}

Add-Type -AssemblyName PresentationFramework,System.Windows.Forms
$type = [Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp', $true)
# Simulate a cached bridge row that still advertises reply eligibility.
$entryType = $type.GetNestedType('JournalEntry','NonPublic')
$row = [Collections.Generic.Dictionary[string,object]]::new()
$row['can_reply'] = $true
foreach ($anonymous in $false,$true) {
    $row['text'] = if ($anonymous) { ([string][char]0x2063) + '⟦a⟧' + [char]0x2063 + 'Hello' } else { 'Hello' }
    $entry = [Activator]::CreateInstance($entryType, [object[]]@(,$row))
    if ($entry.CanReply -eq $anonymous) { throw "Wrong popup eligibility for anonymous=$anonymous" }
}

$method = $type.GetMethod('WireToastNavigation', [Reflection.BindingFlags]'Static,NonPublic', $null,
    [type[]]@([Windows.FrameworkElement], [Windows.Controls.Primitives.TextBoxBase], [Action]), $null)
if (!$method) { throw 'Missing ChatApp.WireToastNavigation(FrameworkElement, TextBoxBase, Action)' }

$window = [Windows.Window]::new()
$window.Width = 320
$window.Height = 260
$window.WindowStartupLocation = 'CenterScreen'
$window.ShowInTaskbar = $false
$window.ShowActivated = $false
$window.Topmost = $true
$frame = [Windows.Controls.Border]::new()
$panel = [Windows.Controls.StackPanel]::new()
$window.Content = $frame
$frame.Child = $panel
$label = [Windows.Controls.TextBlock]::new()
$label.Text = 'Incoming message'
$body = [Windows.Controls.RichTextBox]::new()
$body.IsReadOnly = $true
$body.AppendText('Selectable message')
$button = [Windows.Controls.Button]::new()
$caption = [Windows.Controls.TextBlock]::new()
$caption.Text = 'Reply'
$button.Content = $caption
$scroll = [Windows.Controls.Primitives.ScrollBar]::new()
$scroll.Orientation = 'Horizontal'
$reply = [Windows.Controls.TextBox]::new()
$attachment = [Windows.Controls.Button]::new()
$attachmentName = [Windows.Controls.TextBlock]::new()
$attachmentName.Text = 'photo.jpg'
$attachment.Content = $attachmentName
[Windows.Automation.AutomationProperties]::SetAutomationId($attachment, 'OpenAttachment')
foreach ($child in $label,$body,$button,$scroll,$reply,$attachment) { [void]$panel.Children.Add($child) }

$script:opens = 0
$method.Invoke($null, @($frame, $body, [Action]{ $script:opens++ }))
function Pump {
    [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, 'ApplicationIdle')
}
# Position the pointer for GetPosition and IsMouseOver. Only the fixture receives button events.
function Point-At($element, $x, $y) {
    $p = $element.PointToScreen([Windows.Point]::new($x, $y))
    [Windows.Forms.Cursor]::Position = [Drawing.Point]::new([int]$p.X, [int]$p.Y)
    [Windows.Input.Mouse]::Synchronize()
    Pump
}
function Send-Button($target, $phase, $buttonName = 'Left') {
    $event = [Windows.Input.MouseButtonEventArgs]::new([Windows.Input.Mouse]::PrimaryDevice,
        [Environment]::TickCount, [Windows.Input.MouseButton]$buttonName)
    foreach ($prefix in 'Preview','') {
        $event.RoutedEvent = [Windows.Input.Mouse]::("${prefix}Mouse${phase}Event")
        $target.RaiseEvent($event)
        if ($event.Handled) { break }
    }
}
function Check-Open($name, $delta, [scriptblock]$gesture) {
    $before = $script:opens
    & $gesture
    $actual = $script:opens - $before
    if ($actual -ne $delta) { throw "$name expected $delta opens, got $actual" }
    Write-Host "PASS $name"
}

$savedPointer = [Windows.Forms.Cursor]::Position
try {
    $window.Show()
    Pump
    Point-At $label 8 8
    Check-Open 'Unpaired release' 0 { Send-Button $label Up }
    Check-Open 'Frame press' 0 { Send-Button $frame Down }
    Check-Open 'Frame release' 1 { Send-Button $frame Up }
    Check-Open 'Nested label click' 1 { Send-Button $label Down; Send-Button $label Up }
    Check-Open 'Attachment click' 1 { Send-Button $attachmentName Down; Send-Button $attachmentName Up }
    Check-Open 'Right click' 0 { Send-Button $label Down Right; Send-Button $label Up Right }
    $editorSurface = $reply.Template.FindName('PART_ContentHost', $reply)
    $track = $scroll.Template.FindName('PART_Track', $scroll)
    if (!$editorSurface -or !$track) { throw 'Expected WPF editor and scrollbar template parts' }
    foreach ($target in $caption,$editorSurface,$track) {
        Check-Open "Excluded $($target.GetType().Name) press" 0 { Send-Button $target Down; Send-Button $label Up }
        Check-Open "Excluded $($target.GetType().Name) release" 0 { Send-Button $label Down; Send-Button $target Up }
    }
    Point-At $body 12 12
    if (!$body.IsMouseOver) { throw 'Fixture requires an interactive Windows desktop for text selection' }
    $run = $body.Document.Blocks.FirstBlock.Inlines.FirstInline
    Check-Open 'Read-only message click' 1 { Send-Button $run Down; Send-Button $run Up }
    Check-Open 'Read-only selection' 0 {
        Send-Button $run Down
        $body.Selection.Select($run.ContentStart, $run.ContentEnd)
        Send-Button $run Up
    }
    Point-At $label 8 8
    # A synthetic TextBox press can retain capture without a native button-up.
    [void][Windows.Input.Mouse]::Capture($null)
    $body.Selection.Select($run.ContentStart, $run.ContentStart)
    Check-Open 'Baseline before drags' 1 { Send-Button $label Down; Send-Button $label Up }
    Check-Open 'Horizontal drag' 0 {
        Send-Button $label Down
        Point-At $label (12 + [Windows.SystemParameters]::MinimumHorizontalDragDistance) 8
        Send-Button $label Up
    }
    Point-At $label 8 8
    Check-Open 'Vertical drag returning to origin' 0 {
        Send-Button $label Down
        Point-At $label 8 (12 + [Windows.SystemParameters]::MinimumVerticalDragDistance)
        Point-At $label 8 8
        Send-Button $label Up
    }
    Check-Open 'Fresh click after drag' 1 { Send-Button $label Down; Send-Button $label Up }
} finally {
    $window.Close()
    [Windows.Forms.Cursor]::Position = $savedPointer
}
