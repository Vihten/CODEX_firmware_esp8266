#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$mailbox = Join-Path ([IO.Path]::GetTempPath()) ('chat-history-maximize-' + [guid]::NewGuid())
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $mailbox

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
public static class JournalCaptionProbe {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern IntPtr SendMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential)]
    struct TitleBarInfo {
        public int Size;
        public Rect Bar;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst=6)] public int[] State;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst=6)] public Rect[] Parts;
    }
    [DllImport("user32.dll", EntryPoint="SendMessageW")]
    static extern IntPtr ReadTitleBar(IntPtr hwnd, uint msg, IntPtr unused, ref TitleBarInfo info);
    static TitleBarInfo TitleBar(IntPtr hwnd) {
        var info = new TitleBarInfo { Size=Marshal.SizeOf(typeof(TitleBarInfo)), State=new int[6], Parts=new Rect[6] };
        ReadTitleBar(hwnd, 0x033F, IntPtr.Zero, ref info); // WM_GETTITLEBARINFOEX
        return info;
    }
    static IntPtr ScreenPoint(int x, int y) {
        return new IntPtr((x & 0xffff) | ((y & 0xffff) << 16));
    }
    public static Rectangle CheckClose(IntPtr hwnd) {
        var info = TitleBar(hwnd);
        var close = info.Parts[5]; // TITLEBARINFOEX close element
        var bounds = Rectangle.FromLTRB(close.Left,close.Top,close.Right,close.Bottom);
        if (bounds.Width <= 0 || bounds.Height <= 0 || (info.State[5] & 0x18001) != 0)
            throw new InvalidOperationException("Native close button unavailable: " + bounds + ", state " + info.State[5]);
        var xy = ScreenPoint(close.Left + bounds.Width/2, close.Top + bounds.Height/2);
        var hit = SendMessage(hwnd, 0x0084, IntPtr.Zero, xy); // WM_NCHITTEST
        if (hit.ToInt32() != 20) throw new InvalidOperationException("Expected HTCLOSE, got " + hit + " at " + bounds);
        return bounds;
    }
    public static void Close(IntPtr hwnd) {
        SendMessage(hwnd, 0x0112, new IntPtr(0xf060), IntPtr.Zero); // WM_SYSCOMMAND, SC_CLOSE
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll", SetLastError=true)]
    static extern bool GetClientRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll", SetLastError=true)]
    static extern bool ClientToScreen(IntPtr hwnd, ref Point point);
    public static Rectangle ClientBounds(IntPtr hwnd) {
        Rect client;
        Point origin = Point.Empty;
        if (!GetClientRect(hwnd, out client) || !ClientToScreen(hwnd, ref origin))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        return new Rectangle(origin.X, origin.Y, client.Right-client.Left, client.Bottom-client.Top);
    }
    public static void DoubleClick(IntPtr hwnd) {
        var bar = TitleBar(hwnd).Bar;
        IntPtr xy = ScreenPoint((bar.Left + bar.Right)/2, (bar.Top + bar.Bottom)/2);
        IntPtr hit = SendMessage(hwnd, 0x0084, IntPtr.Zero, xy); // WM_NCHITTEST
        if (hit.ToInt32() != 2) throw new InvalidOperationException("Expected HTCAPTION, got " + hit);
        SendMessage(hwnd, 0x00A3, hit, xy); // WM_NCLBUTTONDBLCLK
    }
}
'@

$failures = [Collections.Generic.List[string]]::new()
function Check($ok,[string]$message) {
    if (-not $ok) { $failures.Add($message) }
}
function Invoke-CaptionDoubleClick {
    [JournalCaptionProbe]::DoubleClick($journal.Handle)
    [Windows.Forms.Application]::DoEvents()
}
function Check-CloseButton([string]$phase) {
    $bounds = [JournalCaptionProbe]::CheckClose($journal.Handle)
    Check ($area.Contains($bounds)) "$phase native close button $bounds outside $area"
}

$previousDpi = [OfficeChatDpi]::Enter()
try {
    Initialize-Mailbox
    foreach ($screen in [Windows.Forms.Screen]::AllScreens) {
        $area = $screen.WorkingArea
        $location = [Drawing.Point]::new(($area.Left + 32),($area.Top + 40))
        # Windows reserves caption and frame pixels from the visible work area.
        # Measure the stock sizable frame under the same monitor and DPI context.
        $reference = [Windows.Forms.Form]::new()
        try {
            $reference.StartPosition = 'Manual'
            $reference.Location = $location
            $reference.ShowInTaskbar = $false
            $reference.Show()
            $reference.WindowState = 'Maximized'
            [Windows.Forms.Application]::DoEvents()
            $expected = [JournalCaptionProbe]::ClientBounds($reference.Handle)
        } finally { $reference.Dispose() }
        Show-History
        $journal = $historyWindow
        $journal.Location = $location
        $journal.Activate()
        [Windows.Forms.Application]::DoEvents()
        $normal = $journal.Bounds
        $monitor = $screen.DeviceName
        Check ([Windows.Forms.Screen]::FromHandle($journal.Handle).DeviceName -eq $monitor) "Journal failed to move to $monitor"
        for ($cycle = 1; $cycle -le 3; $cycle++) {
            $phase = "$monitor cycle $cycle"
            Invoke-CaptionDoubleClick
            $client = [JournalCaptionProbe]::ClientBounds($journal.Handle)
            Check ($journal.WindowState -eq 'Maximized') "$phase failed to maximize"
            Check ($area.Contains($client) -and $client -eq $expected) "$phase maximized client $client expected $expected in $area"
            Check ($journal.RestoreBounds -eq $normal) "$phase RestoreBounds $($journal.RestoreBounds) expected $normal"
            Check-CloseButton "$phase maximized"

            Invoke-CaptionDoubleClick
            Check ($journal.WindowState -eq 'Normal' -and $journal.Bounds -eq $normal) "$phase restored to $($journal.WindowState) $($journal.Bounds) expected $normal"
            Check-CloseButton "$phase restored"
        }
        [JournalCaptionProbe]::Close($journal.Handle)
        Check ($journal.IsDisposed -and $null -eq $historyWindow) "$monitor native close left the journal open"
        Write-Host "$monitor working area $area, native maximized client $expected, normal bounds $normal"
    }
    if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
    'PASS: three native caption maximize/restore cycles and native close on every monitor.'
} finally {
    if ($historyWindow) { $historyWindow.Dispose() }
    [OfficeChatDpi]::Restore($previousDpi)
    # Remove only the empty directories created by Initialize-Mailbox in this fixture.
    foreach ($folder in 'inbox','outbox','seen') {
        $path = Join-Path $mailbox $folder
        if ([IO.Directory]::Exists($path)) { [IO.Directory]::Delete($path) }
    }
    if ([IO.Directory]::Exists($mailbox)) { [IO.Directory]::Delete($mailbox) }
}
