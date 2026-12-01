#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot (Join-Path $env:TEMP ('lf-position-'+[guid]::NewGuid()))
function Get-TrustRoster { @{self_id='00000001'; agents=@(@{id='board';online=$true}); candidates=@()} }
function Assert-Position($message) {
    [Windows.Forms.Application]::DoEvents()
    if ($form.Location -ne $chosen) { throw "$message moved the window from $chosen to $($form.Location)" }
}
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
public static class ChatPaintProbe {
    public static bool Near(Color a, Color b, int tolerance) {
        return Math.Abs(a.R-b.R)<=tolerance && Math.Abs(a.G-b.G)<=tolerance && Math.Abs(a.B-b.B)<=tolerance;
    }
    public static void NoBleed(Bitmap image) {
        // Exclude only the outer corners where DWM can round the window.
        for (int y=0; y<image.Height; y++)
            for (int x=0; x<image.Width; x++) {
                if ((x<10 || x>=image.Width-10) && (y<10 || y>=image.Height-10)) continue;
                if (Near(image.GetPixel(x,y), Color.Magenta, 16))
                    throw new Exception("Magenta desktop bleed at client pixel "+x+","+y);
            }
    }
    public static int Count(Bitmap image, Rectangle area, Color color, int tolerance) {
        int count=0;
        for (int y=area.Top; y<area.Bottom; y++)
            for (int x=area.Left; x<area.Right; x++)
                if (Near(image.GetPixel(x,y),color,tolerance)) count++;
        return count;
    }
}
'@
function Assert-Pixels($name,$control,$rect,$color,$minimum,$tolerance) {
    if (-not $control.Visible -or -not $control.ClientRectangle.Contains($rect)) { throw "$name probe outside visible control: $rect" }
    $local = $form.PointToClient($control.PointToScreen($rect.Location))
    $region = [Drawing.Rectangle]::new($local,$rect.Size)
    $count = [ChatPaintProbe]::Count($image,$region,$color,$tolerance)
    if ($count -lt $minimum) { throw "$name at $region has $count matching pixels; expected at least $minimum" }
}
function Assert-WindowPaint($phase) {
    $screenRect = $form.RectangleToScreen($form.ClientRectangle)
    if (-not $backdrop.Bounds.Contains($screenRect) -or -not $area.Contains($screenRect)) {
        throw "$phase requires the full chat client on screen over the magenta backdrop"
    }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Forms.Application]::DoEvents()
        $image = [Drawing.Bitmap]::new($form.ClientSize.Width,$form.ClientSize.Height)
        $graphics = [Drawing.Graphics]::FromImage($image)
        try {
            $graphics.CopyFromScreen($form.PointToScreen([Drawing.Point]::Empty),[Drawing.Point]::Empty,$image.Size)
            [ChatPaintProbe]::NoBleed($image)
            Assert-Pixels 'caption' $form.CaptionStrip ([Drawing.Rectangle]::new([int]($form.CaptionStrip.Width*.65),8,4,3)) $form.CaptionStrip.BackColor 10 8
            Assert-Pixels 'outer padding' $form ([Drawing.Rectangle]::new(2,[int]($form.ClientSize.Height/2),3,4)) $form.BackColor 10 8
            Assert-Pixels 'map padding' $grid ([Drawing.Rectangle]::new(2,[int]($grid.Height/2),3,4)) $grid.BackColor 10 8
            $left = $grid.GetControlFromPosition(1,1)
            $right = $grid.GetControlFromPosition(3,1)
            $aisle = [Drawing.Rectangle]::new([int](($left.Right+$right.Left)/2)-2,[int](($left.Top+$left.Bottom)/2),4,4)
            Assert-Pixels 'aisle between desks' $grid $aisle $grid.BackColor 14 8
            $lastLine = $draft.GetPositionFromCharIndex($draft.GetFirstCharIndexFromLine($draft.Lines.Count-1))
            $textArea = [Drawing.Rectangle]::new($lastLine.X,$lastLine.Y,65,[Math]::Min($draft.LinePixels,$draft.Height-$lastLine.Y))
            $lineStart = $draft.GetFirstCharIndexFromLine($draft.Lines.Count-1)
            $highlighted = ($draft.Focused -or -not $draft.HideSelection) -and
                $draft.SelectionStart -le $lineStart -and ($draft.SelectionStart+$draft.SelectionLength) -eq $draft.TextLength
            if ($highlighted) {
                # Native EDIT may select all when the form is activated again.
                Assert-Pixels 'selected editor text background' $draft $textArea ([Drawing.SystemColors]::Highlight) 10 24
                $selectionInk = [Drawing.Rectangle]::new($textArea.X,$textArea.Y,[Math]::Min(15,$textArea.Width),$textArea.Height)
                Assert-Pixels 'selected editor text' $draft $selectionInk ([Drawing.SystemColors]::HighlightText) 6 40
            } else {
                Assert-Pixels 'last editor line' $draft $textArea $draft.ForeColor 6 40
            }
            $receipt = $deliveryResults.Controls['board']
            Assert-Pixels 'receipt text' $receipt $receipt.ClientRectangle $receipt.ForeColor 8 35
            # The custom controls use theme colors; in high contrast Windows paints native buttons.
            $system = [Windows.Forms.SystemInformation]::HighContrast
            $boardInk = if ($system) { [Drawing.SystemColors]::ControlText } else { $board.AccentColor }
            $sendInk = if ($system) { [Drawing.SystemColors]::ControlText } else { $send.ForeColor }
            foreach ($pair in @(@($board,$boardInk,'selected recipient'),@($send,$sendInk,'footer send caption'))) {
                $button = $pair[0]
                $middle = [Drawing.Rectangle]::new([int]($button.Width/4),[int]($button.Height/4),[int]($button.Width/2),[int]($button.Height/2))
                Assert-Pixels $pair[2] $button $middle $pair[1] 8 35
            }
            if (-not $system) {
                Assert-Pixels 'selected recipient fill' $board $board.ClientRectangle $board.FlatAppearance.CheckedBackColor 100 16
                Assert-Pixels 'footer button fill' $send $send.ClientRectangle $send.BackColor 100 25
            }
            return
        } catch {
            if ($clock.ElapsedMilliseconds -ge 2000) { throw ("${phase}: " + $_.Exception.Message) }
        } finally { $graphics.Dispose(); $image.Dispose() }
        Start-Sleep -Milliseconds 30
    } while ($true)
}
$dpi = [OfficeChatDpi]::Enter()
$backdrop = New-Object Windows.Forms.Form
try {
    $backdrop.ShowInTaskbar = $false
    $backdrop.StartPosition = 'Manual'
    $backdrop.TopMost = $true
    $backdrop.FormBorderStyle = 'None'
    $backdrop.BackColor = [Drawing.Color]::Magenta
    New-ChatWindow
    Open-ChatWindow
    $area = [Windows.Forms.Screen]::FromControl($form).WorkingArea
    $chosen = [Drawing.Point]::new($area.Left + 24,$area.Top + 30)
    $backdrop.Bounds = [Drawing.Rectangle]::new($chosen,[Drawing.Size]::new($form.Width,$form.Height+175))
    $backdrop.Show()
    $form.Owner = $backdrop
    $form.Location = $chosen
    $form.TopMost = $true
    $form.Activate()
    foreach ($open in @($true,$false)) {
        Set-ComposerMode $open
        Assert-Position 'Changing composer mode'
    }
    Set-DeliveryView ([guid]::NewGuid().ToString()) @('board') $false
    $board.GetType().GetMethod('OnClick',[Reflection.BindingFlags]'Instance,NonPublic').Invoke($board,@([EventArgs]::Empty))
    if (-not $board.Checked -or -not $draft.Visible) { throw 'Recipient selection did not open the editor' }
    $draft.Text = 'one'
    Assert-Position 'Selecting a recipient'
    Assert-WindowPaint 'After selection'
    $shortHeight = $form.Height
    $draft.Text = "one`r`ntwo`r`nthree`r`nfour`r`nfive"
    Assert-Position 'Word wrap'
    if ($form.Height -le $shortHeight) { throw 'Multiline draft did not resize the window' }
    Assert-WindowPaint 'After resize'
    $coveredPoint = $form.PointToScreen([Drawing.Point]::new(25,40))
    $form.Hide()
    $backdrop.Activate()
    $probe = [Drawing.Bitmap]::new(1,1)
    $g = [Drawing.Graphics]::FromImage($probe)
    try {
        $wait = [Diagnostics.Stopwatch]::StartNew()
        do {
            [Windows.Forms.Application]::DoEvents()
            $g.CopyFromScreen($coveredPoint,[Drawing.Point]::Empty,$probe.Size)
            if ([ChatPaintProbe]::Near($probe.GetPixel(0,0),[Drawing.Color]::Magenta,8)) { break }
            if ($wait.ElapsedMilliseconds -ge 2000) { throw 'Magenta backdrop did not become visible while chat was hidden' }
            Start-Sleep -Milliseconds 30
        } while ($true)
    } finally { $g.Dispose(); $probe.Dispose() }
    Open-ChatWindow
    Assert-Position 'Reopening from tray'
    if (-not $draft.Visible -or $draft.TextLength -eq 0) { throw 'Reopening hid the current draft' }
    Assert-WindowPaint 'After hide/show'
    'PASS: position and desktop paint verified after selection, resize and hide/show.'
} finally {
    if ($form) { $form.Dispose() }
    $backdrop.Dispose()
    [OfficeChatDpi]::Restore($dpi)
}
