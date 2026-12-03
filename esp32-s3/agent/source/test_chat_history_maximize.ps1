#requires -Version 5.1
param([string]$PreviewPath)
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

function Write-JournalFixture($folder,$message,[int]$minute) {
    $path = Join-Path $mailbox "$folder/$($message.id).json"
    [IO.File]::WriteAllText($path,($message | ConvertTo-Json -Depth 4))
    [IO.File]::SetLastWriteTime($path,[datetime]::new(2026,12,3,9,0,0).AddMinutes($minute))
}
function Check-FeedLayout([string]$phase) {
    $sidebar = $journal.RectangleToClient($historyPeers.RectangleToScreen($historyPeers.ClientRectangle))
    $feed = $journal.RectangleToClient($historyFeed.RectangleToScreen($historyFeed.ClientRectangle))
    Check ($journal.ClientRectangle.Contains($sidebar) -and $journal.ClientRectangle.Contains($feed) -and
        $sidebar.Right -le $feed.Left -and $feed.Width -gt $sidebar.Width) "$phase sidebar or feed clipped/overlapping"
    $previousBottom = [int]::MinValue
    foreach ($row in @($historyFeed.Controls | Where-Object Tag | Sort-Object Top)) {
        $body = $row.Controls['MessageBody']
        $copy = $row.Controls['CopyMessage']
        Check ($row.Top -ge $previousBottom -and $row.Left -ge 0 -and $row.Right -le $historyFeed.ClientSize.Width) "$phase message panel overlapped or clipped horizontally"
        $previousBottom = $row.Bottom
        Check ($body.Visible -and $body.ReadOnly -and $copy.Visible -and $copy.AccessibleName -and
            $row.ClientRectangle.Contains($body.Bounds) -and $row.ClientRectangle.Contains($copy.Bounds) -and
            !$body.Bounds.IntersectsWith($copy.Bounds)) "$phase message body or copy action clipped/overlapping"
        $last = $body.GetPositionFromCharIndex([Math]::Max(0,$body.TextLength-1))
        Check ($last.Y -ge 0 -and ($last.Y + $body.Font.Height) -le $body.ClientSize.Height + 2) "$phase last fixture line clipped"
    }
}
$previousDpi = [OfficeChatDpi]::Enter()
try {
    Initialize-Mailbox
    $peer = '0A0B0C01'
    $other = '0A0B0C02'
    $group = [guid]::NewGuid().ToString()
    $incoming = [guid]::NewGuid().ToString()
    $reply = [guid]::NewGuid().ToString()
    $elsewhere = [guid]::NewGuid().ToString()
    Write-JournalFixture seen @{id=$incoming;sender_id=$peer;sender_name='Олена';text="План на четвер готовий.`nПеревірте, будь ласка, час зустрічі."} 10
    Write-JournalFixture outbox @{id=$group;recipient_ids=@($peer,$other);text='Зустрічаємося о 14:30. Обговоримо макет і підписи до схеми.'} 14
    Write-JournalFixture inbox @{id=$reply;sender_id=$peer;sender_name='Олена';text='Час підходить. Візьму роздруковану схему.'} 18
    Write-JournalFixture inbox @{id=$elsewhere;sender_id=$other;sender_name='Максим';text='Я теж буду на зустрічі.'} 21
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
        $option = @($historyPeers.Items | Where-Object { $_.Id -ceq $peer })
        Check ($option.Count -eq 1 -and $option[0].Label.Contains('Олена')) 'Legacy group ID and named sender did not resolve to one sidebar conversation'
        $historyPeers.SelectedItem = $option[0]
        [Windows.Forms.Application]::DoEvents()
        $names = @($historyFeed.Controls | Where-Object Tag | Sort-Object Top | ForEach-Object Name)
        Check (($names -join ',') -ceq "$incoming,sent-$group,$reply") 'Peer feed lost chronology, duplicated group send, or included unrelated message'
        if (!$extra) {
            $extra = [guid]::NewGuid().ToString()
            Write-JournalFixture inbox @{id=$extra;sender_id=$other;sender_name='Максим';text='Дякую за уточнення.'} 24
            Update-Journal
            $unreadIds = Get-UnreadJournalIds
            Check ($unreadIds.ContainsKey($elsewhere) -and $unreadIds.ContainsKey($extra) -and
                !$historyFeed.Controls[$extra] -and $historyPeers.SelectedItem.Id -ceq $peer) 'Passive refresh marked unrelated messages read or changed peer filter'
            $historyPeers.SelectedItem = @($historyPeers.Items | Where-Object Id -ceq $other)[0]
            Check ($historyCurrentId -ceq $elsewhere -and $historyUnread.Enabled -and
                (Get-UnreadJournalIds).ContainsKey($extra)) 'Opening peer did not select only its oldest unread'
            $historyUnread.PerformClick()
            Check ($historyCurrentId -ceq $extra -and !$historyUnread.Enabled -and
                [IO.File]::Exists((Join-Path $mailbox "read/$extra.json"))) 'Unread action did not navigate and persist the last unread'
            $historyPeers.SelectedItem = @($historyPeers.Items | Where-Object Id -ceq $peer)[0]
        }
        $defaultSize = $journal.Size
        $journal.Size = $journal.MinimumSize
        [Windows.Forms.Application]::DoEvents()
        Check-FeedLayout 'minimum size'
        $journal.Size = $defaultSize
        [Windows.Forms.Application]::DoEvents()
        Check-FeedLayout 'normal'
        if ($PreviewPath) {
            $image = [Drawing.Bitmap]::new($journal.Width,$journal.Height)
            try {
                $journal.DrawToBitmap($image,[Drawing.Rectangle]::new([Drawing.Point]::Empty,$image.Size))
                $image.Save($PreviewPath,[Drawing.Imaging.ImageFormat]::Png)
            } finally { $image.Dispose() }
        }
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
            Check-FeedLayout "$phase maximized"

            Invoke-CaptionDoubleClick
            Check ($journal.WindowState -eq 'Normal' -and $journal.Bounds -eq $normal) "$phase restored to $($journal.WindowState) $($journal.Bounds) expected $normal"
            Check-CloseButton "$phase restored"
        }
        [JournalCaptionProbe]::Close($journal.Handle)
        Check ($journal.IsDisposed -and $null -eq $historyWindow) "$monitor native close left the journal open"
        Write-Host "$monitor working area $area, native maximized client $expected, normal bounds $normal"
    }
    $archive = @(for ($i=0; $i -lt 36; $i++) {
        $messageId = [guid]::NewGuid().ToString()
        Write-JournalFixture seen @{id=$messageId;sender_id=$peer;sender_name='Олена';text="Повідомлення $($i+1)"} (30+$i)
        $messageId
    })
    Show-History -MessageId $archive[-1]
    $historyPeers.SelectedItem = @($historyPeers.Items | Where-Object Id -ceq $peer)[0]
    [Windows.Forms.Application]::DoEvents()
    Check ($historyFeed.Controls[$archive[-1]] -and $historyOlder.Enabled -and !$historyNewer.Enabled -and
        $historyFeed.Controls.Count -le 24) 'Latest page omitted the newest record or exceeded the page limit'
    $historyOlder.PerformClick()
    Check ($historyFeed.Controls[$incoming] -and !$historyFeed.Controls[$archive[-1]] -and $historyNewer.Enabled) 'Earlier page did not show the oldest record for the active peer'
    $historyNewer.PerformClick()
    Check ($historyFeed.Controls[$archive[-1]] -and !$historyNewer.Enabled) 'Later page did not reach the newest record'

    $historyFeed.AutoScrollPosition = [Drawing.Point]::new(0,100)
    [Windows.Forms.Application]::DoEvents()
    $anchor = $historyFeed.Controls | Where-Object { $_.Bottom -gt 0 } | Sort-Object Top | Select-Object -First 1
    $anchorId = $anchor.Name
    $anchorY = $anchor.Top
    $newest = [guid]::NewGuid().ToString()
    Write-JournalFixture inbox @{id=$newest;sender_id=$peer;sender_name='Олена';text='Нова відповідь.'} 90
    Update-Journal
    Check ($historyFeed.Controls[$anchorId] -and $historyFeed.Controls[$anchorId].Top -eq $anchorY -and
        (Get-UnreadJournalIds).ContainsKey($newest)) 'New arrival moved the reader or marked the new message read'

    $historyFeed.AutoScrollPosition = [Drawing.Point]::new(0,$historyFeed.VerticalScroll.Maximum)
    [Windows.Forms.Application]::DoEvents()
    $tail = [guid]::NewGuid().ToString()
    Write-JournalFixture inbox @{id=$tail;sender_id=$peer;sender_name='Олена';text='Останнє повідомлення.'} 91
    Update-Journal
    $last = $historyFeed.Controls[$tail]
    Check ($last -and $last.Bottom -gt 0 -and $last.Bottom -le $historyFeed.ClientSize.Height -and
        (Get-UnreadJournalIds).ContainsKey($tail)) 'Pinned feed did not follow the new tail or passively marked it read'
    if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
    'PASS: peer feed, unread navigation, pagination, scroll anchoring, and three native maximize/restore cycles on every monitor.'
} finally {
    if ($historyWindow) { $historyWindow.Dispose() }
    [OfficeChatDpi]::Restore($previousDpi)
    $fixture = [IO.Path]::GetFullPath($mailbox)
    if ([IO.Path]::GetDirectoryName($fixture) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($fixture) -match '^chat-history-maximize-[0-9a-f-]{36}$' -and [IO.Directory]::Exists($fixture)) {
        [IO.Directory]::Delete($fixture,$true)
    }
}
