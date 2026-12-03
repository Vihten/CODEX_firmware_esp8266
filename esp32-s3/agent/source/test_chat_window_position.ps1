#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot (Join-Path $env:TEMP ('lf-position-'+[guid]::NewGuid()))
function Get-TrustRoster { @{self_id='00000001'; agents=@(@{id='board';online=$true}); candidates=@()} }
function Assert-Position($message) {
    if ($form.Location -ne $chosen) { throw "$message moved the window from $chosen to $($form.Location)" }
}
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
public static class ChatPaintProbe {
    [DllImport("dwmapi.dll", PreserveSig=false)]
    public static extern void DwmFlush();
    [DllImport("user32.dll")]
    static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll")]
    static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr w, IntPtr l);
    [StructLayout(LayoutKind.Sequential)]
    struct TitleBarInfo {
        public int Size, Left, Top, Right, Bottom;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst=6)] public int[] States;
    }
    [DllImport("user32.dll", SetLastError=true)]
    static extern bool GetTitleBarInfo(IntPtr hwnd, ref TitleBarInfo info);
    public static Rectangle Caption(IntPtr hwnd) {
        if ((GetWindowLong(hwnd,-16) & 0xc00000) != 0xc00000)
            throw new Exception("Composer HWND is missing WS_CAPTION");
        if ((GetWindowLong(hwnd,-20) & 0x02000000) != 0)
            throw new Exception("Composer HWND still has WS_EX_COMPOSITED");
        var info = new TitleBarInfo { Size=Marshal.SizeOf(typeof(TitleBarInfo)), States=new int[6] };
        if (!GetTitleBarInfo(hwnd, ref info))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        var bar = Rectangle.FromLTRB(info.Left, info.Top, info.Right, info.Bottom);
        int x = bar.Left + bar.Width/2, y = bar.Top + bar.Height/2;
        if (bar.Width <= 0 || bar.Height <= 0 ||
            SendMessage(hwnd,0x84,IntPtr.Zero,new IntPtr((x & 0xffff) | (y << 16))).ToInt32() != 2)
            throw new Exception("Missing native HTCAPTION at " + bar);
        return bar;
    }
    public static bool Near(Color a, Color b, int tolerance) {
        return Math.Abs(a.R-b.R)<=tolerance && Math.Abs(a.G-b.G)<=tolerance && Math.Abs(a.B-b.B)<=tolerance;
    }
    public static void NoBleed(Bitmap image) {
        // Exclude only the outer corners where DWM can round the window.
        for (int y=0; y<image.Height; y++)
            for (int x=0; x<image.Width; x++) {
                if ((x<10 || x>=image.Width-10) && (y<10 || y>=image.Height-10)) continue;
                if (Near(image.GetPixel(x,y), Color.Magenta, 16))
                    throw new Exception("Magenta desktop bleed at capture pixel "+x+","+y);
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
    $local = $control.PointToScreen($rect.Location)
    $local.Offset(-$screenRect.X,-$screenRect.Y)
    $region = [Drawing.Rectangle]::new($local,$rect.Size)
    $count = [ChatPaintProbe]::Count($image,$region,$color,$tolerance)
    if ($count -lt $minimum) { throw "$name at $region has $count matching pixels; expected at least $minimum" }
}
function Assert-WindowPaint($phase,[bool]$expanded) {
    # Synchronize once with the compositor. Never pump, repaint or retry a failed visible frame.
    [ChatPaintProbe]::DwmFlush()
    $client = $form.RectangleToScreen($form.ClientRectangle)
    $caption = [ChatPaintProbe]::Caption($form.Handle)
    if ($caption.Bottom -gt $client.Top -or -not $form.Bounds.Contains($caption)) {
        throw "$phase native caption $caption outside non-client frame above $client"
    }
    $screenRect = [Drawing.Rectangle]::FromLTRB($client.Left,$caption.Top,$client.Right,$client.Bottom)
    if (-not $backdrop.Bounds.Contains($screenRect) -or -not $area.Contains($screenRect)) {
        throw "$phase requires the full chat client and caption on screen over the magenta backdrop"
    }
    $image = [Drawing.Bitmap]::new($screenRect.Width,$screenRect.Height)
    $graphics = [Drawing.Graphics]::FromImage($image)
    try {
        [ChatPaintProbe]::DwmFlush()
        $graphics.CopyFromScreen($screenRect.Location,[Drawing.Point]::Empty,$image.Size)
        [ChatPaintProbe]::NoBleed($image)
        Assert-Pixels 'outer padding' $form ([Drawing.Rectangle]::new(2,[int]($form.ClientSize.Height/2),3,4)) $form.BackColor 10 8
        Assert-Pixels 'map padding' $grid ([Drawing.Rectangle]::new(2,[int]($grid.Height/2),3,4)) $grid.BackColor 10 8
        $left = $grid.GetControlFromPosition(1,1)
        $right = $grid.GetControlFromPosition(3,1)
        $aisle = [Drawing.Rectangle]::new([int](($left.Right+$right.Left)/2)-2,[int](($left.Top+$left.Bottom)/2),4,4)
        Assert-Pixels 'aisle between desks' $grid $aisle $grid.BackColor 14 8
        if ($draft.Visible -ne $expanded -or $send.Visible -ne $expanded) { throw 'Incorrect composer mode' }
        if (-not $expanded) {
            Assert-Pixels 'compact broadcast action' $writeAll $writeAll.ClientRectangle $writeAll.ForeColor 8 35
            Assert-Pixels 'compact recipient' $board $board.ClientRectangle $board.ForeColor 8 35
            return
        }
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
    } catch {
        throw ("${phase}: " + $_.Exception.Message)
    } finally { $graphics.Dispose(); $image.Dispose() }
}
function Test-Reopen($phase,[bool]$expanded) {
    $covered = $form.Bounds
    $form.Hide()
    $backdrop.Activate()
    [Windows.Forms.Application]::DoEvents()
    [ChatPaintProbe]::DwmFlush()
    $probe = [Drawing.Bitmap]::new($covered.Width,$covered.Height)
    $graphics = [Drawing.Graphics]::FromImage($probe)
    try {
        $all = [Drawing.Rectangle]::new([Drawing.Point]::Empty,$probe.Size)
        $wait = [Diagnostics.Stopwatch]::StartNew()
        do {
            [Windows.Forms.Application]::DoEvents()
            $graphics.CopyFromScreen($covered.Location,[Drawing.Point]::Empty,$probe.Size)
            $matching = [ChatPaintProbe]::Count($probe,$all,[Drawing.Color]::Magenta,8)
            if ($matching -eq $covered.Width*$covered.Height) { break }
            if ($wait.ElapsedMilliseconds -ge 2000) {
                throw "$phase saw $matching backdrop pixels in $covered while hidden"
            }
            Start-Sleep -Milliseconds 15
        } while ($true)
    } finally { $graphics.Dispose(); $probe.Dispose() }
    Open-ChatWindow
    Assert-WindowPaint $phase $expanded
    Assert-Position $phase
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
    $backdrop.Bounds = $area
    $backdrop.Show()
    $form.Owner = $backdrop
    $form.Location = $chosen
    $form.TopMost = $true
    $form.Activate()
    foreach ($open in @($true,$false)) {
        Set-ComposerMode $open
        Assert-Position 'Changing composer mode'
    }
    foreach ($cycle in 1..3) { Test-Reopen "Compact reopen $cycle" $false }
    Set-DeliveryView ([guid]::NewGuid().ToString()) @('board') $false
    $board.GetType().GetMethod('OnClick',[Reflection.BindingFlags]'Instance,NonPublic').Invoke($board,@([EventArgs]::Empty))
    if (-not $board.Checked -or -not $draft.Visible) { throw 'Recipient selection did not open the editor' }
    $draft.Text = 'one'
    [Windows.Forms.Application]::DoEvents()
    Assert-Position 'Selecting a recipient'
    Assert-WindowPaint 'After selection' $true
    $shortHeight = $form.Height
    $draft.Text = "one`r`ntwo`r`nthree`r`nfour`r`nfive"
    [Windows.Forms.Application]::DoEvents()
    Assert-Position 'Word wrap'
    if ($form.Height -le $shortHeight) { throw 'Multiline draft did not resize the window' }
    Assert-WindowPaint 'After resize' $true
    $expectedDraft = $draft.Text
    foreach ($cycle in 1..3) {
        Test-Reopen "Expanded reopen $cycle" $true
        if ($draft.Text -cne $expectedDraft) { throw "Expanded reopen $cycle changed the draft" }
    }
    'PASS: native caption, position and desktop paint after selection, resize and three reopens per mode.'
} finally {
    if ($form) { $form.Dispose() }
    $backdrop.Dispose()
    [OfficeChatDpi]::Restore($dpi)
}
