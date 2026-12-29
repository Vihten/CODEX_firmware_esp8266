#requires -Version 5.1
[CmdletBinding()]
param([string]$MailboxRoot = (Join-Path $env:LOCALAPPDATA 'CodexLanAgent\chat'), [Threading.WaitHandle]$ChatStopEvent,
      [Threading.WaitHandle]$ChatOpenEvent, [switch]$ShowComposer)

. (Join-Path $PSScriptRoot 'agent_update.ps1')
if (-not (Get-Command Get-OfficeChatScript -CommandType Function -ErrorAction Ignore)) {
    . (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
}
# wpf/build.ps1 replaces these two markers in the release staging copy only.
function Read-OfficeChatExecutable([long]$Offset,[int]$Length) {
    $stream = [IO.File]::OpenRead((Join-Path $PSScriptRoot 'agent_chat_ui.ps1'))
    try {
        $stream.Position = $Offset
        $reader = [IO.StreamReader]::new($stream,[Text.Encoding]::ASCII,$false,32768)
        $block = [char[]]::new(32768)
        $stream.Position = $Offset + $Length - 2
        $padding = [int]($stream.ReadByte() -eq 61) + [int]($stream.ReadByte() -eq 61)
        $stream.Position = $Offset
        $output = [byte[]]::new(($Length / 4) * 3 - $padding)
        $used = 0
        while ($Length -gt 0) {
            $n = [Math]::Min($Length,$block.Length)
            if ($reader.ReadBlock($block,0,$n) -ne $n) { throw 'Truncated Office Chat executable' }
            $bytes = [Convert]::FromBase64CharArray($block,0,$n)
            [Array]::Copy($bytes,0,$output,$used,$bytes.Length)
            $used += $bytes.Length
            $Length -= $n
        }
        if ($used -ne $output.Length) { throw 'Invalid Office Chat length' }
        return ,$output
    } finally { $stream.Dispose() }
}

function Start-PackedOfficeChat([string]$exe64,[string]$bridge64) {
    $root = [IO.Path]::GetFullPath($MailboxRoot).TrimEnd('\')
    Initialize-ChatMailbox $root
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $payload = [ordered]@{'OfficeChat.exe'=$null;'Bridge.ps1'=[Convert]::FromBase64String($bridge64)}
        $hashes = @{'Bridge.ps1'=[BitConverter]::ToString($sha.ComputeHash($payload['Bridge.ps1'])).Replace('-','')}
        if ($exe64 -cmatch '^LFUI1:(\d+):(\d+):([0-9A-F]{64})$') {
            $offset = [long]$Matches[1]; $length = [int]$Matches[2]
            $hashes['OfficeChat.exe'] = $Matches[3]
        } else {
            $payload['OfficeChat.exe'] = [Convert]::FromBase64String($exe64)
            $hashes['OfficeChat.exe'] = [BitConverter]::ToString($sha.ComputeHash($payload['OfficeChat.exe'])).Replace('-','')
        }
        $cache = Join-Path $root ("wpf\" + $hashes['OfficeChat.exe'].Substring(0,20) + '-' + $hashes['Bridge.ps1'].Substring(0,20))
        Assert-AgentPlainPath $cache
        [void][IO.Directory]::CreateDirectory($cache)
        $lock = [Threading.Mutex]::new($false,((Get-ChatOpenEventName $root) + '-extract'))
        $held = $false
        try {
            try { $held = $lock.WaitOne(15000) } catch [Threading.AbandonedMutexException] { $held = $true }
            if (-not $held) { throw 'Office Chat extraction timed out' }
            foreach ($name in $payload.Keys) {
                $path = Join-Path $cache $name
                Assert-AgentPlainPath $path
                if (-not [IO.File]::Exists($path) -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $hashes[$name]) {
                    $data = $payload[$name]
                    if ($null -eq $data) {
                        $data = Read-OfficeChatExecutable $offset $length
                        if ([BitConverter]::ToString($sha.ComputeHash($data)).Replace('-','') -cne $hashes[$name]) {
                            throw 'Office Chat payload changed during extraction'
                        }
                    }
                    Write-AgentDurable $path $data
                    $data = $null
                }
            }
        } finally { if ($held) { $lock.ReleaseMutex() }; $lock.Dispose() }
    } finally { $sha.Dispose() }
    $payload = $null
    $stopName = 'Local\OfficeChatStop-' + [guid]::NewGuid().ToString('N')
    $signal = [Threading.EventWaitHandle]::new($false,'ManualReset',$stopName)
    $app = $null
    try {
        $info = [Diagnostics.ProcessStartInfo]::new()
        $info.FileName = Join-Path $cache 'OfficeChat.exe'
        $info.WorkingDirectory = $PSScriptRoot
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.Arguments = '--install "' + $PSScriptRoot.TrimEnd('\') + '" --root "' + $root + '" --stop-event ' + $stopName + ' --parent ' + $PID
        if ($ShowComposer) { $info.Arguments += ' --show-composer' }
        $app = [Diagnostics.Process]::Start($info)
        while (-not $app.WaitForExit(100)) {
            if ($ChatStopEvent -and $ChatStopEvent.WaitOne(0)) {
                [void]$signal.Set()
                if (-not $app.WaitForExit(4500)) { $app.Kill(); $app.WaitForExit() }
                return
            }
        }
        if ($app.ExitCode -ne 0) { throw "Office Chat failed ($($app.ExitCode)). See $root\office-chat-error.log" }
    } finally {
        [void]$signal.Set()
        if ($app) { $app.Dispose() }
        $signal.Dispose()
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $packedExe = '@@OFFICE_CHAT_EXE@@'
    if (-not $packedExe.StartsWith('@@')) {
        $ErrorActionPreference = 'Stop'
        Start-PackedOfficeChat $packedExe '@@OFFICE_CHAT_BRIDGE@@'
        return
    }
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
if (-not ('OfficeChatToast' -as [type])) {
    Add-Type -WarningAction SilentlyContinue -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @"
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public static class OfficeChatDpi {
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern IntPtr GetThreadDpiAwarenessContext();
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool AreDpiAwarenessContextsEqual(IntPtr first, IntPtr second);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);

    public static IntPtr Enter() {
        try {
            // Only plain DPI-unaware threads need the GDI text scaling opt-in.
            if (!AreDpiAwarenessContextsEqual(GetThreadDpiAwarenessContext(), new IntPtr(-1)))
                return IntPtr.Zero;
            return SetThreadDpiAwarenessContext(new IntPtr(-5)); // UNAWARE_GDISCALED
        } catch (EntryPointNotFoundException) { return IntPtr.Zero; }
    }
    public static void Restore(IntPtr previous) {
        if (previous != IntPtr.Zero) SetThreadDpiAwarenessContext(previous);
    }
}

public static class OfficeChatIcon {
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool DestroyIcon(IntPtr handle);
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode)]
    private static extern IntPtr FindWindow(string className, string title);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr window);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern int GetSystemMetricsForDpi(int index, uint dpi);

    private static int ShellIconSize(bool small) {
        try {
            uint dpi = GetDpiForWindow(FindWindow("Shell_TrayWnd", null));
            int px = dpi == 0 ? 0 : GetSystemMetricsForDpi(small ? 49 : 11, dpi);
            if (px > 0) return px;
        } catch (EntryPointNotFoundException) { }
        return small ? Math.Max(16, SystemInformation.SmallIconSize.Width) : SystemInformation.IconSize.Width;
    }
    public static Icon Create(Color fill, Color ink, bool small) {
        return Create(fill, ink, small, false);
    }
    public static Icon Create(Color fill, Color ink, bool small, bool unread) {
        int size = ShellIconSize(small);
        float scale = size / 32f;
        using (var bmp = new Bitmap(size,size))
        using (var g = Graphics.FromImage(bmp))
        using (var bubble = new GraphicsPath())
        using (var background = new SolidBrush(fill))
        using (var mark = new SolidBrush(ink)) {
            g.ScaleTransform(scale,scale);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            bubble.AddArc(1,2,10,10,180,90); bubble.AddArc(21,2,10,10,270,90);
            bubble.AddArc(21,16,10,10,0,90); bubble.AddLine(14,26,6,31);
            bubble.AddLine(6,31,6,26); bubble.AddArc(1,16,10,10,90,90);
            bubble.CloseFigure(); g.FillPath(background,bubble);
            g.ResetTransform();
            g.SmoothingMode = SmoothingMode.None;
            int barHeight = Math.Max(1,(int)Math.Round(2*scale));
            int x = (int)Math.Round(8*scale);
            g.FillRectangle(mark,x,(int)Math.Round(10*scale),(int)Math.Round(16*scale),barHeight);
            g.FillRectangle(mark,x,(int)Math.Round(16*scale),(int)Math.Round(11*scale),barHeight);
            if (unread) {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.FillEllipse(Brushes.White, size*.52f, size*.51f, size*.48f, size*.48f);
                g.FillEllipse(Brushes.Firebrick, size*.57f, size*.56f, size*.38f, size*.38f);
            }
            var handle = bmp.GetHicon();
            try { using (var icon = Icon.FromHandle(handle)) return (Icon)icon.Clone(); }
            finally { DestroyIcon(handle); }
        }
    }
}

public class OfficeChatMenuRenderer : ToolStripProfessionalRenderer {
    private readonly Color state, line;
    public OfficeChatMenuRenderer(Color state, Color line) {
        this.state = state; this.line = line; RoundedEdges = false;
    }
    protected virtual Rectangle SelectionBounds(ToolStripItemRenderEventArgs e) {
        return new Rectangle(2, 1, e.Item.Width - 4, e.Item.Height - 2);
    }
    protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e) {
        if (!e.Item.Selected || !e.Item.Enabled) return;
        var r = SelectionBounds(e);
        if (r.Width < 8 || r.Height < 8) return;
        using (var path = new GraphicsPath())
        using (var fill = new SolidBrush(state)) {
            const int d = 8;
            path.AddArc(r.Left,r.Top,d,d,180,90); path.AddArc(r.Right-d,r.Top,d,d,270,90);
            path.AddArc(r.Right-d,r.Bottom-d,d,d,0,90); path.AddArc(r.Left,r.Bottom-d,d,d,90,90);
            path.CloseFigure();
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            e.Graphics.FillPath(fill,path);
        }
    }
    protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e) {
        using (var pen = new Pen(line)) e.Graphics.DrawRectangle(pen,0,0,e.ToolStrip.Width-1,e.ToolStrip.Height-1);
    }
}

public sealed class OfficeChatTrayRenderer : OfficeChatMenuRenderer {
    private readonly Color divider, accent;
    public OfficeChatTrayRenderer(Color state, Color divider, Color accent) : base(state, divider) {
        this.divider = divider; this.accent = accent;
    }
    [System.Runtime.InteropServices.DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int bytes);
    public static void ApplyCorners(IntPtr hwnd, bool highContrast) {
        // Windows 11 composites the popup edge. Older DWM versions ignore this attribute.
        int preference = highContrast ? 1 : 3; // DONOTROUND or ROUNDSMALL
        DwmSetWindowAttribute(hwnd, 33, ref preference, sizeof(int));
    }
    protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e) {
        e.Graphics.Clear(e.ToolStrip.BackColor);
    }
    protected override Rectangle SelectionBounds(ToolStripItemRenderEventArgs e) {
        int width = Math.Min(e.Item.Width, e.ToolStrip.ClientSize.Width - e.Item.Bounds.Left);
        return new Rectangle(5,1,width-10,e.Item.Height-2);
    }
    protected override void OnRenderImageMargin(ToolStripRenderEventArgs e) { }
    protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e) {
        int inset = (int)Math.Round(12 * e.Graphics.DpiX / 96);
        using (var pen = new Pen(Color.FromArgb(100,divider)))
            e.Graphics.DrawLine(pen,inset,e.Item.Height/2,e.Item.Width-inset,e.Item.Height/2);
    }
    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e) {
        var g = e.Graphics;
        var saved = g.Save();
        try {
            float scale = g.DpiX / 96f;
            float x = e.TextRectangle.Left - 21 * scale;
            g.TranslateTransform(Math.Max(3*scale,x),(e.Item.Height-20*scale)/2);
            g.ScaleTransform(scale,scale);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var pen = new Pen(!e.Item.Enabled ? SystemColors.GrayText :
                                      e.Item.Selected ? accent : e.Item.ForeColor,1.6f)) {
                pen.LineJoin = LineJoin.Round;
                pen.StartCap = pen.EndCap = LineCap.Round;
                switch (e.Item.Name) {
                    case "Compose":
                        g.DrawLines(pen,new[]{new Point(3,16),new Point(4,12),new Point(14,2),
                            new Point(17,5),new Point(7,15),new Point(3,16)});
                        g.DrawLine(pen,12,4,15,7); break;
                    case "Journal":
                        g.DrawRectangle(pen,3,3,13,14); g.DrawLine(pen,6,3,6,17);
                        g.DrawLine(pen,9,7,13,7); g.DrawLine(pen,9,10,13,10); break;
                    case "Recover":
                        g.DrawArc(pen,3,3,14,14,200,290);
                        g.DrawLines(pen,new[]{new Point(2,3),new Point(2,8),new Point(7,8)});
                        g.DrawLines(pen,new[]{new Point(10,6),new Point(10,10),new Point(13,12)}); break;
                    case "Computers":
                        g.DrawRectangle(pen,2,3,11,8); g.DrawRectangle(pen,8,8,10,7);
                        g.DrawLine(pen,13,15,13,18); g.DrawLine(pen,10,18,16,18); break;
                    case "Connection":
                        g.DrawLines(pen,new[]{new Point(1,11),new Point(5,11),new Point(8,4),
                            new Point(11,16),new Point(14,9),new Point(18,9)}); break;
                    case "Pair":
                        g.DrawRectangle(pen,2,3,16,11); g.DrawLine(pen,7,17,13,17);
                        g.DrawLine(pen,10,6,10,11); g.DrawLine(pen,7.5f,8.5f,12.5f,8.5f); break;
                    case "UpdateCheck":
                        g.DrawLine(pen,10,2,10,12);
                        g.DrawLines(pen,new[]{new Point(6,8),new Point(10,12),new Point(14,8)});
                        g.DrawLines(pen,new[]{new Point(3,13),new Point(3,17),new Point(17,17),new Point(17,13)}); break;
                    case "Restart":
                        g.DrawArc(pen,3,3,14,14,315,295);
                        g.DrawLines(pen,new[]{new Point(11,6),new Point(16,6),new Point(16,1)}); break;
                    case "Exit":
                        g.DrawLines(pen,new[]{new Point(9,3),new Point(3,3),new Point(3,17),new Point(9,17)});
                        g.DrawLine(pen,8,10,18,10);
                        g.DrawLines(pen,new[]{new Point(14,6),new Point(18,10),new Point(14,14)}); break;
                }
            }
        } finally { g.Restore(saved); }
        var text = e.TextRectangle;
        e.TextRectangle = new Rectangle(text.X+4,0,text.Width-4,e.Item.Height);
        e.TextFormat |= TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine;
        base.OnRenderItemText(e);
    }
}

internal static class OfficeChatPaint {
    public static float Prepare(Graphics g) {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.PixelOffsetMode = PixelOffsetMode.Half;
        // TextRenderer selects its native GDI font quality from the graphics hint.
        g.TextRenderingHint = !SystemInformation.IsFontSmoothingEnabled
            ? System.Drawing.Text.TextRenderingHint.SingleBitPerPixelGridFit
            : SystemInformation.FontSmoothingType == 2
                ? System.Drawing.Text.TextRenderingHint.ClearTypeGridFit
                : System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
        return g.DpiX / 96f;
    }
    public static int Pixels(float dips, float scale) {
        return Math.Max(1, (int)Math.Round(dips * scale, MidpointRounding.AwayFromZero));
    }
    // Anchor the outer stroke edges to device pixels, including at fractional scale.
    public static RectangleF Bounds(Size size, int margin, int stroke) {
        float inset = margin + stroke / 2f;
        return new RectangleF(inset, inset, size.Width - 2*inset, size.Height - 2*inset);
    }
}

public sealed class OfficeChatGlyphButton : Button {
    private readonly ToolTip tip = new ToolTip();
    private string glyph = "Copy";
    public string Glyph {
        get { return glyph; }
        set { glyph = value; Invalidate(); }
    }
    public string Hint {
        get { return tip.GetToolTip(this); }
        set { tip.SetToolTip(this,value); }
    }
    public OfficeChatGlyphButton() {
        FlatStyle = FlatStyle.Flat;
        DoubleBuffered = true;
        Cursor = Cursors.Hand;
    }
    protected override void Dispose(bool disposing) {
        if (disposing) tip.Dispose();
        base.Dispose(disposing);
    }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        var surface = Parent == null ? SystemColors.Control : Parent.BackColor;
        g.Clear(surface);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float dpi = g.DpiX / 96f;
        int side = Math.Min(ClientSize.Width,ClientSize.Height) - 4;
        if (side < 4) return;
        int left = (Width-side)/2, top = (Height-side)/2;
        var circle = new Rectangle(left,top,side-1,side-1);
        bool active = Enabled && (ClientRectangle.Contains(PointToClient(Cursor.Position)) || (Focused && ShowFocusCues));
        Color ink = Enabled ? ForeColor : SystemColors.GrayText;
        if (active) {
            using (var brush = new SolidBrush(SystemInformation.HighContrast ? SystemColors.Highlight : FlatAppearance.MouseOverBackColor))
                g.FillEllipse(brush,circle);
            if (SystemInformation.HighContrast) ink = SystemColors.HighlightText;
        }
        if (Focused && ShowFocusCues)
            using (var focus = new Pen(ink,Math.Max(1f,dpi))) g.DrawEllipse(focus,circle);
        float icon = Math.Min(side-2,Math.Max(12,(float)Math.Round(20*dpi)));
        g.TranslateTransform((float)Math.Round((Width-icon)/2),(float)Math.Round((Height-icon)/2));
        g.ScaleTransform(icon/24f,icon/24f);
        using (var pen = new Pen(ink,1.8f)) {
            pen.StartCap = pen.EndCap = LineCap.Round;
            pen.LineJoin = LineJoin.Round;
            if (glyph == "Attach") {
                g.TranslateTransform(12,12);
                g.RotateTransform(35);
                g.TranslateTransform(-12,-12);
                g.DrawArc(pen,7,1,10,10,180,180);
                g.DrawLine(pen,17,6,17,15);
                g.DrawArc(pen,10,11.5f,7,7,0,180);
                g.DrawLine(pen,10,15,10,6);
                g.DrawArc(pen,10,4,4,4,180,180);
                g.DrawLine(pen,14,6,14,14);
                g.DrawLine(pen,7,6,7,15);
            } else if (glyph == "Remove") {
                g.DrawLine(pen,6,6,18,18); g.DrawLine(pen,6,18,18,6);
            } else if (glyph == "Emoji") {
                g.DrawEllipse(pen,2,2,20,20);
                using (var dot = new SolidBrush(ink)) {
                    g.FillEllipse(dot,7,8,2.5f,2.5f); g.FillEllipse(dot,14.5f,8,2.5f,2.5f);
                }
                g.DrawArc(pen,6,9,12,8,15,150);
              } else if (glyph == "Send") {
                  using (var fill = new SolidBrush(ink))
                      g.FillPolygon(fill,new PointF[]{new PointF(2,3),new PointF(23,12),new PointF(2,21),
                          new PointF(4,13),new PointF(15,12),new PointF(4,11)});
              } else if (glyph == "Done") {
                g.DrawLines(pen,new PointF[]{ new PointF(3,12),new PointF(9,18),new PointF(21,5) });
            } else {
                g.DrawLines(pen,new PointF[]{new PointF(6,16),new PointF(3,16),new PointF(3,3),new PointF(15,3)});
                g.DrawRectangle(pen,8,7,12,14);
            }
        }
    }
}

public sealed class OfficeChatNotificationText : TextBox {
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool HideCaret(IntPtr hwnd);

    protected override void WndProc(ref Message m) {
        base.WndProc(ref m);
        // The native EDIT creates a new caret on each focus gain, even when read-only.
        if (m.Msg == 0x0007) HideCaret(Handle); // WM_SETFOCUS
    }
}

public sealed class OfficeChatJournalText : TextBox {
    [System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint="SendMessageW")]
    private static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam);
    protected override void WndProc(ref Message m) {
        // The read-only edit shows its full contents. Scroll the surrounding feed.
        if (m.Msg == 0x020A && Parent != null && Parent.Parent is ScrollableControl) {
            m.Result = SendMessage(Parent.Parent.Handle, m.Msg, m.WParam, m.LParam);
            return;
        }
        base.WndProc(ref m);
    }
}

public sealed class OfficeChatDraft : TextBox {
    public Color HintColor { get; set; }
    public const string Hint = "Повідомлення…";
    private int wheelDelta;
    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    private struct EditRect { public int Left, Top, Right, Bottom; }
    [System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint="SendMessageW")]
    private static extern IntPtr GetEditRect(IntPtr hwnd, int msg, IntPtr unused, out EditRect rect);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr w, IntPtr l);
    public int VisualLines {
        get { return IsHandleCreated ? Math.Max(1, SendMessage(Handle,0xBA,IntPtr.Zero,IntPtr.Zero).ToInt32()) : 1; }
    }
    public int LinePixels {
        get { return TextRenderer.MeasureText("Mg", Font, Size.Empty, TextFormatFlags.NoPadding | TextFormatFlags.SingleLine).Height; }
    }
    protected override void OnTextChanged(EventArgs e) {
        base.OnTextChanged(e);
        Invalidate();
    }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x20A && VisualLines > 5) { // Wheel without a visible scroll bar
            wheelDelta += (short)(m.WParam.ToInt64() >> 16);
            int ticks = wheelDelta / 120;
            wheelDelta %= 120;
            int lines = SystemInformation.MouseWheelScrollLines;
            if (ticks != 0) SendMessage(Handle,0xB6,IntPtr.Zero,(IntPtr)(-ticks * (lines < 0 ? 5 : lines)));
            m.Result = IntPtr.Zero; return;
        }
        base.WndProc(ref m);
        if ((m.Msg == 0xF || m.Msg == 0x318 || m.Msg == 0x317) && TextLength == 0) {
            EditRect rect;
            GetEditRect(Handle, 0xB2, IntPtr.Zero, out rect); // EM_GETRECT: empty line's native text origin and bounds
            using (var g = m.WParam != IntPtr.Zero ? Graphics.FromHdc(m.WParam) : CreateGraphics()) {
                TextRenderer.DrawText(g,Hint,Font,Rectangle.FromLTRB(rect.Left,rect.Top,rect.Right,rect.Bottom),HintColor,
                    TextFormatFlags.Top | TextFormatFlags.Left | TextFormatFlags.NoPadding | TextFormatFlags.SingleLine);
            }
        }
    }
}

public sealed class OfficeChatEmojiPicker : ToolStripDropDown {
    const int Columns = 3;
    readonly TextBox draft;
    readonly Font emojiFont = new Font("Segoe UI Emoji", 16);
    int selectionStart, selectionLength;

    public OfficeChatEmojiPicker(TextBox editor) {
        draft = editor;
        AccessibleName = "Емодзі";
        Padding = new Padding(4);
        AutoSize = false;
        Size = new Size(Columns * 40 + Padding.Horizontal, 2 * 40 + Padding.Vertical);
        LayoutStyle = ToolStripLayoutStyle.Flow;
        var flow = (FlowLayoutSettings)LayoutSettings;
        flow.FlowDirection = FlowDirection.LeftToRight;
        flow.WrapContents = true;
    }
    public void AddEmoji(string glyph, string label) {
        var item = new ToolStripMenuItem(glyph);
        item.AutoSize = false;
        item.Size = new Size(40, 40);
        item.Font = emojiFont;
        item.AccessibleName = label;
        item.ToolTipText = label;
        item.Tag = glyph;
        item.Click += delegate {
            Close(ToolStripDropDownCloseReason.ItemClicked);
            draft.Focus();
            draft.Select(selectionStart, selectionLength);
            draft.SelectedText = glyph;
        };
        item.Margin = Padding.Empty;
        Items.Add(item);
    }
    public void OpenPicker(Control anchor) {
        selectionStart = draft.SelectionStart;
        selectionLength = draft.SelectionLength;
        Show(anchor, new Point(anchor.Width, 0), ToolStripDropDownDirection.AboveLeft);
        Items[0].Select();
    }
    protected override bool ProcessDialogKey(Keys key) {
        int index = 0;
        while (index < Items.Count && !Items[index].Selected) index++;
        if (index == Items.Count) index = 0;
        switch (key) {
            case Keys.Left: index = index / Columns * Columns + (index + Columns - 1) % Columns; break;
            case Keys.Right: index = index / Columns * Columns + (index + 1) % Columns; break;
            case Keys.Up: index = (index + Items.Count - Columns) % Items.Count; break;
            case Keys.Down: index = (index + Columns) % Items.Count; break;
            case Keys.Enter: case Keys.Space: Items[index].PerformClick(); return true;
            case Keys.Escape:
                Close(ToolStripDropDownCloseReason.Keyboard);
                draft.Focus();
                draft.Select(selectionStart, selectionLength);
                return true;
            default: return base.ProcessDialogKey(key);
        }
        Items[index].Select();
        return true;
    }
    protected override void Dispose(bool disposing) {
        base.Dispose(disposing);
        if (disposing) emojiFont.Dispose();
    }
}

public sealed class OfficeChatButton : Button {
    private bool hovered, pressed;
    public OfficeChatButton() { DoubleBuffered = true; }
    protected override void OnMouseEnter(EventArgs e) { hovered = true; base.OnMouseEnter(e); Invalidate(); }
    protected override void OnMouseLeave(EventArgs e) { hovered = false; base.OnMouseLeave(e); Invalidate(); }
    protected override void OnMouseDown(MouseEventArgs e) { pressed = e.Button == MouseButtons.Left; base.OnMouseDown(e); Invalidate(); }
    protected override void OnMouseUp(MouseEventArgs e) { pressed = false; base.OnMouseUp(e); Invalidate(); }
    protected override void OnMouseCaptureChanged(EventArgs e) { if (!Capture) pressed = false; base.OnMouseCaptureChanged(e); Invalidate(); }
    protected override void OnKeyDown(KeyEventArgs e) { if (e.KeyCode == Keys.Space) pressed = true; base.OnKeyDown(e); Invalidate(); }
    protected override void OnKeyUp(KeyEventArgs e) { if (e.KeyCode == Keys.Space) pressed = false; base.OnKeyUp(e); Invalidate(); }
    protected override void OnLostFocus(EventArgs e) { pressed = false; base.OnLostFocus(e); Invalidate(); }

    protected override void OnPaint(PaintEventArgs e) {
        if (SystemInformation.HighContrast || FlatStyle != FlatStyle.Flat || Width < 8 || Height < 8) {
            base.OnPaint(e); return;
        }
        var g = e.Graphics;
        var surface = Parent == null ? SystemColors.Control : Parent.BackColor;
        g.Clear(surface);
        float scale = OfficeChatPaint.Prepare(g);
        int stroke = OfficeChatPaint.Pixels(1, scale);
        var bounds = OfficeChatPaint.Bounds(ClientSize, 1, stroke);
        float diameter = Math.Min(bounds.Width, bounds.Height);
        using (var shape = new GraphicsPath()) {
            shape.AddArc(bounds.Left, bounds.Top, diameter, diameter, 90, 180);
            shape.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 180);
            shape.CloseFigure();
            using (var fill = new SolidBrush(Enabled ? BackColor : Color.FromArgb(24, 26, 40, 38)))
                g.FillPath(fill, shape);
            if (Enabled && (hovered || pressed)) {
                using (var layer = new SolidBrush(Color.FromArgb(pressed ? 32 : 20, ForeColor)))
                    g.FillPath(layer, shape);
            }
            using (var border = new Pen(Enabled ? FlatAppearance.BorderColor : surface, stroke))
                g.DrawPath(border, shape);
            if (Focused && ShowFocusCues) {
                using (var ring = new Pen(ForeColor, OfficeChatPaint.Pixels(2,scale))) {
                    ring.Alignment = PenAlignment.Inset;
                    g.DrawPath(ring, shape);
                }
            }
        }
        var flags = TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine;
        if (!UseMnemonic) flags |= TextFormatFlags.NoPrefix;
        else if (!ShowKeyboardCues) flags |= TextFormatFlags.HidePrefix;
        TextRenderer.DrawText(g, Text, Font, ClientRectangle, Enabled ? ForeColor : SystemColors.GrayText, flags);
    }
}
public sealed class OfficeChatRecipient : CheckBox {
    public bool Capsule { get; set; }
    public Color AccentColor { get; set; }
    public Color MutedColor { get; set; }
    public Color DisabledFill { get; set; }
    public Font DetailFont { get; set; }
    private bool hovered;
    public OfficeChatRecipient() { DoubleBuffered = true; Appearance = Appearance.Button; }
    protected override void OnMouseEnter(EventArgs e) { hovered = true; base.OnMouseEnter(e); Invalidate(); }
    protected override void OnMouseLeave(EventArgs e) { hovered = false; base.OnMouseLeave(e); Invalidate(); }
    protected override void OnGotFocus(EventArgs e) { base.OnGotFocus(e); Invalidate(); }
    protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); Invalidate(); }
    protected override void OnPaint(PaintEventArgs e) {
        if (SystemInformation.HighContrast || Width < 12 || Height < 12) { base.OnPaint(e); return; }
        var g = e.Graphics;
        float scale = OfficeChatPaint.Prepare(g);
        g.Clear(Parent == null ? SystemColors.Control : Parent.BackColor);
        int stroke = OfficeChatPaint.Pixels(Focused ? 3 : Checked ? 2 : 1, scale);
        var bounds = OfficeChatPaint.Bounds(ClientSize, OfficeChatPaint.Pixels(1,scale), stroke);
        if (bounds.Width <= 0 || bounds.Height <= 0) { base.OnPaint(e); return; }
        float d = Math.Min(Capsule ? bounds.Height : 20*scale, Math.Min(bounds.Width, bounds.Height));
        using (var outline = new GraphicsPath()) {
            outline.AddArc(bounds.Left,bounds.Top,d,d,180,90);
            outline.AddArc(bounds.Right-d,bounds.Top,d,d,270,90);
            outline.AddArc(bounds.Right-d,bounds.Bottom-d,d,d,0,90);
            outline.AddArc(bounds.Left,bounds.Bottom-d,d,d,90,90);
            outline.CloseFigure();
            Color fill = !Enabled ? DisabledFill : Checked ? FlatAppearance.CheckedBackColor : BackColor;
            using (var brush = new SolidBrush(fill)) g.FillPath(brush,outline);
            if (Enabled && (hovered || Focused)) {
                using (var layer = new SolidBrush(Color.FromArgb(Focused ? 25 : 18, AccentColor)))
                    g.FillPath(layer,outline);
            }
            using (var pen = new Pen(Enabled && (Checked || Focused) ? AccentColor : FlatAppearance.BorderColor,
                                     stroke)) g.DrawPath(pen,outline);
        }
        string[] lines = Text.Split(new[] { Environment.NewLine },2,StringSplitOptions.None);
        Font detail = DetailFont ?? Font;
        var flags = TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter |
                    TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix;
        int mark = Checked ? (int)(19*scale) : 0;
        var measure = flags & ~(TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter);
        Size title = TextRenderer.MeasureText(g,lines[0],Font,Size.Empty,measure);
        int detailHeight = lines.Length == 2 ? TextRenderer.MeasureText(g,lines[1],detail,Size.Empty,measure).Height : 0;
        int gap = detailHeight > 0 ? OfficeChatPaint.Pixels(2,scale) : 0;
        int top = (Height-title.Height-gap-detailHeight)/2;
        int titleWidth = title.Width;
        int left = Math.Max((int)(4*scale),(Width-titleWidth-mark)/2);
        if (Checked) {
            float y = top + title.Height/2f;
            using (var pen = new Pen(AccentColor,OfficeChatPaint.Pixels(2,scale))) {
                pen.StartCap = pen.EndCap = LineCap.Round;
                g.DrawLines(pen,new[] {new PointF(left,y),new PointF(left+4*scale,y+4*scale),
                                       new PointF(left+11*scale,y-4*scale)});
            }
        }
        Color ink = !Enabled ? MutedColor : Checked ? AccentColor : ForeColor;
        TextRenderer.DrawText(g,lines[0],Font,new Rectangle(left+mark,top,titleWidth,title.Height),ink,flags);
        if (lines.Length == 2)
            TextRenderer.DrawText(g,lines[1],detail,new Rectangle(2,top+title.Height+gap,Width-4,detailHeight),
                                  MutedColor,flags);
    }
}
// Let Windows run the move/size loop and system commands for the client title strip.
public sealed class OfficeChatCaption : Label {
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x84) { m.Result = (IntPtr)(-1); return; } // HTTRANSPARENT
        base.WndProc(ref m);
    }
}

public class OfficeChatWindow : Form {
    public OfficeChatWindow() { SetStyle(ControlStyles.ResizeRedraw, true); }
    public OfficeChatWindow(bool nativeCaption) : this() { NativeCaption = nativeCaption; }
    public bool NativeCaption { get; private set; }
    public Action<IntPtr, bool> TaskbarIdentity { get; set; }
    public Control CaptionStrip { get; set; }
    public Control MaximizeAction { get; set; }
    public bool MovingOrSizing { get; private set; }
    protected override CreateParams CreateParams {
        get { var cp = base.CreateParams; if (!NativeCaption) cp.Style &= ~0x00C00000; return cp; } // WS_CAPTION
    }
    protected override void OnResizeBegin(EventArgs e) { MovingOrSizing = true; base.OnResizeBegin(e); }
    protected override void OnResizeEnd(EventArgs e) { MovingOrSizing = false; base.OnResizeEnd(e); }
    [System.Runtime.InteropServices.DllImport("dwmapi.dll", ExactSpelling = true)]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    [System.Runtime.InteropServices.DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr GetFocus();

    protected override void SetVisibleCore(bool value) {
        // WinForms can select a child button even when ShowWithoutActivation is true.
        Control previous = value && !Visible && ShowWithoutActivation ? Control.FromHandle(GetFocus()) : null;
        base.SetVisibleCore(value);
        if (previous != null && previous.CanFocus && ContainsFocus) previous.Focus();
    }

    protected override void OnHandleCreated(EventArgs e) {
        base.OnHandleCreated(e);
        if (TaskbarIdentity != null) TaskbarIdentity(Handle, true);
        const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
        int round = 2; // DWMWCP_ROUND
        // Unsupported attributes return an HRESULT and leave the rectangular HWND intact.
        try { DwmSetWindowAttribute(Handle, DWMWA_WINDOW_CORNER_PREFERENCE, ref round, sizeof(int)); }
        catch (DllNotFoundException) { }
        catch (EntryPointNotFoundException) { }
    }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0002 && TaskbarIdentity != null) TaskbarIdentity(m.HWnd, false); // WM_DESTROY
        // Keep the native sizing style for keyboard commands and snap, but draw to the edge.
        if (!NativeCaption && m.Msg == 0x83 && WindowState == FormWindowState.Normal) {
            // Our client area includes the frame. Discard stale client pixels on resize.
            const int WVR_REDRAW = 0x0300;
            m.Result = m.WParam == IntPtr.Zero ? IntPtr.Zero : (IntPtr)WVR_REDRAW;
            return;
        }
        base.WndProc(ref m);
        if (m.Msg == 0x84 && CaptionStrip != null) {
            long xy = m.LParam.ToInt64();
            var point = PointToClient(new Point((short)xy, (short)(xy >> 16)));
            if (WindowState == FormWindowState.Normal && FormBorderStyle == FormBorderStyle.Sizable) {
                int edge = Math.Max(5, Font.Height / 3);
                bool left = point.X < edge, right = point.X >= ClientSize.Width - edge;
                bool top = point.Y < edge, bottom = point.Y >= ClientSize.Height - edge;
                int hit = top ? (left ? 13 : right ? 14 : 12) :
                    bottom ? (left ? 16 : right ? 17 : 15) : left ? 10 : right ? 11 : 0;
                if (hit != 0) { m.Result = (IntPtr)hit; return; }
            }
            if (CaptionStrip.Bounds.Contains(point)) {
                // HTMAXBUTTON delegates the maximize target and snap flyout to the shell.
                bool overMax = MaximizeAction != null &&
                    MaximizeAction.Bounds.Contains(CaptionStrip.PointToClient(PointToScreen(point)));
                m.Result = (IntPtr)(overMax ? 9 : 2);
            }
        }
    }
}

public sealed class OfficeChatMaximizeButton : Button {
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x84) { m.Result = (IntPtr)(-1); return; }
        base.WndProc(ref m);
    }
}

public sealed class OfficeChatToast : OfficeChatWindow {
    // Framework StringInfo groups combining marks but predates modern emoji clusters.
    public static string PreviewPrefix(string text, int limit) {
        var elements = System.Globalization.StringInfo.GetTextElementEnumerator(text);
        int boundary = 0, flags = 0;
        bool joined = false;
        while (elements.MoveNext() && elements.ElementIndex <= limit) {
            int i = elements.ElementIndex;
            int scalar = char.IsSurrogatePair(text, i) ? char.ConvertToUtf32(text, i) : text[i];
            bool flag = scalar >= 0x1F1E6 && scalar <= 0x1F1FF;
            bool continuation = joined || scalar == 0x200D || (flag && flags % 2 == 1) ||
                (scalar >= 0x1F3FB && scalar <= 0x1F3FF) || (scalar >= 0xE0020 && scalar <= 0xE007F);
            if (!continuation) boundary = i;
            flags = flag ? flags + 1 : 0;
            joined = scalar == 0x200D;
        }
        return text.Substring(0, boundary).TrimEnd() + "…";
    }
    public bool Composing { get; private set; }
    public void BeginReply() {
        Composing = true;
        UpdateStyles();
        Activate();
    }
    protected override bool ShowWithoutActivation { get { return !Composing; } }
    protected override CreateParams CreateParams {
        get { var cp = base.CreateParams; cp.ExStyle |= 0x80; if (!Composing) cp.ExStyle |= 0x08000000; return cp; }
    }
    protected override void WndProc(ref Message m) {
        if (!Composing && m.Msg == 0x21) { m.Result = (System.IntPtr)3; return; }
        base.WndProc(ref m);
    }
}
"@
}

$chatColors = @{
    Canvas  = [Drawing.ColorTranslator]::FromHtml('#F4FAF8')
    Surface = [Drawing.Color]::White
    Ink     = [Drawing.ColorTranslator]::FromHtml('#191D1C')
    Muted   = [Drawing.ColorTranslator]::FromHtml('#3F4947')
    Accent  = [Drawing.ColorTranslator]::FromHtml('#006B60')
    Line    = [Drawing.ColorTranslator]::FromHtml('#879491')
    Soft    = [Drawing.ColorTranslator]::FromHtml('#CDE8E1')
}
if ([Windows.Forms.SystemInformation]::HighContrast) {
    $chatColors = @{
        Canvas = [Drawing.SystemColors]::Control; Surface = [Drawing.SystemColors]::Window
        Ink = [Drawing.SystemColors]::WindowText; Muted = [Drawing.SystemColors]::ControlText
        Accent = [Drawing.SystemColors]::Highlight; Line = [Drawing.SystemColors]::WindowText
        Soft = [Drawing.SystemColors]::ControlLight
    }
}

$script:chatFonts = @{}
$script:chatFontFamily = 'Segoe UI'
try {
    $probe = [Drawing.FontFamily]::new('Roboto')
    $script:chatFontFamily = $probe.Name
    $probe.Dispose()
} catch [System.ArgumentException] { }

function Get-ChatFont([ValidateSet('Title','Heading','Body','Label','Caption')]$role) {
    if (-not $script:chatFonts.ContainsKey($role)) {
        $size = @{Title=18;Heading=13;Body=10.5;Label=10.5;Caption=9.75}[$role]
        $family = $script:chatFontFamily
        $style = [Drawing.FontStyle]::Regular
        if ($role -in 'Heading','Label') {
            if ($family -eq 'Segoe UI') { $family = 'Segoe UI Semibold' } else { $style = [Drawing.FontStyle]::Bold }
        }
        $script:chatFonts[$role] = [Drawing.Font]::new($family,$size,$style)
    }
    $script:chatFonts[$role]
}

function New-ChatMenu {
    $menuStrip = [Windows.Forms.ContextMenuStrip]::new()
    $menuStrip.Font = Get-ChatFont 'Body'
    $menuStrip.ShowImageMargin = $false
    if (-not [Windows.Forms.SystemInformation]::HighContrast) {
        $menuStrip.Renderer = [OfficeChatMenuRenderer]::new($chatColors.Soft,$chatColors.Line)
        $menuStrip.ForeColor = $chatColors.Ink
        $menuStrip.BackColor = $chatColors.Surface
        $menuStrip.Padding = [Windows.Forms.Padding]::new(4)
    }
    $menuStrip.Add_ItemAdded({ param($sender,$e)
        if ($e.Item -is [Windows.Forms.ToolStripMenuItem]) {
            $e.Item.Padding = [Windows.Forms.Padding]::new(10,5,10,5)
        }
    })
    return ,$menuStrip
}

function Show-ChatNotice([string]$message,[Windows.Forms.Form]$owner) {
    $notice = [OfficeChatWindow]::new()
    try {
        $notice.Text = 'Офісний чат'
        $notice.AccessibleName = $notice.Text
        $notice.FormBorderStyle = 'FixedDialog'
        $notice.MaximizeBox = $notice.MinimizeBox = $false
        $notice.StartPosition = if ($owner -and $owner.Visible) { 'CenterParent' } else { 'CenterScreen' }
        $notice.AutoScaleMode = 'Dpi'
        $notice.Font = Get-ChatFont Body
        $notice.ForeColor = $chatColors.Ink
        $notice.BackColor = $chatColors.Canvas
        $notice.Padding = 16
        $notice.ClientSize = [Drawing.Size]::new(400,175)
        $bodyLabel = New-ChatLabel $message
        $notice.Controls.Add($bodyLabel)
        $actions = [Windows.Forms.FlowLayoutPanel]::new()
        $actions.Dock = 'Bottom'
        $actions.Height = 41
        $actions.FlowDirection = 'RightToLeft'
        $ok = [OfficeChatButton]::new()
        Set-ChatButtonStyle $ok -Primary
        $ok.Text = 'Гаразд'
        $ok.Size = [Drawing.Size]::new(96,34)
        $ok.DialogResult = 'OK'
        $actions.Controls.Add($ok)
        $notice.Controls.Add($actions)
        Add-ChatWindowCaption $notice
        $notice.AcceptButton = $notice.CancelButton = $ok
        if ($owner -and $owner.Visible) { [void]$notice.ShowDialog($owner) } else { [void]$notice.ShowDialog() }
    } finally { $notice.Dispose() }
}

function Set-ChatIconButton([OfficeChatGlyphButton]$button,[string]$glyph,[string]$caption) {
    $button.Text = $caption
    $button.AccessibleName = $caption
    $button.Hint = $caption
    $button.Glyph = $glyph
    $button.ForeColor = $chatColors.Accent
    $button.FlatAppearance.MouseOverBackColor = $chatColors.Soft
}

function Set-ChatButtonStyle([Windows.Forms.ButtonBase]$button,[switch]$Primary) {
    $button.Font = Get-ChatFont 'Label'
    if ([Windows.Forms.SystemInformation]::HighContrast) { $button.FlatStyle = 'System'; return }
    $button.FlatStyle = 'Flat'
    $button.UseVisualStyleBackColor = $false
    $button.FlatAppearance.BorderSize = 1
    if ($Primary) {
        $button.BackColor = $chatColors.Accent
        $button.ForeColor = $chatColors.Surface
        $button.FlatAppearance.BorderColor = $chatColors.Accent
    } else {
        $button.BackColor = $chatColors.Surface
        $button.ForeColor = $chatColors.Ink
        $button.FlatAppearance.BorderColor = $chatColors.Line
        $button.FlatAppearance.MouseOverBackColor = $chatColors.Soft
    }
}

# Columns 2 and 5 are aisles. Empty desks occupy the upper left pair.
$seats = @(
    @{Name='Влад'; X=0; Y=1; Aliases=@('Vlad','Vladyslav','Vladislav','Владислав')}
    @{Name='Олексій'; X=1; Y=1; Aliases=@('Oleksii','Oleksiy','Oleksij','Alexey','Aleksey','Alex','Aleksei','Alexei','Алексей')}
    @{Name='Нестор'; X=3; Y=0; Aliases=@('Nestor')}
    @{Name='Дімасік'; X=4; Y=0; Aliases=@('Dimasik','Dimas','Dima','Димасик','Дімасик')}
    @{Name='Саша'; X=3; Y=1; Aliases=@('Sasha','Sashko','Oleksandr','Alexander','Александр','Олександр')}
    @{Name='Микола'; X=4; Y=1; Aliases=@('Mykola','Mikola','Kolya','Коля','Nikolay','Nikolai','Николай')}
    @{Name='Олег'; X=6; Y=0; Aliases=@('Oleg','Oleh')}
)

function Read-ChatJson($Path) {
    ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path,[Text.Encoding]::UTF8)) -ErrorAction Stop
}

function Initialize-Mailbox {
    foreach ($folder in 'inbox','outbox','seen') {
        [void][IO.Directory]::CreateDirectory((Join-Path $MailboxRoot $folder))
    }
}

function Update-Send {
    $hasRecipient = $hasPeer = $hasSelection = $false
    foreach ($recipient in $buttons.Values) {
        if ($recipient.Enabled) {
            $hasRecipient = $true
            if ($recipient -ne $board) { $hasPeer = $true }
            if ($recipient.Checked) { $hasSelection = $true }
        }
    }
    $body = $draft.Text.Replace([Environment]::NewLine,"`n")
    $bytes = [Text.Encoding]::UTF8.GetByteCount($body)
    $counter.Text = "$bytes / 512 Б"
    $counter.Visible = $composerExpanded -and $bytes -ge 460
    $valid = $bytes -le 512 -and $body -notmatch '[\x00-\x09\x0b-\x1f\x7f]'
    $writeAll.Enabled = $hasRecipient -and -not $pendingAttachment
    $writePeers.Enabled = $hasPeer
    $hasContent = -not [string]::IsNullOrWhiteSpace($body)
    if ($pendingAttachment) {
        $hasContent = [IO.File]::Exists($pendingAttachment.Path)
        $draftFileName.Text = if ($hasContent) { $pendingAttachment.Name } else { "Файл недоступний — $($pendingAttachment.Name)" }
    }
    $send.Enabled = $hasSelection -and $valid -and $hasContent
}

function Get-TrustRoster {
    try { Read-ChatJson (Join-Path $MailboxRoot 'roster.json') } catch { return $null }
}

function Test-PeerFingerprint($value) {
    $value -is [string] -and $value -cmatch '\A[0-9A-F]{64}\z'
}

function Test-PeerIdentity($peer) {
    $peer.id -is [string] -and $peer.id -cmatch '\A[0-9A-F]{8}\z' -and
        (Test-PeerFingerprint $peer.fingerprint) -and $peer.name -is [string] -and
        [Text.Encoding]::UTF8.GetByteCount($peer.name) -le 48 -and -not [string]::IsNullOrWhiteSpace($peer.name) -and
        $peer.name -notmatch '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]'
}

function Get-TrustBindingPath($id) {
    if ($id -isnot [string] -or $id -cnotmatch '\A[0-9A-F]{8}\z') { throw 'Invalid peer ID' }
    Join-Path $MailboxRoot "trusted\$id.json"
}

function Test-BindingMatches($peer) {
    if (-not (Test-PeerIdentity $peer)) { return $false }
    try {
        $saved = Read-ChatJson (Get-TrustBindingPath $peer.id)
        return (Test-PeerIdentity $saved) -and $saved.id -ceq $peer.id -and
            $saved.fingerprint -ceq $peer.fingerprint -and $saved.name -ceq $peer.name
    } catch { return $false }
}

function Test-CandidateConflict($snapshot,$peer) {
    foreach ($candidate in $snapshot.candidates) {
        if ($candidate.id -ceq $peer.id -and $candidate.fingerprint -cne $peer.fingerprint) { return $true }
    }
    return $false
}

function Test-CanApprovePeer($snapshot,$peer) {
    if (-not (Test-PeerIdentity $peer) -or $snapshot.self_id -cnotmatch '\A[0-9A-F]{8}\z' -or
        -not (Test-PeerFingerprint $snapshot.self_fingerprint) -or $peer.id -ceq $snapshot.self_id -or
        $peer.fingerprint -ceq $snapshot.self_fingerprint -or (Test-CandidateConflict $snapshot $peer)) { return $false }
    $matches = @($snapshot.candidates | Where-Object { $_.id -ceq $peer.id })
    if ($matches.Count -ne 1 -or $matches[0].fingerprint -cne $peer.fingerprint -or
        $matches[0].name -cne $peer.name) { return $false }
    return -not (Test-Path -LiteralPath (Get-TrustBindingPath $peer.id) -ErrorAction Stop)
}

function Test-CanReplacePeer($snapshot,$peer) {
    if (!(Test-PeerIdentity $peer) -or !(Test-PeerFingerprint $peer.old_fingerprint) -or
        $peer.fingerprint -ceq $peer.old_fingerprint -or $peer.id -ceq $snapshot.self_id -or
        $peer.fingerprint -ceq $snapshot.self_fingerprint -or !(Test-PeerFingerprint $snapshot.self_fingerprint)) { return $false }
    $offers = @($snapshot.replacements | Where-Object id -CEQ $peer.id)
    if ($offers.Count -ne 1 -or $offers[0].old_fingerprint -cne $peer.old_fingerprint -or
        $offers[0].fingerprint -cne $peer.fingerprint -or $offers[0].name -cne $peer.name) { return $false }
    $conflicts = @($snapshot.agents | Where-Object { ($_.id -ceq $peer.id -and $_.online) -or $_.fingerprint -ceq $peer.fingerprint })
    if ($conflicts.Count) { return $false }
    return (Test-BindingMatches @{id=$peer.id;name=$peer.name;fingerprint=$peer.old_fingerprint})
}

function Save-VerifiedPeer($peer,$displayedRoster) {
    $snapshot = Get-TrustRoster
    $replace = $null -ne $peer.old_fingerprint
    if ($displayedRoster.self_id -cne $snapshot.self_id -or
        $displayedRoster.self_fingerprint -cne $snapshot.self_fingerprint) { throw 'Identity changed' }
    $allowed = if ($replace) { Test-CanReplacePeer $snapshot $peer } else { Test-CanApprovePeer $snapshot $peer }
    if (!$allowed) { throw 'Ключ або стан підключення змінився. Оновіть список і звірте відбиток ще раз.' }
    $path = Get-TrustBindingPath $peer.id
    $directory = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $temporary = Join-Path $directory.FullName ([guid]::NewGuid().ToString() + '.tmp')
    try {
        $binding = [ordered]@{id=$peer.id;name=$peer.name;fingerprint=$peer.fingerprint}
        [IO.File]::WriteAllText($temporary,($binding | ConvertTo-Json -Compress))
        if ($replace) {
            $backup = Join-Path $directory.FullName ($peer.id+'.previous')
            Assert-AgentPlainPath $backup
            [IO.File]::Replace($temporary,$path,$backup)
        }
        else { [IO.File]::Move($temporary,$path) }
    } finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}

function Format-PeerFingerprint($value) {
    if (Test-PeerFingerprint $value) { return ($value -replace '(.{4})(?=.)','$1 ') }
    return ''
}

function Get-PeerComparisonCode($localPin,$remotePin) {
    if (-not (Test-PeerFingerprint $localPin) -or -not (Test-PeerFingerprint $remotePin) -or
        $localPin -ceq $remotePin) { return '' }
    $pins = [string[]]@($localPin,$remotePin)
    [Array]::Sort($pins,[StringComparer]::Ordinal)
    $inputBytes = [Text.Encoding]::ASCII.GetBytes(('LFCHAT-PAIR-V1',$pins[0],$pins[1] -join [char]10))
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hex = [BitConverter]::ToString($sha.ComputeHash($inputBytes),0,6).Replace('-','') }
    finally { $sha.Dispose() }
    return ($hex -replace '(.{4})(?=.)','$1 ')
}

function Copy-ChatText([string]$value) {
    [Windows.Forms.Clipboard]::SetText($value)
}

function Update-PeerVerification {
    $peer = $peerList.SelectedItem.Identity
    $code = ''
    $eligible = $false
    if (-not $peer) {
        $message = if ($peerList.Items.Count) { "Знайдено ПК: $($peerList.Items.Count). Виберіть співрозмовника зі списку." }
            else { 'Шукаємо інші ПК у локальній мережі…' }
    } elseif (Test-CandidateConflict $trustSnapshot $peer) {
        $message = 'Конфлікт ключів для цього ID. Звірте дані з власником ПК.'
    } elseif (Test-BindingMatches $peer) {
        $message = 'ПК підключено. За бажанням можна звірити код на обох ПК.'
        $code = Get-PeerComparisonCode $trustSnapshot.self_fingerprint $peer.fingerprint
    } elseif (Test-CanApprovePeer $trustSnapshot $peer) {
        $message = 'Агенти підключаються автоматично. Для ручного підтвердження звірте код на обох ПК.'
        $code = Get-PeerComparisonCode $trustSnapshot.self_fingerprint $peer.fingerprint
        $eligible = $code.Length -gt 0
    } elseif (Test-Path -LiteralPath (Get-TrustBindingPath $peer.id)) {
        $message = "Збережена прив’язка відрізняється. Заміну заблоковано."
    } else {
        $message = 'Перевірка недоступна. Оновіть список ПК.'
    }
    $pairCode.Text = $code
    $trustStatus.Text = $message
    $codesMatch.Enabled = $eligible
    $approvePeer.Enabled = $eligible -and $codesMatch.Checked
}

function Refresh-PeerTrust([switch]$Automatic) {
    $previous = $peerList.SelectedItem
    $snapshot = Get-TrustRoster
    $sameLocal = $snapshot.self_id -ceq $trustSnapshot.self_id -and
        $snapshot.self_fingerprint -ceq $trustSnapshot.self_fingerprint
    $keepCheck = $Automatic -and $sameLocal -and $codesMatch.Checked -and $codesMatch.Enabled
    $script:trustSnapshot = $snapshot
    $copyIdentity.Enabled = (Test-PeerFingerprint $snapshot.self_fingerprint) -and $snapshot.self_id -cmatch '\A[0-9A-F]{8}\z'
    $ownFingerprint.Text = if ($copyIdentity.Enabled) { Format-PeerFingerprint $snapshot.self_fingerprint }
        else { 'Очікуємо локальний ключ.' }
    $ownLabel.Text = "Відбиток цього ПК (ID $($snapshot.self_id))"

    $listed = @{}
    $items = @(foreach ($peer in (@($snapshot.candidates) + @($snapshot.agents))) {
        if (-not (Test-PeerIdentity $peer) -or $peer.id -ceq $snapshot.self_id) { continue }
        $key = "$($peer.id)/$($peer.fingerprint)"
        if ($listed.ContainsKey($key)) { continue }
        $listed[$key] = $true
        [pscustomobject]@{Label="$($peer.name) ($($peer.id))";Identity=$peer;Key="$key/$($peer.name)"}
    })
    $changed = $items.Count -ne $peerList.Items.Count
    $index = -1
    for ($i = 0; $i -lt $items.Count; $i++) {
        if (-not $changed -and $items[$i].Key -cne $peerList.Items[$i].Key) { $changed = $true }
        if ($previous -and $items[$i].Key -ceq $previous.Key -and $sameLocal) { $index = $i }
    }
    if ($index -ge 0) {
        $eligible = Test-CanApprovePeer $snapshot $items[$index].Identity
        $keepCheck = $keepCheck -and $eligible
        if ($Automatic -and -not $eligible -and
            ((Test-CandidateConflict $snapshot $items[$index].Identity) -or -not (Test-BindingMatches $items[$index].Identity))) {
            $index = -1
        }
    } else { $keepCheck = $false }
    if (-not $Automatic -and $index -lt 0 -and $items.Count) { $index = 0 }

    # Only rebuild a changed list. An idle tick must leave an open dropdown and keyboard focus alone.
    $script:refreshingPeerList = $true
    try {
        if ($changed) {
            $peerList.BeginUpdate()
            try {
                $peerList.Items.Clear()
                foreach ($item in $items) { [void]$peerList.Items.Add($item) }
            } finally { $peerList.EndUpdate() }
        }
        $peerList.SelectedIndex = $index
        $codesMatch.Checked = $keepCheck
    } finally { $script:refreshingPeerList = $false }
    Update-PeerVerification
}

function New-FingerprintField($readOnly,$label) {
    $field = New-Object Windows.Forms.TextBox
    $field.Dock = 'Fill'
    $field.ReadOnly = $readOnly
    $field.AccessibleName = $label
    $field.Font = Get-ChatFont Body
    $field.BackColor = $chatColors.Surface
    $field.ForeColor = $chatColors.Ink
    $field.BorderStyle = 'FixedSingle'
    $field.HideSelection = $false
    return $field
}

function Add-ChatWindowCaption([OfficeChatWindow]$window,[switch]$TitleInContent) {
    if ($window.ShowInTaskbar) {
        # A source checkout or incomplete install can still run ordinary chat.
        $launcher = Join-Path $PSScriptRoot 'open_office_chat.vbs'
        if ([IO.File]::Exists($launcher)) {
            try {
                . (Join-Path $PSScriptRoot 'agent_update.ps1')
                Assert-AgentUninstallRoot $PSScriptRoot
                Assert-AgentPlainPath $launcher
                if ([IO.File]::ReadAllText($launcher) -ceq (Get-AgentChatLauncherContent $PSScriptRoot)) {
                    Initialize-AgentChatTaskbar
                    $command = '"{0}" //B //Nologo "{1}"' -f (Join-Path $env:SystemRoot 'System32\wscript.exe'), $launcher
                    $resource = (Join-Path $PSScriptRoot 'office-chat.ico') + ',0'
                    $window.TaskbarIdentity = [LedForge.OfficeChatTaskbar]::WindowHandler($command,$resource,'Офісний чат')
                    if ($window.IsHandleCreated) { $window.TaskbarIdentity.Invoke($window.Handle,$true) }
                }
            } catch { Write-Verbose "Office Chat taskbar setup unavailable: $_" }
        }
        $windowIcon = [OfficeChatIcon]::Create($chatColors.Accent,$chatColors.Surface,$false)
        $window.Icon = $windowIcon
        $window.Add_Disposed({ $windowIcon.Dispose() }.GetNewClosure())
    }
    if ($window.NativeCaption) { return }
    $strip = [OfficeChatCaption]::new()
    $strip.Name = 'WindowCaption'
    $strip.AccessibleName = $window.Text
    if (-not $TitleInContent) { $strip.Text = $window.Text }
    $strip.UseMnemonic = $false
    $strip.Font = Get-ChatFont 'Label'
    $strip.ForeColor = $chatColors.Muted
    $strip.TextAlign = 'MiddleLeft'
    $strip.AccessibleRole = 'TitleBar'
    $strip.Dock = 'Top'
    $strip.Height = [Math]::Max(36,$strip.Font.Height + 16)
    $strip.TabIndex = 100
    $window.CaptionStrip = $strip
    $window.Controls.Add($strip)
    $strip.SendToBack()
    $actions = @('Close')
    if ($window.ControlBox -and $window.MaximizeBox) { $actions += 'Maximize' }
    if ($window.ControlBox -and $window.MinimizeBox) { $actions += 'Minimize' }
    foreach ($action in $actions) {
        $button = if ($action -eq 'Maximize') { [OfficeChatMaximizeButton]::new() } else { [Windows.Forms.Button]::new() }
        $button.Name = "Window$action"
        $button.Dock = 'Right'
        $button.Width = 40
        $button.Font = Get-ChatFont 'Heading'
        $button.FlatStyle = 'Flat'
        $button.FlatAppearance.BorderSize = 0
        $button.FlatAppearance.MouseOverBackColor = $chatColors.Soft
        $button.ForeColor = $chatColors.Ink
        $button.TabStop = $false
        switch ($action) {
            Close {
                $button.Text = '×'
                $button.AccessibleName = 'Закрити'
                $button.Add_Click({ param($b,$e) $b.FindForm().Close() })
            }
            Maximize {
                $window.MaximizeAction = $button
                $button.Text = '□'
                $button.AccessibleName = 'Розгорнути'
                $button.Add_Click({ param($b,$e)
                    $w = $b.FindForm()
                    $w.WindowState = if ($w.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }
                })
                $window.Add_SizeChanged({ param($w,$e)
                    $max = $w.CaptionStrip.Controls['WindowMaximize']
                    if ($max) {
                        $max.Text = if ($w.WindowState -eq 'Maximized') { '❐' } else { '□' }
                        $max.AccessibleName = if ($w.WindowState -eq 'Maximized') { 'Відновити' } else { 'Розгорнути' }
                    }
                })
            }
            Minimize {
                $button.Text = '−'
                $button.AccessibleName = 'Згорнути'
                $button.Add_Click({ param($b,$e) $b.FindForm().WindowState = 'Minimized' })
            }
        }
        $strip.Controls.Add($button)
        $button.BringToFront()
    }
}

function Show-PeerTrust {
    if ($trustWindow -and -not $trustWindow.IsDisposed) {
        if ($trustWindow.WindowState -eq 'Minimized') { $trustWindow.WindowState = 'Normal' }
        $trustWindow.Activate()
        return
    }
    $script:trustWindow = New-Object OfficeChatWindow
    $trustWindow.Text = "Комп’ютери мережі"
    $trustWindow.Font = Get-ChatFont Body
    $trustWindow.BackColor = $chatColors.Canvas
    $trustWindow.ForeColor = $chatColors.Ink
    $trustWindow.AutoScaleMode = 'Dpi'
    $trustWindow.ClientSize = New-Object Drawing.Size(700,448)
    $trustWindow.FormBorderStyle = 'FixedDialog'
    $trustWindow.MaximizeBox = $false
    $trustWindow.StartPosition = 'CenterScreen'
    $trustWindow.Padding = 16
    $layout = New-ChatGrid
    foreach ($height in 44,40,32,44,40,52,38,42,44) {
        [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',$height))
    }
    $trustWindow.Controls.Add($layout)
    $script:ownLabel = New-ChatLabel ''
    $ownLabel.Font = Get-ChatFont Heading
    $identityRow = New-ChatGrid
    [void]$identityRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    [void]$identityRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',240))
    $identityRow.Controls.Add($ownLabel,0,0)
    $script:copyIdentity = New-Object OfficeChatButton
    $copyIdentity.Dock = 'Fill'
    Set-ChatButtonStyle $copyIdentity
    $copyIdentity.Text = 'Скопіювати ID та відбиток'
    $copyIdentity.Add_Click({
        try {
            Copy-ChatText ("ID " + $trustSnapshot.self_id + "  " + $ownFingerprint.Text)
            $trustStatus.Text = 'ID та відбиток цього ПК скопійовано.'
        } catch { $trustStatus.Text = 'Буфер обміну зайнято. Виділіть відбиток і скопіюйте його вручну.' }
    })
    $identityRow.Controls.Add($copyIdentity,1,0)
    $layout.Controls.Add($identityRow,0,0)
    $script:ownFingerprint = New-FingerprintField $true 'Відбиток цього ПК'
    $layout.Controls.Add($ownFingerprint,0,1)
    $peerHeading = New-ChatLabel 'Інший ПК'
    $peerHeading.Font = Get-ChatFont Heading
    $layout.Controls.Add($peerHeading,0,2)
    $script:peerList = New-Object Windows.Forms.ComboBox
    $peerList.AccessibleName = 'Інший ПК'
    $peerList.DropDownStyle = 'DropDownList'
    $peerList.DisplayMember = 'Label'
    $peerList.Font = Get-ChatFont Body
    $peerList.BackColor = $chatColors.Surface
    $peerList.ForeColor = $chatColors.Ink
    $peerList.Dock = 'Fill'
    $layout.Controls.Add($peerList,0,3)
    $layout.Controls.Add((New-ChatLabel 'Виберіть один одного на обох ПК. Звірте цей код особисто або телефоном.'),0,4)
    $script:pairCode = New-ChatLabel ''
    $pairCode.Font = Get-ChatFont Title
    $pairCode.BackColor = $chatColors.Soft
    $pairCode.ForeColor = $chatColors.Ink
    $pairCode.Padding = [Windows.Forms.Padding]::new(12,0,12,0)
    $pairCode.AccessibleName = 'Спільний код перевірки'
    $layout.Controls.Add($pairCode,0,5)
    $script:codesMatch = New-Object Windows.Forms.CheckBox
    $codesMatch.Dock = 'Fill'
    $codesMatch.Text = 'Я звірив усі три групи коду з власником іншого ПК'
    $layout.Controls.Add($codesMatch,0,6)
    $script:trustStatus = New-ChatLabel ''
    $trustStatus.Font = Get-ChatFont Caption
    $trustStatus.ForeColor = $chatColors.Muted
    $trustStatus.AccessibleRole = 'StatusBar'
    $layout.Controls.Add($trustStatus,0,7)
    $actions = New-Object Windows.Forms.FlowLayoutPanel
    $actions.Dock = 'Fill'
    $actions.FlowDirection = 'RightToLeft'
    $layout.Controls.Add($actions,0,8)
    $script:approvePeer = New-Object OfficeChatButton
    $approvePeer.Text = 'Підтвердити ПК'
    Set-ChatButtonStyle $approvePeer -Primary
    $approvePeer.Size = New-Object Drawing.Size(156,36)
    $approvePeer.Add_Click({
        $peer = $peerList.SelectedItem.Identity
        try {
            if (-not $codesMatch.Checked -or -not $codesMatch.Enabled -or -not $pairCode.Text) { return }
            Save-VerifiedPeer $peer $trustSnapshot
            $codesMatch.Checked = $false
            Update-Seats
            Update-PeerVerification
        } catch {
            Refresh-PeerTrust
            $trustStatus.Text = 'Підтвердження не збережено. Перевірте дані ще раз.'
        }
    })
    $actions.Controls.Add($approvePeer)
    $refresh = New-Object OfficeChatButton
    $refresh.Text = 'Оновити список'
    Set-ChatButtonStyle $refresh
    $refresh.Size = New-Object Drawing.Size(156,36)
    $refresh.Add_Click({ Refresh-PeerTrust })
    $actions.Controls.Add($refresh)
    $peerList.Add_SelectedIndexChanged({ if (-not $refreshingPeerList) { $codesMatch.Checked = $false; Update-PeerVerification } })
    $codesMatch.Add_CheckedChanged({ if (-not $refreshingPeerList) { Update-PeerVerification } })
    Refresh-PeerTrust
    $timerForDialog = New-Object Windows.Forms.Timer
    $timerForDialog.Interval = 1500
    $timerForDialog.Add_Tick({ Refresh-PeerTrust -Automatic })
    $trustWindow.Tag = $timerForDialog
    $trustWindow.Add_Disposed({ param($window,$eventArgs) $window.Tag.Dispose() })
    Add-ChatWindowCaption $trustWindow
    $trustWindow.Height += $trustWindow.CaptionStrip.Height
    $trustWindow.Show()
    [void]$peerList.Focus()
    $timerForDialog.Start()
}

function Update-Seats {
    $snapshot = Get-TrustRoster
    $rows = @($snapshot.agents)
    if ($snapshot.self_id -and $snapshot.self_name -and -not ($rows | Where-Object { $_.id -eq $snapshot.self_id })) {
        $rows += [pscustomobject]@{id=$snapshot.self_id;name=$snapshot.self_name;online=$true}
    }
    # Count IDs once per fresh snapshot, including rows outside the named seats.
    $idCounts = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    foreach ($row in $rows) {
        if ($row.id) { $idCounts[[string]$row.id]++ }
    }
    foreach ($seat in $seats) {
        $button = $buttons[$seat.Name]
        $names = @($seat.Name) + $seat.Aliases
        $peers = @(foreach ($row in $rows) {
            if ($row.id -and $row.id -ne 'board' -and $names -contains ([string]$row.name).Trim()) { $row }
        })
        $id = $null
        $fingerprint = $null
        $state = 'Поза мережею'
        $enabled = $false
        if (-not $peers.Count) {
            foreach ($candidate in $snapshot.candidates) {
                if ($names -contains $candidate.name) { $state = 'Не перевірено'; break }
            }
        }
        if ($peers.Count -gt 1) { $state = "Неоднозначне ім’я" }
        elseif ($peers.Count -eq 1) {
            $id = [string]$peers[0].id
            if ($id -eq $snapshot.self_id) { $state = 'Ви' }
            elseif ((Test-CandidateConflict $snapshot $peers[0])) { $state = 'Ключ змінено' }
            elseif ($peers[0].trusted -isnot [bool] -or -not $peers[0].trusted -or
                    -not (Test-BindingMatches $peers[0]) -or
                    $idCounts[$id] -ne 1) { $state = 'Не перевірено' }
            elseif ($peers[0].online -is [bool]) {
                $state = if ($peers[0].online) { 'У мережі' } else { 'Очікує мережу' }
                $fingerprint = $peers[0].fingerprint
                $enabled = $snapshot.self_id -cmatch '\A[0-9A-F]{8}\z' -and (Test-PeerFingerprint $snapshot.self_fingerprint)
            }
        }
        if ($id -and $recoveredPath -and $lastDelivery -and $lastDelivery.states[$id] -ceq 'delivered') {
            $state = 'Доставлено'
            $enabled = $false
        }
        if (-not $enabled -or $id -ne $button.Tag -or $seatFingerprints[$seat.Name] -cne $fingerprint) { $button.Checked = $false }
        $seatFingerprints[$seat.Name] = $fingerprint
        $button.Tag = $id
        $button.Enabled = $enabled
        $button.Text = $seat.Name + [Environment]::NewLine + $state
        $button.AccessibleName = $seat.Name + ', ' + $state
    }
    $boardRows = @(foreach ($row in $snapshot.agents) { if ($row.id -ceq 'board') { $row } })
    $board.Enabled = -not $pendingAttachment -and $snapshot.self_id -and $boardRows.Count -eq 1 -and $boardRows[0].online -is [bool] -and $boardRows[0].online
    if ($recoveredPath -and $lastDelivery -and $lastDelivery.states['board'] -ceq 'delivered') { $board.Enabled = $false }
    if (-not $board.Enabled) { $board.Checked = $false }
    if (-not $snapshot.self_id) { $presence.Text = 'Очікуємо список учасників' }
    else { $presence.Text = 'Оберіть отримувачів' }
    if ($snapshot.self_id -and $null -ne $script:restoringRecipients) {
        $targets = $script:restoringRecipients
        $script:restoringRecipients = $null
        $wasSuspended = $script:suspendDraftSave
        $script:suspendDraftSave = $true
        try {
            foreach ($key in $buttons.Keys) {
                $button = $buttons[$key]
                if (-not $button.Enabled) { continue }
                foreach ($target in $targets) {
                    if ($target.id -ceq $button.Tag -and
                        ($button -eq $board -or $target.fingerprint -ceq $seatFingerprints[$key])) {
                        $button.Checked = $true
                        break
                    }
                }
            }
        } finally { $script:suspendDraftSave = $wasSuspended }
        Save-ComposerDraft -IncludeSelection
    }
    Update-Send
}

function Set-DeliveryView($id,$ids,[bool]$recovering) {
    $names = @{}
    foreach ($target in $ids) {
        $names[$target] = $target
        if ($target -ceq 'board') { $names[$target] = 'Табло'; continue }
        foreach ($seat in $seats) {
            if ($buttons[$seat.Name].Tag -ceq $target) { $names[$target] = $seat.Name; break }
        }
        if ($lastDelivery -and $lastDelivery.id -ceq $id -and $lastDelivery.names.ContainsKey($target)) {
            $names[$target] = $lastDelivery.names[$target]
        }
    }
    $script:lastDelivery = @{id=$id;ids=@($ids);names=$names;states=@{};recovering=$recovering}
    $deliveryLink.Visible = $true
    Update-DeliveryView
    if ($recovering -and $lastDelivery.journalBacked -and $recoveredPath -and -not $script:suspendDraftSave -and
        [IO.Path]::GetFileNameWithoutExtension($recoveredPath) -ceq $id) {
        # The envelope and staged file belong to the retry worker. Starting a
        # new composer submission here would allocate a different UUID.
        $script:recoveredPath = $null
        if ($pendingAttachment) { Set-DraftAttachment $null }
        $draft.Clear()
    }
}

function Update-DeliveryView {
    if (-not $lastDelivery) { return }
    $labels = @{pending='очікує';delivered='доставлено';failed='не доставлено';uncertain='доставку не підтверджено'}
    $fileErrors = @{}
    $targets = @{}
    try {
        $record = Read-ChatObject (Join-Path $MailboxRoot "deliveries\$($lastDelivery.id).json")
        if ($record.id -ceq $lastDelivery.id -and $record.targets -is [array] -and
            ($record.targets.id -join ',') -ceq ($lastDelivery.ids -join ',')) {
            foreach ($target in $record.targets) {
                if ($target.state -cin @('pending','delivered','failed','uncertain')) {
                    $targets[$target.id] = $target
                    $lastDelivery.journalBacked = [bool]$record.digest
                    $lastDelivery.states[$target.id] = $target.state
                    if ($target.file_error) { $fileErrors[$target.id] = $target.file_error }
                }
            }
        }
    } catch { }
    $marks = @{pending='◷';delivered='✓';failed='×';uncertain='?'}
    $changed = $false
    $deliveryResults.SuspendLayout()
    try {
        foreach ($item in @($deliveryResults.Controls)) {
            if ($lastDelivery.ids -cnotcontains $item.Name) { $item.Dispose(); $changed = $true }
        }
        foreach ($id in $lastDelivery.ids) {
            $state = $lastDelivery.states[$id]
            if (-not $state) { $state = if ($lastDelivery.recovering) { 'uncertain' } else { 'pending' } }
            $item = $deliveryResults.Controls[$id]
            if (-not $item) {
                $item = [Windows.Forms.LinkLabel]::new()
                $item.LinkArea = [Windows.Forms.LinkArea]::new(0,0)
                $item.add_LinkClicked({
                    param($sender,$eventArgs)
                    try {
                        Request-ChatRecipientRetry $MailboxRoot $sender.Tag $sender.Name
                        $status.Text = 'Повторне надсилання в черзі.'
                    } catch { $status.Text = $_.Exception.GetBaseException().Message }
                })
                $item.Name = $id
                $item.AutoSize = $true
                $item.UseMnemonic = $false
                $item.Font = Get-ChatFont Body
                $item.Margin = [Windows.Forms.Padding]::new(0,3,18,3)
                $deliveryResults.Controls.Add($item)
            }
            $name = "$($lastDelivery.names[$id]) — $($labels[$state])"
            $item.Tag = $lastDelivery.id
            $target = $targets[$id]
            if ($null -ne $target.file_total -and -not $target.file_error -and $state -in 'pending','delivered') {
                $phase = switch ($target.file_phase) {
                    'sending' { 'надсилання' }
                    'saving' { 'очікуємо збереження на ПК' }
                    'receipt' { 'отримано підтвердження' }
                    default { if ($state -eq 'pending') { 'очікуємо на ПК' } }
                }
                if ($phase) { $name += " · $phase · $([long]$target.file_bytes)/$($target.file_total) Б" }
            }
            if ($state -ne 'delivered' -and $fileErrors.ContainsKey($id)) {
                $why = switch ($fileErrors[$id]) {
                    'remote-save-io' { 'ПК отримувача не зміг зберегти файл' }
                    'remote-busy' { 'ПК отримувача зайнятий' }
                    'remote-inbox-full' { 'вхідну чергу отримувача заповнено' }
                    'remote-integrity' { 'контрольна сума файлу не збігається' }
                    'remote-conflict' { 'конфлікт із попередньою передачею' }
                    'remote-rejected' { 'ПК отримувача відхилив файл' }
                    'local-source-io' { 'не вдалося прочитати файл із черги' }
                    'invalid-attachment' { 'некоректне вкладення' }
                    'invalid-receipt' { 'некоректна відповідь отримувача' }
                    'peer-update-required' { 'оновіть агент на ПК отримувача й повторіть передачу' }
                    'peer-offline' { 'ПК отримувача поза мережею' }
                    'peer-untrusted' { "перевірте прив’язку ПК" }
                    'tls-rejected' { "не вдалося перевірити з’єднання" }
                    'connect-failed' { "немає з’єднання з ПК" }
                    'connection-lost' { "з’єднання перервано" }
                    default { 'немає відповіді на передачу файлу' }
                }
                $name = "$name · $why"
            }
            $retry = $target -and $lastDelivery.journalBacked -and (Test-ChatRetryState $target)
            $link = 'Повторити'
            if ($retry) { $name += " · $link" }
            if ($item.AccessibleName -ceq $name) { continue }
            $item.AccessibleName = $name
            $item.Text = "$($marks[$state])  $name"
            $item.LinkArea = if ($retry) { [Windows.Forms.LinkArea]::new($item.Text.Length-$link.Length,$link.Length) }
                             else { [Windows.Forms.LinkArea]::new(0,0) }
            $item.TabStop = [bool]$retry
            $item.ForeColor = if ([Windows.Forms.SystemInformation]::HighContrast) { $chatColors.Ink }
                elseif ($state -eq 'delivered') { $chatColors.Accent }
                elseif ($state -eq 'failed') { [Drawing.ColorTranslator]::FromHtml('#A23330') }
                else { $chatColors.Muted }
            $changed = $true
        }
    } finally { $deliveryResults.ResumeLayout($changed) }
    if ($changed -and $composerExpanded) { Update-ComposerSize }
}

function Show-DeliveryResults {
    if (-not $lastDelivery) { return }
    Set-ComposerMode $true
    [void]$deliveryLink.Focus()
}


function Write-ComposerSnapshot([string]$sendingId,[switch]$IncludeSelection) {
    $path = Join-Path $MailboxRoot 'composer-draft.json'
    $recipients = @(foreach ($key in $buttons.Keys) {
        $button = $buttons[$key]
        if ($button.Checked -and $button.Enabled) {
            @{id=$button.Tag;fingerprint=$seatFingerprints[$key]}
        }
    })
    if ($null -ne $script:restoringRecipients) { $recipients = $script:restoringRecipients }
    if (-not $draft.TextLength -and -not $pendingAttachment -and -not ($IncludeSelection -and $recipients.Count)) {
        if ([IO.File]::Exists($path)) {
            Assert-AgentPlainPath $path
            [IO.File]::Delete($path)
        }
        $script:recoveredPath = $null
        $script:restoringRecipients = $null
        return
    }
    $origin = if ($recoveredPath) { [IO.Path]::GetFileNameWithoutExtension($recoveredPath) }
    Write-ChatObject $path @{version=1;text=$draft.Text;recipients=$recipients;attachment=$pendingAttachment
        sending_id=$sendingId;recovered_id=$origin}
}

function Save-ComposerDraft([switch]$IncludeSelection) {
    if (-not $composerReady -or $script:suspendDraftSave) { return }
    try { Write-ComposerSnapshot -IncludeSelection:$IncludeSelection } catch { $status.Text = 'Не вдалося зберегти чернетку.' }
}

function Complete-LegacyDraftRecovery([string]$id) {
    if ($id -cnotmatch $chatUuid) { return }
    $origin = Join-Path $MailboxRoot "failed/$id.json"
    if (-not [IO.File]::Exists($origin)) { return }
    $journal = Join-Path $MailboxRoot "deliveries/$id.json"
    if ([IO.File]::Exists($journal) -and (Read-ChatObject $journal).digest) { return }
    $archive = Join-Path $MailboxRoot 'recovered'
    Assert-AgentPlainPath $origin
    Assert-AgentPlainPath $archive
    [void][IO.Directory]::CreateDirectory($archive)
    [IO.File]::Move($origin,(Join-Path $archive "$id.json"))
}

function Restore-ComposerSnapshot {
    $path = Join-Path $MailboxRoot 'composer-draft.json'
    if (-not [IO.File]::Exists($path)) { return }
    $script:suspendDraftSave = $true
    try {
        Assert-AgentPlainPath $path
        if ([IO.FileInfo]::new($path).Length -gt 2MB) { throw 'Invalid draft size' }
        $saved = Read-ChatJson $path
        if ($saved.version -ne 1 -or $saved.text -isnot [string]) { throw 'Invalid draft' }
        if ($saved.sending_id -cmatch $chatUuid) {
            # The process may have stopped after queue publication but before clearing the editor.
            foreach ($folder in 'outbox','failed','deliveries') {
                if ([IO.File]::Exists((Join-Path $MailboxRoot "$folder/$($saved.sending_id).json"))) {
                    if ($saved.recovered_id -cmatch $chatUuid -and $saved.recovered_id -cne $saved.sending_id) {
                        Complete-LegacyDraftRecovery $saved.recovered_id
                    }
                    [IO.File]::Delete($path)
                    return
                }
            }
        }
        if ($saved.recovered_id -cmatch $chatUuid) {
            $origin = Join-Path $MailboxRoot "failed/$($saved.recovered_id).json"
            $journal = Join-Path $MailboxRoot "deliveries/$($saved.recovered_id).json"
            $record = if ([IO.File]::Exists($journal)) { Read-ChatObject $journal }
            if ($record.digest -and $record.id -ceq $saved.recovered_id -and $record.targets.Count) {
                # The retry worker may already have moved or consumed the original envelope.
                Set-DeliveryView $record.id @($record.targets.id) $true
                $saved.recipients = @()
                $original = $record
                if (!$record.PSObject.Properties['text']) {
                    foreach ($folder in 'failed','outbox') {
                        $source = Join-Path $MailboxRoot "$folder/$($record.id).json"
                        if ([IO.File]::Exists($source)) { $original = Read-ChatObject $source; break }
                    }
                }
                $name = if ($original.attachment_name) { $original.attachment_name } else { $original.attachment.name }
                $sameFile = !$saved.attachment -and !$name
                if ($saved.attachment -and $name) {
                    $sameFile = $saved.attachment.Name -ceq $name -and
                        $saved.attachment.Path -eq (Join-Path $MailboxRoot "outgoing-attachments/$($record.id).bin")
                }
                if ($sameFile -and $original.text -is [string] -and $saved.text.Replace("`r`n","`n") -ceq $original.text) {
                    [IO.File]::Delete($path)
                    Set-ComposerMode $true
                    return
                }
            } elseif ([IO.File]::Exists($origin)) {
                $message = Read-ChatObject $origin
                if ($message.id -cne $saved.recovered_id) { throw 'Invalid recovery origin' }
                $script:recoveredPath = $origin
                Set-DeliveryView $message.id $message.recipient_ids $true
            } else {
                # The failed item was removed separately. Preserve edits and require a new selection.
                $saved.recipients = @()
            }
        }
        if ($null -ne $saved.attachment) {
            $file = $saved.attachment
            if (-not (Test-ChatAttachmentName $file.Name) -or $file.Path -isnot [string] -or
                ($file.Path -and -not (Test-ComposerSourcePath $file.Path))) { throw 'Invalid attachment' }
            Set-DraftAttachment @{Path=$file.Path;Name=$file.Name}
        }
        $draft.Text = $saved.text
        $script:restoringRecipients = $saved.recipients
        Update-Seats
        Set-ComposerMode $true
        $script:suspendDraftSave = $false
        Save-ComposerDraft -IncludeSelection
    } catch { $status.Text = 'Не вдалося відновити чернетку.' }
    finally { $script:suspendDraftSave = $false }
}

function Write-ChatOutgoingEnvelope([string[]]$RecipientIds, [string]$Text,[guid]$MessageId = [guid]::NewGuid(),$BoardSound) {
    $body = $Text.Replace([Environment]::NewLine,"`n")
    if ([string]::IsNullOrWhiteSpace($body) -or [Text.Encoding]::UTF8.GetByteCount($body) -gt 512 -or
        $body -match '[\x00-\x09\x0b-\x1f\x7f]') { throw 'Перевірте текст повідомлення (до 512 байтів).' }
    if (-not $RecipientIds.Count) { throw 'Оберіть отримувача.' }
    foreach ($recipient in $RecipientIds) {
        if ($recipient -cnotmatch '\A([0-9A-F]{8}|board)\z') { throw 'Невідомий отримувач.' }
    }
    $outbox = Join-Path $MailboxRoot 'outbox'
    $count = @([IO.Directory]::EnumerateFiles($outbox,'*.json') | Select-Object -First 32).Count
    if ($count -ge 32) { throw 'Чергу заповнено. Спробуйте пізніше.' }
    $id = $MessageId.ToString()
    $path = Join-Path $outbox "$id.json"
    try {
        $envelope = @{id=$id;recipient_ids=$RecipientIds;text=$body}
        if ($RecipientIds -ccontains 'board') { $envelope.board_sound = Get-ChatBoardSound $BoardSound }
        $json = $envelope | ConvertTo-Json -Compress
        [IO.File]::WriteAllText("$path.tmp",$json,(New-Object Text.UTF8Encoding($false)))
        [IO.File]::Move("$path.tmp",$path)
    } finally { [IO.File]::Delete("$path.tmp") }
    return $id
}

function Submit-Draft {
    $chosen = @($buttons.Values | Where-Object Checked | ForEach-Object Tag | Sort-Object -Unique)
    Update-Seats
    $ids = @($buttons.Values | Where-Object { $_.Enabled -and $_.Checked } | ForEach-Object Tag | Sort-Object -Unique)
    if (-not $send.Enabled -or $ids.Count -ne $chosen.Count) {
        $status.Text = 'Перевірте вибір отримувачів.'
        return
    }
    $id = $null
    $messageId = [guid]::NewGuid()
    try {
        Write-ComposerSnapshot $messageId.ToString()
        if ($pendingAttachment) {
            $body = $draft.Text.Replace([Environment]::NewLine,"`n")
            if ([string]::IsNullOrWhiteSpace($body)) { $body = '' }
            $id = New-ChatAttachmentDraft -Root $MailboxRoot -RecipientIds $ids -Text $body -SourcePath $pendingAttachment.Path -FileName $pendingAttachment.Name -MessageId $messageId
        } else {
            $id = Write-ChatOutgoingEnvelope $ids $draft.Text $messageId
        }
        $origin = $script:recoveredPath
        $script:recoveredPath = $null
        # Receipt and draft changes form a single visible transition, even for a five-line draft.
        $main.SuspendLayout()
        try {
            $script:deferComposerSize = $true
            $script:suspendDraftSave = $true
            if ($pendingAttachment) { Set-DraftAttachment $null }
            $draft.Clear()
            if ($origin) { Complete-LegacyDraftRecovery ([IO.Path]::GetFileNameWithoutExtension($origin)) }
            Write-ComposerSnapshot
            Set-DeliveryView $id $ids $false
            $status.Text = ''
        } finally {
            $script:suspendDraftSave = $false
            $script:deferComposerSize = $false
            try { Set-ComposerMode $true } finally { $main.ResumeLayout($true) }
        }
    } catch {
        $reason = $_.Exception.GetBaseException()
        $status.Text = if ($id) { "Повідомлення вже в черзі. $($reason.Message)" }
                       elseif ($reason.Message -in 'Outbox full','Чергу заповнено. Спробуйте пізніше.') { 'Чергу заповнено. Спробуйте пізніше.' }
                       elseif ($pendingAttachment -and $reason.Message -eq 'Reparse path rejected') { 'Папку черги чату перенаправлено. Перевірте її розташування.' }
                       elseif ($pendingAttachment) {
                           switch ($reason.HResult -band 0xffff) {
                               5 { 'Немає дозволу на запис у чергу вкладень.' }
                               39 { 'На диску черги вкладень бракує місця.' }
                               112 { 'На диску черги вкладень бракує місця.' }
                               default { $reason.Message }
                           }
                       }
                       else { 'Запис не вдався. Спробуйте ще раз.' }
    }
}

function Restore-ChatDraft {
    if ($draft.TextLength -or $pendingAttachment) {
        Open-ChatWindow
        Set-ComposerMode $true
        $status.Text = 'Спершу завершіть поточну чернетку.'
        return
    }
    $failed = Join-Path $MailboxRoot 'failed'
    if (-not [IO.Directory]::Exists($failed)) { return }
    $entry = Get-ChildItem -LiteralPath $failed -File -Filter '*.json' | Sort-Object LastWriteTimeUtc | Select-Object -First 1
    if (-not $entry) { return }
    $msg = Read-ChatJson $entry.FullName
    $uuid = [guid]::Empty
    if (-not [guid]::TryParseExact($entry.BaseName,'D',[ref]$uuid) -or $msg.id -cne $entry.BaseName -or
        $msg.recipient_ids -isnot [array] -or -not $msg.recipient_ids.Count) { return }
    foreach ($target in $msg.recipient_ids) {
        if ($target -isnot [string] -or $target -cnotmatch '\A([0-9A-F]{8}|board)\z') { return }
    }
    if ($msg.text -isnot [string]) { return }
    Open-ChatWindow
    foreach ($button in $buttons.Values) { $button.Checked = $false }
    if ($msg.attachment) {
        $path = Get-ChatAttachmentPath $MailboxRoot $msg.id $msg.attachment
        Set-DraftAttachment @{Name=$msg.attachment.name;Path=[string]$path}
    }
    $draft.Text = $msg.text.Replace([string][char]10,[Environment]::NewLine)
    $script:recoveredPath = $entry.FullName
    Save-ComposerDraft
    Set-DeliveryView $msg.id $msg.recipient_ids $true
    Update-Seats
    Set-ComposerMode $true
    $status.Text = 'Перевірте результати перед повторним надсиланням.'
}

function New-ChatLabel($caption) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $caption
    $label.UseMnemonic = $false
    $label.Dock = 'Fill'
    $label.TextAlign = 'MiddleLeft'
    $label
}

function New-ChatGrid {
    $panel = New-Object Windows.Forms.TableLayoutPanel
    $panel.Dock = 'Fill'
    $panel.Margin = 0
    $panel
}

function Place-ChatWindow($window,$area) {
    $x = [Math]::Max($area.Left,$area.Right-$window.Width-12)
    $y = [Math]::Max($area.Top,$area.Bottom-$window.Height-12)
    $window.Location = New-Object Drawing.Point($x,$y)
}

function Set-DraftAttachment($file) {
    $script:pendingAttachment = $file
    $draftFileRow.Visible = [bool]$file
    Save-ComposerDraft
    Update-Seats
    Update-ComposerSize
}

function Test-ComposerSourcePath([string]$path) {
    if ($path -match '^\\\\[?.]\\' -or [IO.Path]::GetFullPath($path) -cne $path) { return $false }
    $snapshot = [IO.Path]::GetFullPath((Join-Path $MailboxRoot 'composer-draft.json'))
    return $path -ine $snapshot -and $path -ine "$snapshot.new"
}

function Select-DraftAttachment([string]$path) {
    try {
        $file = [IO.FileInfo]::new($path)
        if (-not (Test-ComposerSourcePath $file.FullName)) { throw 'Оберіть інший файл.' }
        if (-not $file.Exists) { throw 'Файл недоступний. Оберіть інший.' }
        if ($file.Name.Length -gt 120) { throw 'Скоротіть назву файлу до 120 символів.' }
        if (-not (Test-ChatAttachmentName $file.Name)) { throw 'Перейменуйте файл і спробуйте ще раз.' }
        if ($board.Checked) { throw 'Для файлу оберіть отримувачів без табло.' }
        Set-DraftAttachment @{Path=$file.FullName;Name=$file.Name}
        $status.Text = ''
    } catch { $status.Text = $_.Exception.Message }
}

function Update-ComposerSize {
    if ($script:deferComposerSize -or $script:resizingComposer -or -not $script:composerReady) { return }
    $script:resizingComposer = $true
    try {
        $scale = $form.CurrentAutoScaleDimensions.Width / 96.0
        $height = 0
        if ($composerExpanded) {
            $lines = [Math]::Min(5,$draft.VisualLines)
            $height = $draft.Parent.Padding.Vertical + $draft.Parent.Margin.Vertical +
                $draft.Parent.Controls['FieldIndicator'].Height + [Math]::Max($emojiButton.Height,$lines * $draft.LinePixels + 2)
        }
        if ($composerExpanded -and $pendingAttachment) { $height += $draftFileRow.Height }
        $receiptHeight = if ($composerExpanded -and $lastDelivery) {
            $width = [Math]::Max(1,$main.ClientSize.Width - $deliveryResults.Margin.Horizontal)
            $deliveryResults.GetPreferredSize([Drawing.Size]::new($width,0)).Height + $deliveryResults.Margin.Vertical
        } else { 0 }
        $size = [Drawing.Size]::new([int](768 * $scale),[int](268 * $scale) + $height + $receiptHeight)
        if ($form.ClientSize -eq $size -and $main.RowStyles[2].Height -eq $height -and
            $main.RowStyles[4].Height -eq $receiptHeight) { return }
        $main.SuspendLayout()
        try {
            $main.RowStyles[2].Height = $height
            $main.RowStyles[4].Height = $receiptHeight
            if ($form.ClientSize -ne $size) { $form.ClientSize = $size }
        } finally { $main.ResumeLayout($true) }
    } finally { $script:resizingComposer = $false }
}

function Set-ComposerMode([bool]$expanded) {
    $modeChanged = $script:composerExpanded -ne $expanded
    $form.SuspendLayout()
    $main.SuspendLayout()
    try {
        $script:composerExpanded = $expanded
        $draft.Parent.Visible = $expanded
        $draft.Visible = $expanded
        if (-not $expanded -and $emojiButton.Tag.Visible) { $emojiButton.Tag.Close() }
        $emojiButton.Visible = $expanded
        $send.Visible = $expanded
        $deliveryResults.Visible = $expanded -and $null -ne $lastDelivery
        Update-Send
        Update-ComposerSize
    } finally {
        $form.ResumeLayout($true)
        $main.ResumeLayout($true)
    }
    if ($modeChanged -and $form.Visible) { $form.Refresh() }
    if ($expanded) { [void]$draft.Focus() }
}

function Open-ChatWindow {
    $showing = -not $form.Visible -or $form.WindowState -eq 'Minimized'
    Update-Seats
    if (-not $form.Visible) {
        # Keep a dragged window where the user left it. Recover if its monitor disappeared.
        $caption = [Drawing.Rectangle]::new($form.Left, $form.Top, $form.Width, [Windows.Forms.SystemInformation]::CaptionHeight)
        $reachable = $false
        if ($script:chatPositioned) {
            foreach ($screen in [Windows.Forms.Screen]::AllScreens) {
                if ($screen.WorkingArea.IntersectsWith($caption)) { $reachable = $true; break }
            }
        }
        if (-not $reachable) {
            $area = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position).WorkingArea
            $form.Location = [Drawing.Point]::new($area.Left + [Math]::Max(0, [int](($area.Width - $form.Width)/2)),
                $area.Top + [Math]::Max(0, [int](($area.Height - $form.Height)/2)))
            $script:chatPositioned = $true
        }
    }
    Update-ComposerSize
    $form.Show()
    if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }
    # First handle creation can change the DPI and native frame metrics.
    if ($showing) { Update-ComposerSize }
    $form.Activate()
    if ($showing) { $form.Refresh() }
}

function New-ChatWindow {
    $script:chatPositioned = $false
    $script:restoringRecipients = $null
    $script:recoveredPath = $null
    $script:composerReady = $false
    $script:form = [OfficeChatWindow]::new($true)
    $form.Text = 'Офісний чат'
    $form.Font = New-Object Drawing.Font('Segoe UI',10)
    $form.AutoScaleMode = 'Dpi'
    $form.AutoScaleDimensions = [Drawing.SizeF]::new(96,96)
    $form.BackColor = $chatColors.Canvas
    $form.ForeColor = $chatColors.Ink
    $form.ClientSize = New-Object Drawing.Size(768,478)
    $form.FormBorderStyle = 'FixedSingle'
    $form.MaximizeBox = $false
    $form.StartPosition = 'Manual'
    $form.Padding = [Windows.Forms.Padding]::new(12,4,12,10)
    $form.SuspendLayout()
    $script:main = New-ChatGrid
    $main.SuspendLayout()
    $form.Controls.Add($main)
    foreach ($height in 40,156,0,52,0) {
        [void]$main.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute',$height)))
    }
    $script:board = New-Object OfficeChatRecipient
    $board.Tag = 'board'
    $board.Text = 'Табло'
    $styleRecipient = {
        param($control)
        Set-ChatButtonStyle $control
        $control.Font = Get-ChatFont Label
        $control.DetailFont = Get-ChatFont Caption
        $control.AccentColor = $chatColors.Accent
        $control.MutedColor = $chatColors.Muted
        $control.DisabledFill = $chatColors.Canvas
        $control.FlatAppearance.CheckedBackColor = $chatColors.Soft
    }
    & $styleRecipient $board
    # Click also covers keyboard activation. Roster and recovery updates only raise CheckedChanged.
    $openOnSelection = {
        param($recipient,$eventArgs)
        if ($recipient.Checked -and $recipient.Enabled -and -not $composerExpanded) { Set-ComposerMode $true }
    }
    $board.Add_CheckedChanged({ Update-Send; Save-ComposerDraft -IncludeSelection })
    $board.Add_Click($openOnSelection)
    $board.Capsule = $true
    $board.Anchor = 'Left,Right'
    $board.Height = 38
    $script:presence = New-ChatLabel ''
    $presence.Font = Get-ChatFont Heading
    $presenceRow = New-ChatGrid
    [void]$presenceRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    [void]$presenceRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('AutoSize'))
    [void]$presenceRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('AutoSize'))
    [void]$presenceRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',174))
    $presenceRow.Controls.Add($presence,0,0)
    $journalLink = [Windows.Forms.LinkLabel]::new()
    $journalLink.Name = 'JournalLink'
    $journalLink.Text = 'Журнал повідомлень'
    $journalLink.AutoSize = $true
    $journalLink.Anchor = 'Right'
    $journalLink.Add_LinkClicked({ Show-History })
    $presenceRow.Controls.Add($journalLink,1,0)
    $script:deliveryLink = New-Object Windows.Forms.LinkLabel
    $deliveryLink.Text = 'Результати надсилання'
    $deliveryLink.TextAlign = 'MiddleRight'
    $deliveryLink.AutoSize = $true
    $deliveryLink.Anchor = 'Right'
    $deliveryLink.Add_LinkClicked({ Show-DeliveryResults })
    $deliveryLink.Visible = $false
    $presenceRow.Controls.Add($deliveryLink,2,0)
    $verifyLink = New-Object Windows.Forms.LinkLabel
    $verifyLink.Text = "Комп’ютери мережі"
    $verifyLink.Dock = 'Fill'
    $verifyLink.TextAlign = 'MiddleRight'
    $verifyLink.Add_LinkClicked({ Show-PeerTrust })
    $presenceRow.Controls.Add($verifyLink,3,0)
    foreach ($link in $journalLink,$deliveryLink,$verifyLink) {
        $link.Font = Get-ChatFont Label
        $link.LinkBehavior = 'HoverUnderline'
        $link.Padding = [Windows.Forms.Padding]::new(4)
        $link.LinkColor = $chatColors.Accent
        $link.ActiveLinkColor = $chatColors.Ink
        $link.VisitedLinkColor = $chatColors.Accent
    }
    $main.Controls.Add($presenceRow,0,0)
    $script:grid = New-ChatGrid
    $grid.SuspendLayout()
    $grid.BackColor = $chatColors.Surface
    $grid.Padding = [Windows.Forms.Padding]::new(8)
    $main.Controls.Add($grid,0,1)
    foreach ($width in 20,20,0,20,20,0,20) {
        if ($width) { [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent',$width))) }
        else { [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute',20))) }
    }
    foreach ($row in 0,1) { [void]$grid.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent',50))) }
    $script:writeAll = New-Object OfficeChatButton
    $writeAll.Text = 'Усім і на табло'
    Set-ChatButtonStyle $writeAll
    $writeAll.Anchor = 'Left,Right'
    $writeAll.Size = [Drawing.Size]::new(156,38)
    $script:writePeers = New-Object OfficeChatButton
    $writePeers.Text = 'Усім'
    $writePeers.AccessibleDescription = 'Усім агентам без табло'
    Set-ChatButtonStyle $writePeers
    $writePeers.Anchor = 'Right'
    $writePeers.Size = [Drawing.Size]::new(78,38)
    $chooseGroup = {
        param($source,$eventArgs)
        Update-Seats
        if (-not $source.Enabled) { return }
        foreach ($button in $buttons.Values) {
            $button.Checked = $button.Enabled -and ($button -ne $board -or $source -eq $writeAll)
        }
        if (-not $composerExpanded) { Set-ComposerMode $true }
    }
    $writeAll.Add_Click($chooseGroup)
    $writePeers.Add_Click($chooseGroup)
    $board.Anchor = 'None'
    $board.Width = 120
    $grid.Controls.Add($board,0,0)
    $grid.SetColumnSpan($board,2)
    $grid.Add_MouseUp({
        param($layout,$eventArgs)
        if ($eventArgs.Button -eq 'Right') {
            $hit = $layout.GetChildAtPoint($eventArgs.Location)
            if ($hit -is [OfficeChatRecipient] -and $hit -ne $board) { Show-SeatDiagnostics $hit }
        }
    })
    $script:seatFingerprints = @{}
    $script:buttons = @{board=$board}
    foreach ($seat in $seats) {
        $button = New-Object OfficeChatRecipient
        & $styleRecipient $button
        $button.Dock = 'Fill'
        $button.TextAlign = 'MiddleCenter'
        $button.Add_CheckedChanged({ Update-Send; Save-ComposerDraft -IncludeSelection })
        $button.Add_Click($openOnSelection)
        $button.Name = $seat.Name
        $button.Add_MouseUp({ param($source,$eventArgs)
            if ($eventArgs.Button -eq 'Right') { Show-SeatDiagnostics $source }
        })
        $buttons[$seat.Name] = $button
        $grid.Controls.Add($button,$seat.X,$seat.Y)
        if ($seat.Name -eq 'Олег') { $grid.SetRowSpan($button,2) }
    }
    $script:counter = New-ChatLabel ''
    $counter.TextAlign = 'MiddleRight'
    $counter.ForeColor = $chatColors.Muted
    $counter.Font = Get-ChatFont Caption
    $script:draft = New-Object OfficeChatDraft
    $draft.HintColor = $chatColors.Muted
    $draft.Multiline = $true
    $draft.Font = Get-ChatFont Body
    $draft.BorderStyle = 'None'
    $draft.BackColor = $chatColors.Surface
    $draft.ForeColor = $chatColors.Ink
    $draft.AcceptsReturn = $true
    $draft.ScrollBars = 'None'
    $draft.WordWrap = $true
    $draft.Dock = 'Fill'
    $draft.AccessibleName = 'Повідомлення'
    $draft.Add_TextChanged({ Save-ComposerDraft; Update-Send; if ($composerExpanded) { Update-ComposerSize } })
    $draft.Add_KeyDown({
        param($src,$e)
        if ($e.Control -and $e.KeyCode -eq 'Enter') {
            $e.SuppressKeyPress = $true
            if ($send.Enabled) { Submit-Draft }
        }
    })
    $editor = [Windows.Forms.Panel]::new()
    $editor.Dock = 'Fill'
    $editor.Padding = [Windows.Forms.Padding]::new(12,6,8,4)
    $editor.BackColor = $chatColors.Surface
    $editor.Controls.Add($draft)
    foreach ($target in $draft,$editor) {
        $target.AllowDrop = $true
        $target.Add_DragEnter({ param($source,$e)
            if ($e.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop) -and ($e.AllowedEffect -band [Windows.Forms.DragDropEffects]::Copy)) {
                $e.Effect = [Windows.Forms.DragDropEffects]::Copy
            }
        })
        $target.Add_DragDrop({ param($source,$e)
            $paths = $e.Data.GetData([Windows.Forms.DataFormats]::FileDrop)
            if ($paths.Count -eq 1) { Select-DraftAttachment $paths[0] }
            else { $status.Text = 'Оберіть один файл.' }
        })
    }
    $script:pendingAttachment = $null
    $script:draftFileRow = [Windows.Forms.Panel]::new()
    $draftFileRow.Dock = 'Bottom'
    $draftFileRow.Height = 32
    $draftFileRow.Visible = $false
    $draftFileRow.BackColor = $chatColors.Soft
    $script:draftFileName = New-ChatLabel ''
    $draftFileName.AutoEllipsis = $true
    $draftFileName.Padding = [Windows.Forms.Padding]::new(6,0,0,0)
    $draftFileName.Font = Get-ChatFont Label
    $draftFileName.UseMnemonic = $false
    $draftFileRow.Controls.Add($draftFileName)
    $removeFile = [OfficeChatGlyphButton]::new()
    Set-ChatIconButton $removeFile 'Remove' 'Прибрати файл'
    $removeFile.Dock = 'Right'
    $removeFile.Width = 32
    $removeFile.Add_Click({ Set-DraftAttachment $null; [void]$draft.Focus() })
    $draftFileRow.Controls.Add($removeFile)
    $editor.Controls.Add($draftFileRow)
    $attachRail = [Windows.Forms.Panel]::new()
    $attachRail.Dock = 'Right'
    $attachRail.Width = 36
    $editor.Controls.Add($attachRail)
    $attach = [OfficeChatGlyphButton]::new()
    Set-ChatIconButton $attach 'Attach' 'Прикріпити файл'
    $attach.Dock = 'Top'
    $attach.Height = 28
    $attachRail.Controls.Add($attach)
    $attach.Add_Click({
        $picker = [Windows.Forms.OpenFileDialog]::new()
        try {
            $picker.Title = 'Прикріпити файл'
            if ($picker.ShowDialog($form) -eq 'OK') { Select-DraftAttachment $picker.FileName }
        } finally { $picker.Dispose() }
    })
    $emojiRail = [Windows.Forms.Panel]::new()
    $emojiRail.Dock = 'Right'
    $emojiRail.Width = 40
    $emojiRail.Padding = [Windows.Forms.Padding]::new(4,0,0,0)
    $editor.Controls.Add($emojiRail)
    $script:emojiButton = [OfficeChatGlyphButton]::new()
    Set-ChatIconButton $emojiButton 'Emoji' 'Емодзі'
    $emojiButton.Dock = 'Top'
    $emojiButton.Height = 28
    $emojiRail.Controls.Add($emojiButton)
    $emojiPicker = [OfficeChatEmojiPicker]::new($draft)
    if (-not [Windows.Forms.SystemInformation]::HighContrast) {
        $emojiPicker.Renderer = [OfficeChatMenuRenderer]::new($chatColors.Soft,$chatColors.Line)
        $emojiPicker.BackColor = $chatColors.Surface
        $emojiPicker.ForeColor = $chatColors.Ink
    }
    foreach ($choice in @(
        @('🙂','Усмішка'), @('👍','Подобається'), @('✅','Готово'),
        @('👋','Привіт'), @('❤️','Серце'), @('🎉','Святкування')
    )) { $emojiPicker.AddEmoji($choice[0],$choice[1]) }
    $emojiButton.Tag = $emojiPicker
    $emojiButton.Add_Click({ param($button,$e) $button.Tag.OpenPicker($button) })
    $emojiButton.Add_Disposed({ param($button,$e) $button.Tag.Dispose() })
    $fieldLine = [Windows.Forms.Panel]::new()
    $fieldLine.BackColor = $chatColors.Line
    $fieldLine.Height = 1
    $fieldLine.Dock = 'Bottom'
    $editor.Controls.Add($fieldLine)
    $draft.Add_GotFocus({
        $line = $draft.Parent.Controls['FieldIndicator']
        $line.BackColor = $chatColors.Accent
        $line.Height = [int](2 * $form.CurrentAutoScaleDimensions.Width / 96)
    })
    $draft.Add_LostFocus({
        $line = $draft.Parent.Controls['FieldIndicator']
        $line.BackColor = $chatColors.Line
        $line.Height = [int]($form.CurrentAutoScaleDimensions.Width / 96)
    })
    $fieldLine.Name = 'FieldIndicator'
    $main.Controls.Add($editor,0,2)
    $draft.Add_SizeChanged({
        if ($composerExpanded -and $draft.IsHandleCreated -and $draft.Width -ne $script:lastDraftWidth) {
            $script:lastDraftWidth = $draft.Width
            # The native edit recalculates its wrapped lines after the size notification.
            [void]$draft.BeginInvoke([Action]{ if ($composerExpanded -and -not $draft.IsDisposed) { Update-ComposerSize } })
        }
    })
    $footer = New-ChatGrid
    [void]$footer.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent',100)))
    [void]$footer.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute',84)))
    [void]$footer.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute',144)))
    [void]$footer.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent',100)))
    [void]$footer.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute',140)))
    $footer.Controls.Add($writePeers,0,0)
    $footer.Controls.Add($writeAll,1,0)
    $main.Controls.Add($footer,0,3)
    $script:status = New-ChatLabel ''
    $status.ForeColor = $chatColors.Muted
    $status.Font = Get-ChatFont Caption
    $statusPanel = [Windows.Forms.Panel]::new()
    $statusPanel.Dock = 'Fill'
    $statusPanel.Controls.Add($status)
    $counter.Dock = 'Right'
    $counter.Width = 92
    $statusPanel.Controls.Add($counter)
    $footer.Controls.Add($statusPanel,2,0)
    $script:send = New-Object OfficeChatButton
    $send.Text = 'Надіслати'
    Set-ChatButtonStyle $send -Primary
    $send.Dock = 'Fill'
    $send.Add_Click({ Submit-Draft })
    $actions = New-Object Windows.Forms.Panel
    $actions.Dock = 'Fill'
    $actions.Margin = $send.Margin
    $footer.Controls.Add($actions,($footer.ColumnStyles.Count - 1),0)
    $actions.Controls.Add($send)
    $script:deliveryResults = [Windows.Forms.FlowLayoutPanel]::new()
    $deliveryResults.AccessibleName = 'Результати надсилання'
    $deliveryResults.AccessibleRole = 'Grouping'
    $deliveryResults.Dock = 'Fill'
    $deliveryResults.Margin = [Windows.Forms.Padding]::new(6,1,6,1)
    $main.Controls.Add($deliveryResults,0,4)
    $form.Add_FormClosing({ param($src,$e)
        if ($e.CloseReason -eq 'UserClosing') { $e.Cancel = $true; $src.Hide() }
    })
    Add-ChatWindowCaption $form
    $script:composerReady = $true
    $grid.ResumeLayout($false)
    $main.ResumeLayout($false)
    $form.ResumeLayout($true)
    Set-ComposerMode $false
    Update-Seats
    Restore-ComposerSnapshot
}

function Reset-ChatCopyFeedback($button) {
    $button.Tag.Timer.Stop()
    $button.Glyph = 'Copy'
    $button.Hint = $button.Tag.CopyHint
    $button.AccessibleDescription = $button.Hint
}

function New-ChatCopyAction([Windows.Forms.TextBox]$source) {
    $button = [OfficeChatGlyphButton]::new()
    Set-ChatIconButton $button 'Copy' 'Копіювати'
    $button.Name = 'CopyMessage'
    $button.Dock = 'Right'
    $button.Width = 36
    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 1200
    $timer.Tag = $button
    $button.Tag = @{
        Source = $source
        CopyHint = 'Копіювати виділений текст. Якщо нічого не виділено, копіювати все повідомлення.'
        Timer = $timer
    }
    Reset-ChatCopyFeedback $button
    $timer.Add_Tick({ param($clock,$e) Reset-ChatCopyFeedback $clock.Tag })
    $button.Add_Disposed({ param($sender,$e) $sender.Tag.Timer.Dispose() })
    $button.Add_Click({ param($sender,$e)
        Reset-ChatCopyFeedback $sender
        $body = $sender.Tag.Source
        $text = if ($body.SelectionLength) { $body.SelectedText }
                elseif ($sender.Tag.ContainsKey('FullText')) { $sender.Tag.FullText }
                else { $body.Text }
        try { Copy-ChatText $text }
        catch {
            $sender.Hint = 'Буфер обміну зайнятий. Натисніть, щоб повторити. ' + $sender.Tag.CopyHint
            $sender.AccessibleDescription = $sender.Hint
            return
        }
        $sender.Glyph = 'Done'
        $sender.Hint = 'Скопійовано. ' + $sender.Tag.CopyHint
        $sender.AccessibleDescription = $sender.Hint
        $sender.Tag.Timer.Start()
    })
    $button
}

# Both peer text and received file captions store desktop flags in text. Match the
# WPF display order: an optional reaction header, followed by leading flags.
function Test-ChatAnonymousText($text) {
    $text -is [string] -and $text -cmatch '\A(?:\u2063⟦r-?:[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}:[^⟧]{1,16}⟧\u2063)?(?:\u2063⟦[au]⟧\u2063)*\u2063⟦a⟧\u2063'
}

function Test-ToastReplySender($message) {
    if ($message.text -isnot [string] -or (Test-ChatAnonymousText $message.text)) { return $false }
    if ($message.sender_id -isnot [string] -or $message.sender_id -cnotmatch '\A[0-9A-F]{8}\z' -or
        -not (Test-PeerFingerprint $message.sender_fingerprint)) { return $false }
    $snapshot = Get-TrustRoster
    if ($snapshot.self_id -cnotmatch '\A[0-9A-F]{8}\z' -or -not (Test-PeerFingerprint $snapshot.self_fingerprint) -or
        $snapshot.self_id -ceq $message.sender_id -or $snapshot.self_fingerprint -ceq $message.sender_fingerprint) { return $false }
    $matches = @($snapshot.agents | Where-Object { $_.id -ceq $message.sender_id })
    if ($matches.Count -ne 1) { return $false }
    $peer = $matches[0]
    return $peer.fingerprint -ceq $message.sender_fingerprint -and $peer.trusted -is [bool] -and $peer.trusted -and
        $peer.online -is [bool] -and (Test-BindingMatches $peer) -and -not (Test-CandidateConflict $snapshot $peer)
}

function Set-ToastHeight($window,[int]$height) {
    # Resize first: changing both bounds at once can leave native children at their old screen positions.
    $bottom = $window.Bottom
    $window.Height = $height
    $window.Top = $bottom - $window.Height
}

function Add-ToastReply($toast,$message,$left,$top,$width,$height) {
    $reply = [Windows.Forms.LinkLabel]::new()
    $reply.Name = 'ReplyLink'
    $reply.Text = 'ВІДПОВІСТИ'
    $reply.Font = Get-ChatFont Label
    $reply.LinkColor = $chatColors.Accent
    $reply.ActiveLinkColor = $chatColors.Accent
    $reply.LinkBehavior = 'HoverUnderline'
    $reply.TextAlign = 'MiddleRight'
    $linkWidth = [Math]::Min($width,[Windows.Forms.TextRenderer]::MeasureText($reply.Text,$reply.Font).Width + 4)
    $reply.SetBounds(($left + $width - $linkWidth),$top,$linkWidth,$height)
    $toast.Controls.Add($reply)

    $sendReply = [OfficeChatGlyphButton]::new()
    Set-ChatIconButton $sendReply 'Send' 'Надіслати'
    $sendReply.Name = 'ReplySend'
    $sendReply.Visible = $false
    $toast.Controls.Add($sendReply)
    $sendReply.Tag = $message

    $editor = [OfficeChatDraft]::new()
    $editor.Name = 'ReplyDraft'
    $editor.AccessibleName = 'Текст відповіді'
    $editor.BorderStyle = 'None'
    $editor.Font = $toast.Font
    $editor.ForeColor = $chatColors.Ink
    $editor.BackColor = $toast.BackColor
    $editor.HintColor = $chatColors.Muted
    $editor.Visible = $false
    $editor.Left = $left
    $toast.Controls.Add($editor)
    $feedback = [Windows.Forms.Label]::new()
    $feedback.Name = 'ReplyError'
    $feedback.AccessibleRole = 'Alert'
    $feedback.AutoSize = $true
    $feedback.MaximumSize = [Drawing.Size]::new($width,0)
    $feedback.Left = $left
    $feedback.Visible = $false
    $toast.Controls.Add($feedback)
    $editor.Add_TextChanged({ param($field,$e)
        $field.Parent.Controls['ReplySend'].Enabled = -not [string]::IsNullOrWhiteSpace($field.Text)
        $feedback = $field.Parent.Controls['ReplyError']
        if ($feedback.Visible) {
            $window = $field.FindForm()
            $normalHeight = [int]$feedback.Tag
            $feedback.Visible = $false
            $feedback.Text = ''
            Set-ToastHeight $window $normalHeight
        }
    })
    $sendReply.Enabled = $false
    $reply.Add_LinkClicked({ param($link,$e)
        $window = $link.FindForm()
        if ($window.Composing) { return }
        $window.BeginReply()
        $graphics = $window.CreateGraphics()
        try { $extra = [int][Math]::Round(32 * $graphics.DpiY / 96) } finally { $graphics.Dispose() }
        $field = $window.Controls['ReplyDraft']
        $action = $window.Controls['ReplySend']
        $feedback = $window.Controls['ReplyError']
        $side = [Math]::Max($link.Height,$extra)
        $center = $link.Top + [int](($link.Height + $extra) / 2)
        $action.SetBounds(($link.Right - $side),($center - [int]($side / 2)),$side,$side)
        $field.SetBounds($field.Left,($center - [int]($field.PreferredHeight / 2)),($action.Left - $field.Left),$field.PreferredHeight)
        Set-ToastHeight $window ($window.Height + $extra)
        $feedback.Top = $link.Bottom + $extra
        $feedback.Tag = $window.Height
        $link.Visible = $false
        $field.Visible = $action.Visible = $true
        $window.AcceptButton = $action
        [void]$field.Focus()
    })
    $sendReply.Add_Click({ param($action,$e)
        $window = $action.FindForm()
        $field = $window.Controls['ReplyDraft']
        try {
            $shown = $action.Tag
            $source = Read-ChatJson (Join-Path $MailboxRoot "seen/$($shown.id).json")
            if ($source.id -cne $shown.id -or $source.sender_id -cne $shown.sender_id -or
                $source.sender_fingerprint -cne $shown.sender_fingerprint -or (Test-ChatAnonymousText $shown.text) -or
                !(Test-ToastReplySender $source)) { throw 'Перевірте довіру до відправника.' }
            [void](Write-ChatOutgoingEnvelope -RecipientIds @($action.Tag.sender_id) -Text $field.Text)
        } catch {
            $feedback = $window.Controls['ReplyError']
            $feedback.Text = $_.Exception.Message
            $feedback.Visible = $true
            $newHeight = [Math]::Max([int]$feedback.Tag,($feedback.Bottom + $feedback.Left))
            Set-ToastHeight $window $newHeight
            [void]$field.Focus()
            return
        }
        $window.Close()
    })
}

function Update-ReceivedFile($row) {
    $message = $row.Tag.Message
    $path = if ($message.attachment) {
        Get-ChatAttachmentPath $MailboxRoot $message.id $message.attachment -Received
    }
    $label = $row.Controls['FileName']
    $available = $path -and [IO.File]::Exists($path)
    $label.Text = if ($available) { $message.attachment.name } else { "Файл недоступний — $($message.attachment.name)" }
    $label.Cursor = if ($available) { [Windows.Forms.Cursors]::Hand } else { [Windows.Forms.Cursors]::Default }
    $row.Controls['CopyFile'].Enabled = [bool]$available
    if ($available) { return $path }
}

function Get-ReceivedFileDrop($row) {
    $path = Update-ReceivedFile $row
    if (-not $path) { return }
    $data = [Windows.Forms.DataObject]::new()
    $data.SetData([Windows.Forms.DataFormats]::FileDrop,$false,[string[]]@($path))
    return $data
}

function Open-ReceivedFile([string]$path) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $path
    $info.UseShellExecute = $true
    $info.Verb = 'open'
    $app = [Diagnostics.Process]::Start($info)
    if ($app) { $app.Dispose() }
}

function New-ReceivedFileRow {
    $row = [Windows.Forms.Panel]::new()
    $row.Name = 'ReceivedFile'
    $row.BackColor = $chatColors.Soft
    $row.Tag = @{Message=$null;DragBounds=$null;Dragging=$false}
    $label = New-ChatLabel ''
    $label.Name = 'FileName'
    $label.UseMnemonic = $false
    $label.AutoEllipsis = $true
    $label.Font = Get-ChatFont Label
    $label.Padding = [Windows.Forms.Padding]::new(6,0,0,0)
    $label.AccessibleDescription = 'Натисніть, щоб відкрити. Утримуйте та перетягніть, щоб скопіювати.'
    $tip = [Windows.Forms.ToolTip]::new()
    $tip.SetToolTip($label,$label.AccessibleDescription)
    $row.Add_Disposed({ $tip.Dispose() }.GetNewClosure())
    $row.Controls.Add($label)
    $copy = [OfficeChatGlyphButton]::new()
    Set-ChatIconButton $copy 'Copy' 'Копіювати файл'
    $copy.Name = 'CopyFile'
    $copy.Dock = 'Right'
    $copy.Width = 32
    $row.Controls.Add($copy)
    $copy.Add_Click({ param($button,$e)
        $data = Get-ReceivedFileDrop $button.Parent
        if ($data) {
            try {
                [Windows.Forms.Clipboard]::SetDataObject($data,$true)
                $button.Hint = 'Файл скопійовано'
                $button.Glyph = 'Done'
            } catch { Show-ChatNotice 'Не вдалося скопіювати файл. Спробуйте ще раз.' $button.FindForm() }
        }
    })
    $label.Add_MouseEnter({ param($source,$e) [void](Update-ReceivedFile $source.Parent) })
    $label.Add_MouseDown({ param($source,$e)
        if ($e.Button -ne 'Left') { return }
        $size = [Windows.Forms.SystemInformation]::DragSize
        $source.Parent.Tag.DragBounds = [Drawing.Rectangle]::new(
            ($e.X - [int]($size.Width / 2)),($e.Y - [int]($size.Height / 2)),$size.Width,$size.Height)
    })
    $label.Add_MouseUp({ param($source,$e)
        if ($e.Button -ne 'Left') { return }
        $row = $source.Parent
        $bounds = $row.Tag.DragBounds
        $row.Tag.DragBounds = $null
        if (-not $bounds -or -not $bounds.Contains($e.Location) -or -not $source.ClientRectangle.Contains($e.Location)) { return }
        $path = Update-ReceivedFile $row
        if ($path) {
            try { Open-ReceivedFile $path }
            catch { Show-ChatNotice 'Windows не вдалося відкрити файл. Перевірте програму для цього типу файлів.' $source.FindForm() }
        }
    })
    $label.Add_MouseMove({ param($source,$e)
        $row = $source.Parent
        if ($e.Button -ne 'Left' -or -not $row.Tag.DragBounds -or $row.Tag.DragBounds.Contains($e.Location)) { return }
        $row.Tag.DragBounds = $null
        $data = Get-ReceivedFileDrop $row
        if ($data) {
            $row.Tag.Dragging = $true
            try { [void]$source.DoDragDrop($data,[Windows.Forms.DragDropEffects]::Copy) }
            finally { $row.Tag.Dragging = $false }
        }
    })
    return $row
}

function Show-Incoming($message) {
    $toast = New-Object OfficeChatToast
    $toast.Font = Get-ChatFont Body
    $senderName = ([string]$message.sender_name -replace '\s+',' ').Trim()
    $toast.Text = $senderName
    $toast.BackColor = $chatColors.Surface
    $toast.ForeColor = $chatColors.Ink
    $toast.AccessibleName = 'Вхідне повідомлення'
    $toast.FormBorderStyle = 'None'
    $toast.ControlBox = $false
    $toast.ShowInTaskbar = $false
    $toast.TopMost = $true
    $toast.StartPosition = 'Manual'
    $area = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position).WorkingArea
    $toast.Location = $area.Location
    $lineHeight = $toast.Font.Height
    $graphics = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
    try { $scale = $graphics.DpiX / 96.0 } finally { $graphics.Dispose() }
    $pad = [int](6 * $scale)
    $left = [int](12 * $scale)
    $actionSize = [Math]::Max($lineHeight + 2,[int](22 * $scale))
    $fullText = [regex]::Replace([string]$message.text,'\r\n|\r|\n',[Environment]::NewLine)
    $nameFont = Get-ChatFont Label

    $width = [Math]::Min([int](320 * $scale),$area.Width - 24)
    $bodyWidth = $width - 2 * $left
    $toast.Width = $width
    $toast.Tag = [string]$message.id
    $openMessage = {
        param($control,$e)
        $notification = $control.FindForm()
        Show-History -MessageId $notification.Tag
        if ($historyCurrentId -eq $notification.Tag) {
            $notification.Close()
        }
    }
    $body = New-Object OfficeChatNotificationText
    $body.Name = 'MessageBody'
    $body.AccessibleName = 'Текст повідомлення'
    $body.Multiline = $true
    $body.ReadOnly = $true
    $body.TabStop = $false
    $body.HideSelection = $false
    $body.BorderStyle = 'None'
    $body.BackColor = $toast.BackColor
    $body.ScrollBars = 'None'
    $body.WordWrap = $true
    $body.Top = $pad + $actionSize + 2
    $body.Left = $left
    $body.Width = $bodyWidth
    $body.Text = $fullText
    $toast.Controls.Add($body)
    # Measure the actual wrapped lines of the native EDIT at its final width.
    [void]$body.Handle
    $rowHeight = [Math]::Max($lineHeight,$body.PreferredHeight)
    $maxHeight = [Math]::Min($area.Height - 24,[Math]::Max(100,[int]($area.Height / 3)))
    $canReply = Test-ToastReplySender $message
    $replyHeight = if ($canReply) { $actionSize + 4 } else { 0 }
    $fileHeight = if ($message.attachment) { [Math]::Max($actionSize,[int](32 * $scale)) + $pad } else { 0 }
    $maxLines = [Math]::Max(2,[Math]::Min(8,[Math]::Floor(($maxHeight - $body.Top - $pad - $replyHeight - $fileHeight) / $rowHeight)))
    $shortened = $body.GetFirstCharIndexFromLine($maxLines) -ge 0
    if ($shortened) {
        # Reserve one line for the journal link and room for the ellipsis.
        $limit = $body.GetFirstCharIndexFromLine([Math]::Max(1,$maxLines - 2))
        $body.Text = [OfficeChatToast]::PreviewPrefix($fullText,$limit)
    }
    $lines = 1
    while ($lines -lt $maxLines -and $body.GetFirstCharIndexFromLine($lines) -ge 0) { $lines++ }
    $body.Height = $lines * $rowHeight + 2
    $body.Add_MouseUp({ $script:hideAt = [datetime]::UtcNow.AddSeconds(8) })
    Add-ChatWindowCaption $toast -TitleInContent
    $header = $toast.CaptionStrip
    $header.Dock = 'None'
    $header.SetBounds($left,$pad,$bodyWidth,$actionSize)
    $header.Controls['WindowClose'].Width = $actionSize
    $copy = New-ChatCopyAction $body
    $copy.Tag.FullText = $fullText
    $copy.Width = $actionSize
    $copy.Enabled = $body.TextLength -gt 0
    $copy.Visible = $copy.Enabled
    $copy.Add_Click({ $script:hideAt = [datetime]::UtcNow.AddSeconds(8) })
    $header.Controls.Add($copy)
    $copy.BringToFront()
    $heading = [Windows.Forms.LinkLabel]::new()
    $heading.Name = 'SenderName'
    $heading.AccessibleName = "$senderName — Відкрити в журналі"
    $heading.UseMnemonic = $false
    $heading.AutoEllipsis = $true
    $heading.SetBounds(0,0,($bodyWidth - 2 * $actionSize),$actionSize)
    $heading.TextAlign = 'MiddleLeft'
    $heading.Text = $senderName
    $heading.Font = $nameFont
    $heading.LinkBehavior = 'HoverUnderline'
    $heading.LinkColor = $chatColors.Ink
    $heading.ActiveLinkColor = $chatColors.Accent
    $heading.Add_LinkClicked($openMessage)
    $header.Controls.Add($heading)
    $heading.BringToFront()
    $bottom = if ($message.attachment -and -not $fullText) { $header.Bottom } else { $body.Bottom }
    if ($message.attachment -and -not $fullText) { $body.Visible = $false }
    if ($shortened) {
        $link = [Windows.Forms.LinkLabel]::new()
        $link.Name = 'OpenJournalMessage'
        $link.Text = 'Відкрити в журналі'
        $link.AutoSize = $true
        $link.LinkColor = $chatColors.Accent
        $link.Location = [Drawing.Point]::new($left,$bottom + 2)
        $link.Add_LinkClicked($openMessage)
        $toast.Controls.Add($link)
        $bottom = $link.Bottom
    }
    if ($message.attachment) {
        $fileRow = New-ReceivedFileRow
        $fileRow.Tag.Message = $message
        $fileRow.SetBounds($left,($bottom + $pad),$bodyWidth,($fileHeight - $pad))
        $fileRow.Controls['CopyFile'].Width = $fileRow.Height
        $toast.Controls.Add($fileRow)
        [void](Update-ReceivedFile $fileRow)
        $bottom = $fileRow.Bottom
    }
    if ($canReply) {
        Add-ToastReply $toast $message $left ($bottom + 4) $bodyWidth $actionSize
        $bottom += $replyHeight
    }
    $toast.Height = $pad + $bottom
    Place-ChatWindow $toast $area
    $toast.Show()
    Place-ChatWindow $toast $area
    $toast
}

function Receive-Incoming {
    if ($script:popup -and $script:popup.IsDisposed) { $script:popup = $null }
    if ($script:popup) {
        if ($script:popup.Composing) { return }
        $body = $script:popup.Controls['MessageBody']
        $fileRow = $script:popup.Controls['ReceivedFile']
        if ($fileRow -and ($fileRow.Tag.Dragging -or $fileRow.ClientRectangle.Contains($fileRow.PointToClient([Windows.Forms.Cursor]::Position)))) {
            $script:hideAt = [datetime]::UtcNow.AddSeconds(8)
            return
        }
        if ($script:popup.MovingOrSizing -or $body.Capture -or ($body.SelectionLength -gt 0 -and $script:popup.Bounds.Contains([Windows.Forms.Cursor]::Position))) {
            $script:hideAt = [datetime]::UtcNow.AddSeconds(8)
            return
        }
        if ([datetime]::UtcNow -lt $script:hideAt) { return }
        $script:popup.Dispose()
        $script:popup = $null
    }
    foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $MailboxRoot 'inbox') -Filter '*.json' -File | Sort-Object LastWriteTimeUtc,Name)) {
        try {
            $message = Read-ChatJson $file.FullName
            $uuid = [guid]::Empty
            if (-not [guid]::TryParseExact($file.BaseName,'D',[ref]$uuid) -or $file.BaseName -ne $message.id -or
                -not $message.sender_id -or -not $message.sender_name -or $message.text -isnot [string]) { continue }
            $seen = Join-Path $MailboxRoot "seen\$($file.Name)"
            if ([IO.File]::Exists($seen)) { continue }
            $script:popup = Show-Incoming $message
            $script:hideAt = [datetime]::UtcNow.AddSeconds(8)
            if (-not [IO.File]::Exists((Join-Path $MailboxRoot "read/$($file.Name)"))) {
                [void][IO.Directory]::CreateDirectory((Join-Path $MailboxRoot 'unread'))
                [IO.File]::WriteAllText((Join-Path $MailboxRoot "unread/$($file.Name)"),'')
            }
            [IO.File]::Move($file.FullName,$seen)
            if ($historyWindow -and -not $historyWindow.IsDisposed) {
                Update-Journal
            }
            return
        } catch { if ($script:popup) { return } }
    }
}

function Get-UnreadJournalIds {
    $ids = @{}
    $readDir = [IO.Path]::Combine($MailboxRoot,'read')
    foreach ($folder in 'unread','inbox') {
        foreach ($f in (Get-ChildItem (Join-Path $MailboxRoot $folder) -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
            if ($f.BaseName -notmatch $chatUuid -or [IO.File]::Exists([IO.Path]::Combine($readDir,$f.Name))) { continue }
            if ($folder -eq 'inbox') {
                try { $m = Read-ChatJson $f.FullName } catch { continue }
                if ($m.id -ne $f.BaseName -or !$m.sender_id -or !$m.sender_name -or $m.text -isnot [string]) { continue }
                if (Test-ChatBoardNotice $m) { continue }
            }
            $ids[$f.BaseName] = $true
        }
    }
    return $ids
}

function Update-JournalTray {
    if (!$tray) { return }
    $count = (Get-UnreadJournalIds).Count
    $tray.Icon = if ($count) { $unreadIcon } else { $chatIcon }
    $tray.Text = if ($count) { "Офісний чат · Непрочитані ($count)" } else { 'Офісний чат' }
    $menu.Items['Journal'].Text = if ($count) { "Журнал повідомлень ($count)" } else { 'Журнал повідомлень' }
}

function Get-JournalFiles {
    foreach ($folder in 'inbox','seen','recovered','outbox','failed','deliveries') {
        Get-ChildItem (Join-Path $MailboxRoot $folder) -Filter '*.json' -File -ErrorAction SilentlyContinue
    }
}

function Get-JournalMessages($files,$cache,$roster = (Get-TrustRoster)) {
    $entries = Get-JournalEntries $files $cache
    Resolve-JournalEntries $entries $roster
}

# Existing files only. Match Read-ChatObject's strict decoding, limits and sharing.
# Check every component afresh, without invoking the PS provider per ancestor.
function Read-JournalObject([string]$Path,[int]$MaximumBytes) {
    $full = [IO.Path]::GetFullPath($Path)
    $item = $full
    while ($item) {
        if ([IO.File]::GetAttributes($item) -band [IO.FileAttributes]::ReparsePoint) { throw 'Reparse path rejected' }
        $item = [IO.Path]::GetDirectoryName($item)
    }
    $stream = [IO.File]::Open($full,'Open','Read',[IO.FileShare]'Read,Delete')
    try {
        $length = $stream.Length
        if ($length -gt $MaximumBytes) { throw 'Mailbox record too large' }
        $bytes = [IO.BinaryReader]::new($stream).ReadBytes([int]$length)
    } finally { $stream.Dispose() }
    ConvertFrom-Json -InputObject ($chatUtf8.GetString($bytes).TrimStart([char]0xfeff)) -ErrorAction Stop
}

function Get-JournalEntries($files,$cache,$batch) {
    $entries = @{}
    $drafts = @{}
    foreach ($file in $files) {
        $folder = $file.Directory.Name
        $cached = $null
        if ($null -ne $cache) {
            $version = "$($file.Length)/$($file.LastWriteTimeUtc.Ticks)"
            $cached = $cache[$file.FullName]
        }
        if ($cached -and $cached.Version -eq $version) { $m = $cached.Message } else {
            try {
                if ($null -ne $batch -and $folder -eq 'deliveries') {
                    $m = Read-JournalObject $file.FullName 2MB
                    if ($m.id -ceq $file.BaseName) { $batch.records[$m.id] = $m }
                } else { $m = Read-ChatJson $file.FullName }
            } catch {
                if ($null -ne $batch) { $batch.failed[$file.BaseName]=$true }
                continue
            }
            if ($null -ne $cache) { $cache[$file.FullName] = @{Version=$version;Message=$m} }
        }
        if ($file.BaseName -notmatch $chatUuid -or $file.BaseName -ne $m.id) { continue }
        if ($folder -in 'inbox','seen') {
            if (!$m.sender_name -or $m.text -isnot [string]) { continue }
            $peerId = if ($m.sender_id) { [string]$m.sender_id } else { [string]$m.sender_name }
            $m.PSObject.Properties.Add([Management.Automation.PSNoteProperty]::new('peers',@($peerId)))
            $m.PSObject.Properties.Add([Management.Automation.PSNoteProperty]::new('received',$file.LastWriteTime))
            $entries[$m.id] = $m
            continue
        }
        $key = "sent-$($m.id)"
        if ($folder -ne 'deliveries') { $drafts[$key] = $m }
        $targets = if ($folder -eq 'deliveries') { $m.targets } else {
            foreach ($recipient in $m.recipient_ids) {
                [pscustomobject]@{id=$recipient;state=$(if ($folder -in 'failed','recovered') { 'uncertain' } else { 'pending' })}
            }
        }
        if (!$targets) { continue }
        $names = @(foreach ($t in $targets) { if ($t.name) { $t.name } elseif ($t.id -eq 'board') { 'Табло' } else { $t.id } })
        $draft = $drafts[$key]
        $body = if ($m.text -is [string]) { $m.text } elseif ($draft) { $draft.text } else { '' }
        $attachmentName = if ($m.attachment_name) { $m.attachment_name } else { $draft.attachment.name }
        $when = $file.LastWriteTime
        if ($m.queued) {
            try { $when = [DateTimeOffset]::FromUnixTimeSeconds($m.queued).LocalDateTime } catch { }
        }
        $entries[$key] = [pscustomobject]@{id=$key;sender_name="Кому: $($names -join ', ')";text=[string]$body
            received=$when;peers=@(foreach ($target in $targets) { $target.id });targetNames=$names;targets=@($targets);status=@();attachment_name=$attachmentName
            missingText=($m.text -isnot [string] -and !$draft)}
    }
    return $entries
}

function Resolve-JournalEntries($entries,$roster) {
    $labels = @{pending='очікує';delivered='доставлено';failed='не доставлено';uncertain='доставку не підтверджено'}
    $ordered = @($entries.Values | Sort-Object received,id)
    $names = @{board='Табло'}
    foreach ($m in $ordered) {
        if ($m.sender_id -and $m.sender_name -ne $m.sender_id) { $names[$m.sender_id] = $m.sender_name }
        foreach ($t in $m.targets) { if ($t.id -and $t.name -and $t.name -ne $t.id) { $names[$t.id] = $t.name } }
    }
    foreach ($peer in $roster.agents) {
        if ($peer.id -and $peer.name -and $peer.name -ne $peer.id -and $peer.id -ne 'board') { $names[$peer.id] = $peer.name }
    }
    $aliases = @{}
    foreach ($seat in $seats) {
        foreach ($alias in (@($seat.Name) + $seat.Aliases)) { $aliases[$alias] = $seat.Name }
    }
    $byName = @{}
    foreach ($id in @($names.Keys)) {
        $name = $names[$id]
        if ($aliases.ContainsKey($name)) { $name = $names[$id] = $aliases[$name] }
        $byName[$name] = if ($byName.ContainsKey($name)) { '' } else { $id }
    }
    foreach ($m in $ordered) {
        if ($m.id.StartsWith('sent-')) {
            $m.targetNames = @(foreach ($id in $m.peers) { if ($names[$id]) { $names[$id] } else { $id } })
            $m.sender_name = "Кому: $($m.targetNames -join ', ')"
            $m.status = @(for ($i=0; $i -lt $m.targets.Count; $i++) {
                "$($m.targetNames[$i]) — $($labels[[string]$m.targets[$i].state])"
            })
        } else {
            $id = $m.sender_id
            $name = $m.sender_name
            if ($aliases.ContainsKey($name)) { $name = $aliases[$name] }
            if (!$id) { $id = if ($byName[$name]) { $byName[$name] } else { $name } }
            $m.peers = @($id)
            $labelsForPeer = @(if ($names[$id]) { $names[$id] } else { $name })
            $m.PSObject.Properties.Add([Management.Automation.PSNoteProperty]::new('targetNames',$labelsForPeer))
        }
        $m
    }
}

function Set-JournalCurrent($card) {
    if (!$card -or $script:loadingJournal -or !$historyFeed.ClientRectangle.IntersectsWith($card.Bounds)) { return }
    $previous = if ($historyCurrentId) { $historyFeed.Controls[$historyCurrentId] }
    $script:historyCurrentId = $card.Name
    if ($previous -and $previous -ne $card) { $previous.Invalidate() }
    $card.Invalidate()
    if (!$journalUnreadIds.ContainsKey($card.Name)) { return }
    try {
        [void][IO.Directory]::CreateDirectory((Join-Path $MailboxRoot 'read'))
        [IO.File]::WriteAllText((Join-Path $MailboxRoot "read/$($card.Name).json"),'')
        $ticket = Join-Path $MailboxRoot "unread/$($card.Name).json"
        if ([IO.File]::Exists($ticket)) { [IO.File]::Delete($ticket) }
    } catch [IO.IOException] { return }
    $journalUnreadIds.Remove($card.Name)
    $card.Controls['Sender'].Text = $card.Tag.sender_name
    Update-JournalNavigation
    Update-JournalTray
}

function Update-JournalNavigation {
    $historyOlder.Enabled = $historyStart -gt 0
    $historyNewer.Enabled = $historyStart + $historyPageSize -lt $historyMessages.Count
    $remaining = 0
    foreach ($m in $historyMessages) { if ($journalUnreadIds.ContainsKey($m.id)) { $remaining++ } }
    $historyUnread.Enabled = $remaining -gt 0
    $historyUnread.Text = if ($remaining) { "Непрочитані ($remaining)" } else { 'Непрочитані' }
}

function New-JournalCard($message) {
    $card = [Windows.Forms.Panel]::new()
    $card.Name = $message.id
    $card.BackColor = $chatColors.Surface
    $card.Tag = $message
    $card.Add_Paint({ param($source,$paint)
        if ($source.Name -ne $historyCurrentId) { return }
        $brush = [Drawing.SolidBrush]::new($chatColors.Accent)
        try { $paint.Graphics.FillRectangle($brush,0,0,3,$source.Height) } finally { $brush.Dispose() }
    })
    $heading = New-ChatLabel ''
    $heading.Name = 'Sender'
    $heading.Font = Get-ChatFont Label
    $stamp = New-ChatLabel ''
    $stamp.Name = 'Timestamp'
    $stamp.Font = Get-ChatFont Caption
    $stamp.ForeColor = $chatColors.Muted
    $body = [OfficeChatJournalText]::new()
    $body.Name = 'MessageBody'
    $body.AccessibleName = 'Текст повідомлення'
    $body.Multiline = $body.ReadOnly = $body.WordWrap = $true
    $body.HideSelection = $false
    $body.BorderStyle = 'None'
    $body.Font = Get-ChatFont Body
    $body.ForeColor = $chatColors.Ink
    $body.BackColor = $card.BackColor
    $copy = New-ChatCopyAction $body
    foreach ($control in $heading,$stamp,$body,$copy) {
        $control.Dock = 'None'
        $card.Controls.Add($control)
    }
    if ($message.attachment) {
        $file = New-ReceivedFileRow
        $file.Tag.Message = $message
        $fileLabel = $file.Controls['FileName']
        $fileLabel.TabStop = $true
        $fileLabel.Add_KeyDown({ param($source,$key)
            if ($key.KeyCode -ne 'Enter') { return }
            $key.SuppressKeyPress = $true
            $path = Update-ReceivedFile $source.Parent
            if ($path) {
                try { Open-ReceivedFile $path }
                catch { Show-ChatNotice 'Не вдалося відкрити файл.' $source.FindForm() }
            }
        })
        [void](Update-ReceivedFile $file)
        $card.Controls.Add($file)
    }
    if ($message.id.StartsWith('sent-')) {
        $status = New-ChatLabel ''
        $status.Name = 'TargetStatus'
        $status.Dock = 'None'
        $status.ForeColor = $chatColors.Muted
        $status.Font = Get-ChatFont Caption
        $card.Controls.Add($status)
    }
    $activate = { param($control,$e)
        while ($control -and $control.Parent -ne $historyFeed) { $control = $control.Parent }
        Set-JournalCurrent $control
    }
    $card.Add_MouseDown($activate)
    foreach ($control in $card.Controls) {
        $control.Add_MouseDown($activate)
        $control.Add_KeyDown({ param($source,$key)
            if ($key.KeyCode -eq 'Enter') { Set-JournalCurrent $source.Parent }
        })
        foreach ($child in $control.Controls) { $child.Add_MouseDown($activate) }
    }
    return $card
}

function Sync-JournalCard($card,$message) {
    $card.Tag = $message
    $card.Controls['Sender'].Text = if ($journalUnreadIds.ContainsKey($message.id)) { "● $($message.sender_name)" } else { $message.sender_name }
    $stamp = $message.received.ToString('dd.MM.yyyy HH:mm')
    if ($message.attachment_name) { $stamp += "   ·   $($message.attachment_name)" }
    $card.Controls['Timestamp'].Text = $stamp
    $text = if ($message.missingText) { 'Текст не збережено' } else { $message.text -replace '\r\n|\r|\n',[Environment]::NewLine }
    $body = $card.Controls['MessageBody']
    if ($body.Text -cne $text) { $body.Text = $text }
    $body.Visible = [bool]$text
    $card.Controls['CopyMessage'].Visible = [bool]$message.text
    if ($card.Controls['TargetStatus']) { $card.Controls['TargetStatus'].Text = $message.status -join [Environment]::NewLine }
}

function Resize-JournalFeed {
    if (!$historyFeed -or $historyFeed.IsDisposed -or $script:sizingJournal -or $script:loadingJournal) { return }
    $script:sizingJournal = $true
    $historyFeed.SuspendLayout()
    try {
        $scroll = -$historyFeed.AutoScrollPosition.Y
        $gap = [Math]::Max(6,[int]($historyFeed.Font.Height / 2))
        # Reserve the scrollbar gutter even on short pages, to keep wrapping stable.
        $width = [Math]::Max(100,$historyFeed.Width - [Windows.Forms.SystemInformation]::VerticalScrollBarWidth - $gap)
        $inner = $width - 4*$gap
        $top = 0
        foreach ($card in $historyFeed.Controls) {
            if ($card.Name -eq 'EmptyJournal') {
                $card.SetBounds(0,0,$width,4*$gap)
                continue
            }
            $left = 2*$gap
            $y = $gap
            $copy = $card.Controls['CopyMessage']
            $copy.SetBounds(($width-5*$gap),$y,(4*$gap),(4*$gap))
            foreach ($field in 'Sender','Timestamp','MessageBody','ReceivedFile','TargetStatus') {
                $c = $card.Controls[$field]
                if (!$c -or !$c.Visible) { continue }
                $w = if ($field -in 'Sender','Timestamp') { $inner - 4*$gap } else { $inner }
                if ($field -eq 'MessageBody') {
                    $c.Width = $w
                    $lines = 1 + $c.GetLineFromCharIndex($c.TextLength)
                    $h = $lines * $c.Font.Height + 4
                } elseif ($field -eq 'ReceivedFile') { $h = 4*$gap }
                else { $h = $c.GetPreferredSize([Drawing.Size]::new($w,0)).Height + 2 }
                $c.SetBounds($left,$y,$w,$h)
                $y += $h
                if ($field -ne 'Sender') { $y += $gap }
            }
            $card.SetBounds(0,($top-$scroll),$width,($y+$gap))
            $top += $card.Height + 2
        }
        $historyFeed.AutoScrollMinSize = [Drawing.Size]::new(0,$top)
    } finally {
        $historyFeed.ResumeLayout()
        $script:sizingJournal = $false
    }
}

function Show-JournalPage([int]$start,[string]$target,[switch]$PreserveScroll,[switch]$Bottom) {
    $anchor = $null
    $offset = 0
    if ($PreserveScroll) {
        $anchor = $historyFeed.Controls | Where-Object { $_.Bottom -gt 0 } | Select-Object -First 1
        if ($anchor) { $offset = $anchor.Top }
    }
    $script:historyStart = [Math]::Max(0,[Math]::Min($start,[Math]::Max(0,$historyMessages.Count-1)))
    $items = @($historyMessages | Select-Object -Skip $historyStart -First $historyPageSize)
    $keep = @{}
    foreach ($m in $items) { $keep[$m.id] = $true }
    $script:loadingJournal = $true
    $historyFeed.SuspendLayout()
    try {
        foreach ($card in @($historyFeed.Controls)) {
            if (!$keep.ContainsKey($card.Name)) { $card.Dispose() }
        }
        if (!$items.Count) {
            $empty = New-ChatLabel 'Повідомлень ще немає.'
            $empty.Dock = 'None'
            $empty.Name = 'EmptyJournal'
            $empty.TextAlign = 'MiddleCenter'
            $historyFeed.Controls.Add($empty)
        }
        for ($i=0; $i -lt $items.Count; $i++) {
            $m = $items[$i]
            $card = $historyFeed.Controls[$m.id]
            if (!$card) {
                $card = New-JournalCard $m
                $historyFeed.Controls.Add($card)
            }
            Sync-JournalCard $card $m
            $historyFeed.Controls.SetChildIndex($card,$i)
        }
    } finally { $historyFeed.ResumeLayout(); $script:loadingJournal = $false }
    Resize-JournalFeed
    $card = if ($target) { $historyFeed.Controls[$target] }
    if ($card) { $anchor = $card; $offset = 0 }
    $y = if ($Bottom) { $historyFeed.DisplayRectangle.Height }
        elseif ($anchor -and !$anchor.IsDisposed) { $anchor.Top - $historyFeed.AutoScrollPosition.Y - $offset } else { 0 }
    $historyFeed.AutoScrollPosition = [Drawing.Point]::new(0,[Math]::Max(0,$y))
    if ($card) { Set-JournalCurrent $card }
    Update-JournalNavigation
}

function Open-JournalTarget([string]$id) {
    $index = 0
    foreach ($m in $historyMessages) {
        if (($id -and $m.id -eq $id) -or (!$id -and $journalUnreadIds.ContainsKey($m.id))) {
            Show-JournalPage ([Math]::Floor($index / $historyPageSize)*$historyPageSize) $m.id
            return
        }
        $index++
    }
    $script:historyCurrentId = $null
    if ($id) {
        Show-JournalPage ([Math]::Max(0,$historyMessages.Count-$historyPageSize)) -Bottom
        return
    }
    $latest = if ($historyMessages.Count) { $historyMessages[-1].id }
    Show-JournalPage ([Math]::Max(0,$historyMessages.Count-$historyPageSize)) $latest
}

function Update-Journal([switch]$Choose,[string]$MessageId,[switch]$FilterChanged) {
    $rosterStamp = [IO.File]::GetLastWriteTimeUtc((Join-Path $MailboxRoot 'roster.json')).Ticks
    if ($rosterStamp -ne $journalRosterStamp) {
        $script:journalRosterStamp = $rosterStamp
        $script:journalRoster = Get-TrustRoster
        # Online state, counters and heartbeat times do not affect conversation names.
        $script:journalRosterNames = @($journalRoster.agents | Sort-Object id,name | ForEach-Object {
            "$($_.id)=$($_.name)"
        }) -join [char]0
    }
    $signature = @(
        foreach ($folder in 'inbox','seen','recovered','outbox','failed','deliveries') {
            [IO.Directory]::GetLastWriteTimeUtc((Join-Path $MailboxRoot $folder)).Ticks
        }
        $journalRosterNames
    ) -join ','
    $changed = $signature -cne $script:journalSignature
    if (!$Choose -and !$FilterChanged -and !$changed) { return }
    $peer = if (!$Choose -and $historyPeers.SelectedItem) { $historyPeers.SelectedItem.Id } else { '' }
    $oldFirst = if ($historyMessages.Count) { $historyMessages[$historyStart].id }
    $followBottom = $historyStart + $historyPageSize -ge $historyMessages.Count -and
        $historyFeed.DisplayRectangle.Bottom -le $historyFeed.ClientSize.Height + 2
    if ($changed) {
        $files = @(Get-JournalFiles)
        $script:journalAll = @(Get-JournalMessages $files $journalFileCache $journalRoster)
        $paths = @{}
        foreach ($file in $files) { $paths[$file.FullName] = $true }
        foreach ($path in @($journalFileCache.Keys)) { if (!$paths.ContainsKey($path)) { $journalFileCache.Remove($path) } }
        $script:journalSignature = $signature
    }
    $script:journalUnreadIds = Get-UnreadJournalIds
    $script:loadingJournal = $true
    try {
        if ($changed) {
            $names = @{}
            foreach ($m in $journalAll) {
                for ($i=0; $i -lt $m.peers.Count; $i++) { $names[$m.peers[$i]] = $m.targetNames[$i] }
            }
            $duplicates = @{}
            foreach ($name in $names.Values) { $duplicates[$name]++ }
            $historyPeers.BeginUpdate()
            try {
                $historyPeers.Items.Clear()
                [void]$historyPeers.Items.Add([pscustomobject]@{Id='';Label='Усі повідомлення'})
                foreach ($id in ($names.Keys | Sort-Object { $names[$_] }, { $_ })) {
                    $label = $names[$id]
                    if ($duplicates[$label] -gt 1) { $label += " ($id)" }
                    [void]$historyPeers.Items.Add([pscustomobject]@{Id=$id;Label=$label})
                }
            } finally { $historyPeers.EndUpdate() }
        }
        $selection = 0
        for ($i=1; $i -lt $historyPeers.Items.Count; $i++) {
            if ($historyPeers.Items[$i].Id -eq $peer) { $selection = $i; break }
        }
        $historyPeers.SelectedIndex = $selection
    } finally { $script:loadingJournal = $false }
    $peer = $historyPeers.SelectedItem.Id
    $script:historyMessages = @(foreach ($m in $journalAll) { if (!$peer -or $peer -in $m.peers) { $m } })
    if ($Choose -or $FilterChanged) { Open-JournalTarget $MessageId; return }
    if ($followBottom) {
        Show-JournalPage ([Math]::Max(0,$historyMessages.Count-$historyPageSize)) -Bottom
        return
    }
    $start = if ($oldFirst) { [array]::IndexOf(@($historyMessages | ForEach-Object id),$oldFirst) } else { 0 }
    Show-JournalPage ([Math]::Max(0,$start)) -PreserveScroll
}

function New-JournalMenuItem {
    $item = [Windows.Forms.ToolStripMenuItem]::new('Журнал повідомлень')
    $item.Add_Click({ Show-History })
    $item
}

function Show-History([string]$MessageId) {
    if ($historyWindow -and !$historyWindow.IsDisposed) {
        if ($historyWindow.WindowState -eq 'Minimized') { $historyWindow.WindowState = 'Normal' }
        $historyWindow.Activate()
        Update-Journal -Choose -MessageId $MessageId
        return
    }
    $script:journalFileCache = @{}
    $script:journalSignature = $null
    $script:journalRosterStamp = $null
    $script:historyMessages = @()
    $script:historyStart = 0
    $script:historyPageSize = 24
    $script:historyWindow = [OfficeChatWindow]::new($true)
    $historyWindow.Text = 'Журнал повідомлень'
    $historyWindow.Font = Get-ChatFont Body
    $historyWindow.AutoScaleMode = 'Dpi'
    $historyWindow.ClientSize = [Drawing.Size]::new(880,540)
    $historyWindow.MinimumSize = [Drawing.Size]::new(620,340)
    $historyWindow.BackColor = $chatColors.Canvas
    $historyWindow.ForeColor = $chatColors.Ink

    $grid = New-ChatGrid
    $grid.Dock = 'Fill'
    $grid.Padding = [Windows.Forms.Padding]::new(14,8,14,12)
    $grid.ColumnCount = $grid.RowCount = 2
    [void]$grid.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',25))
    [void]$grid.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',75))
    [void]$grid.RowStyles.Add([Windows.Forms.RowStyle]::new('AutoSize'))
    [void]$grid.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
    $historyWindow.Controls.Add($grid)
    $heading = New-ChatLabel 'Співрозмовники'
    $heading.Font = Get-ChatFont Label
    $grid.Controls.Add($heading,0,0)
    $script:historyPeers = [Windows.Forms.ListBox]::new()
    $historyPeers.Name = 'HistoryPeers'
    $historyPeers.AccessibleName = $heading.Text
    $historyPeers.DisplayMember = 'Label'
    $historyPeers.Dock = 'Fill'
    $historyPeers.IntegralHeight = $false
    $historyPeers.HorizontalScrollbar = $true
    $historyPeers.BorderStyle = 'None'
    $historyPeers.BackColor = $chatColors.Surface
    $historyPeers.ForeColor = $chatColors.Ink
    $historyPeers.Font = Get-ChatFont Body
    $historyPeers.DrawMode = 'OwnerDrawFixed'
    $historyPeers.ItemHeight = $historyPeers.Font.Height + 15
    $historyPeers.Add_DrawItem({ param($list,$e)
        if ($e.Index -lt 0) { return }
        $selected = ($e.State -band [Windows.Forms.DrawItemState]::Selected) -ne 0
        $bg = if ($selected) { $chatColors.Soft } else { $chatColors.Surface }
        $ink = $chatColors.Ink
        if ($selected -and [Windows.Forms.SystemInformation]::HighContrast) {
            $bg = [Drawing.SystemColors]::Highlight
            $ink = [Drawing.SystemColors]::HighlightText
        }
        $brush = [Drawing.SolidBrush]::new($bg)
        try { $e.Graphics.FillRectangle($brush,$e.Bounds) } finally { $brush.Dispose() }
        $r = $e.Bounds
        $r.Inflate(-8,0)
        [Windows.Forms.TextRenderer]::DrawText($e.Graphics,$list.Items[$e.Index].Label,$list.Font,$r,$ink,
            [Windows.Forms.TextFormatFlags]'Left,VerticalCenter,SingleLine,EndEllipsis,NoPrefix')
        $e.DrawFocusRectangle()
    })
    $historyPeers.Add_SelectedIndexChanged({ if (!$script:loadingJournal) { Update-Journal -FilterChanged } })
    $grid.Controls.Add($historyPeers,0,1)

    $nav = [Windows.Forms.FlowLayoutPanel]::new()
    $nav.Dock = 'Fill'
    $nav.AutoSize = $true
    foreach ($name in 'Older','Newer','Unread') {
        $button = [Windows.Forms.Button]::new()
        Set-ChatButtonStyle $button
        $button.Name = "History$name"
        $button.AutoSize = $true
        switch ($name) {
            Older { $script:historyOlder = $button; $button.Text = 'Раніше'; $button.Add_Click({ Show-JournalPage ([Math]::Max(0,$historyStart-$historyPageSize)) }) }
            Newer { $script:historyNewer = $button; $button.Text = 'Пізніше'; $button.Add_Click({ Show-JournalPage ($historyStart+$historyPageSize) }) }
            Unread { $script:historyUnread = $button; $button.Text = 'Непрочитані'; $button.Add_Click({ Open-JournalTarget }) }
        }
        $nav.Controls.Add($button)
    }
    $grid.Controls.Add($nav,1,0)
    $script:historyFeed = [Windows.Forms.Panel]::new()
    $historyFeed.Name = 'HistoryFeed'
    $historyFeed.AccessibleName = 'Повідомлення'
    $historyFeed.AutoScroll = $true
    $historyFeed.Dock = 'Fill'
    $historyFeed.BackColor = $chatColors.Canvas
    $historyFeed.Add_SizeChanged({ Resize-JournalFeed })
    $grid.Controls.Add($historyFeed,1,1)
    $historyWindow.Add_FormClosed({
        $script:historyWindow = $null
        $script:historyFeed = $null
        $script:historyPeers = $null
        $script:journalFileCache = $script:journalAll = $script:historyMessages = $null
    })
    Add-ChatWindowCaption $historyWindow
    $historyWindow.Show()
    Update-Journal -Choose -MessageId $MessageId
}

function Format-RemoteChatHealth($peer,$report,[switch]$Compact) {
    $h=$peer.remote_health
    if (!$peer.trusted -or !$h) {
        if (!$Compact) { 'Віддаленого звіту ще немає.' }
        return
    }
    $now=[DateTimeOffset]::UtcNow
    try { $age=($now-[DateTimeOffset]$h.received_utc).TotalSeconds } catch { return }
    if ($age -lt -5 -or $age -ge 45) { 'Віддалений звіт застарів. Очікуємо оновлення.'; return }
    $profile=@(foreach ($value in $h.profiles) {
        switch ($value) { 'Private' {'приватна'} 'Public' {'загальнодоступна'} 'Domain' {'доменна'} }
    }) -join ', '
    if (!$profile) { $profile='невідома' }
    $labels=@{allow='є дозвіл';missing='немає дозволу';block='є заборона';unknown='невідомо'}
    $detail="UDP 4214 — $($labels[$h.udp]) · TCP 4215 — $($labels[$h.tcp])"
    if ($Compact) {
        "Бачить у чаті: $($h.online) · $profile · $detail"
        return
    }
    "Звіт з ПК $($peer.name) · $([Math]::Max(0,[int]$age)) с тому"
    "Мережа: $profile"
    $detail
    "Отримує оголошення від ПК: $($h.heard) · У чаті бачить: $($h.online) із $($h.trusted)"
    $fresh=$false
    if ($h.view_utc) {
        try { $elapsed=($now-[DateTimeOffset]$h.view_utc).TotalSeconds; $fresh=$elapsed -ge -5 -and $elapsed -lt 75 } catch {}
    }
    if ($fresh -and @($h.visible_ids).Count -eq $h.online -and $h.online -gt 0) {
        $names=foreach ($key in $h.visible_ids) {
            if ($key -ceq $report.self_id) { 'ви'; continue }
            $other=$report.peers | Where-Object { $_.id -ceq $key -and $_.trusted } | Select-Object -First 1
            if ($other.trusted_name) { $other.trusted_name } else { 'інший ПК' }
        }
        "Бачить: $($names -join ', ')"
    } elseif ($h.online -gt 0) { "Список колег очікує захищеного з’єднання." }
    if ($h.udp -eq 'block' -or $h.tcp -eq 'block') { 'Адміністратору варто перевірити заборонні правила Windows.' }
    elseif ($h.profiles -contains 'Public' -and ($h.udp -eq 'missing' -or $h.tcp -eq 'missing')) { 'Перевірте дозвіл Windows на віддаленому ПК. Для Public потрібна офісна підмережа 10.0.0.0/24.' }
    elseif ($h.udp -eq 'missing' -or $h.tcp -eq 'missing') { 'Перевірте дозволи брандмауера на віддаленому ПК.' }
    elseif ($h.heard -eq 0) { 'Агент не отримує оголошень. Перевірте мережу й вхідний UDP.' }
    elseif ($h.online -eq 0) { "Оголошення надходять. Перевірте прив’язку колег." }
}

function Format-ConnectionDiagnostics($report) {
    if (-not $report) { return 'Звіт ще не сформовано. Агент оновлює його кожні 10 секунд після запуску чату.' }
    $nl = [Environment]::NewLine
    $lines = New-Object Collections.Generic.List[string]
    $generated = try { ([DateTimeOffset]::Parse($report.generated_utc)).ToLocalTime().ToString('dd.MM.yyyy HH:mm:ss') } catch { [string]$report.generated_utc }
    $lines.Add("Цей ПК: $($report.self_name) ($($report.self_id))   версія агента: $($report.agent_version)")
    $lines.Add("Звіт оновлено: $generated")
    $lines.Add('')
    if (@($report.warnings).Count) {
        $lines.Add('УВАГА:')
        foreach ($w in @($report.warnings)) { $lines.Add("  ! $w") }
        $lines.Add('')
    }
    $rt = $report.runtime
    if ($rt.running) {
        $links = if (@($rt.lan_links).Count) { @($rt.lan_links) -join ', ' } else { 'немає' }
        $lines.Add("Прямий чат: працює (UDP $($rt.discovery_port), TCP $($rt.tcp_port)). Підмережі пошуку: $links")
    } else {
        $lines.Add("Прямий чат: НЕ ПРАЦЮЄ. $($rt.error)")
    }
    if ($rt.last_receive_error) { $lines.Add("Остання помилка прийому: $($rt.last_receive_error)") }
    $board = $report.board
    $boardText = if (-not $board) { 'ще не перевірено' } else {
        switch ($board.status) {
            'ok' { "список отримано ($(@($board.agents).Count) ПК)" }
            'not-paired' { 'цей ПК не підключено до табло (меню «Підключити табло»)' }
            'not-enrolled' { 'табло не впізнає ключ цього ПК' }
            default { "недоступне ($($board.status))" }
        }
    }
    $lines.Add("Табло: $boardText")
    $auto = $report.board_auto
    if ($auto -and $auto.state) {
        $autoText = switch ($auto.state) {
            'enrolled' { 'підключено автоматично' }
            'pending' { 'табло зберігає дозвіл…' }
            'no-update-identity' { 'чекає ключ каналу оновлень' }
            default { "$($auto.state). $($auto.detail)" }
        }
        $lines.Add("Автопідключення до табло: $autoText")
    }
    $lines.Add('')
    $lines.Add("Комп’ютери:")
    $peers = @($report.peers)
    if (-not $peers.Count) { $lines.Add('  Ще не знайдено жодного ПК.') }
    foreach ($p in $peers) {
        $mark = if ($p.chat_online) { '+' } else { '-' }
        $name = if ($p.name) { $p.name } else { 'без імені' }
        $lines.Add("  [$mark] $name ($($p.id)): $($p.verdict)")
        $details = @()
        if ($p.trusted) { $details += 'підтверджено' } else { $details += 'не підтверджено' }
        if ($null -ne $p.board_online) { $details += if ($p.board_online) { "табло: на зв’язку" } else { "табло: не на зв’язку" } }
        if ($p.last_beacon) {
            $b = $p.last_beacon
            $skew = if ($b.skew_ms) { ", годинник $([Math]::Round($b.skew_ms/1000.0,1)) с" } else { '' }
            $details += "оголошення з $($b.address): $($b.reason), $($b.age_s) с тому$skew"
        }
        if ($p.send) { $details += "доставка: $($p.send.result), $($p.send.age_s) с тому" }
        $lines.Add('      ' + ($details -join '; '))
        $summary=Format-RemoteChatHealth $p $report -Compact
        if ($summary) { $lines.Add('      '+$summary) }
    }
    $lines.Add('')
    $lines.Add('Примітки: ПК з іншої підмережі сюди взагалі не надсилають оголошень, тому їх видно лише через табло.')
    $lines.Add('Табло знає тільки ПК, підключені до нього через «Підключити табло», і оновлює цей список, поки відкрите це вікно.')
    $net = $report.network
    if ($net) {
        $lines.Add('')
        $lines.Add('Мережа цього ПК:')
        foreach ($a in @($net.adapters)) {
            $kind = if ($a.physical) { 'фізичний' } else { 'віртуальний' }
            $profile = @($net.profiles | Where-Object { $_.adapter -eq $a.name } | ForEach-Object { $_.category }) -join ','
            $lines.Add("  $($a.name) [$kind$(if ($profile) { ", $profile" })]: $(@($a.ipv4) -join ', ')")
        }
        if ($net.firewall) {
            $rules = @($net.firewall.rules)
            if ($rules.Count) {
                foreach ($r in $rules) {
                    $ports = @(); if ($r.udp4214) { $ports += 'UDP 4214' }; if ($r.tcp4215) { $ports += 'TCP 4215' }
                    $scope = if ($r.applies -eq $false) { ', не діє для поточної мережі' } else { '' }
                    if ($r.scope) { $scope = ", $($r.scope)$scope" }
                    $lines.Add("  Брандмауер: «$($r.name)» $($r.action) $($ports -join '+') ($($r.profile)$scope)")
                }
            } else { $lines.Add('  Брандмауер: дозвільних правил для чату не знайдено.') }
        }
    }
    $lines -join $nl
}

function Show-SeatDiagnostics($button) {
    Update-Seats
    Show-ConnectionDiagnostics @{name=$button.Name;id=[string]$button.Tag;pin=[string]$seatFingerprints[$button.Name];state=$button.AccessibleName}
}

function Format-SeatDiagnostics($target,$report,$result) {
    $peer = $null
    if ($target.pin) {
        $peer = $report.peers | Where-Object { $_.id -ceq $target.id -and $_.fingerprint -ceq $target.pin } | Select-Object -First 1
    }
    $contact = 'Невідомо'
    if ($peer.contact_utc) {
        try { $contact = ([DateTimeOffset]$peer.contact_utc).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz') } catch { }
    }
    $files = if ($peer.file_capable -isnot [bool]) { 'Невідомо' } elseif ($peer.file_capable) { 'Так' } else { 'Ні' }
    $version = if ($peer.agent_version) { $peer.agent_version } else { 'Невідомо' }
    $failure = if ($peer.last_error) { $peer.last_error } elseif ($peer.send -and $peer.send.result -ne 'ok') { $peer.send.detail } else { 'Немає даних' }
    $status = if ($peer.verdict) { $peer.verdict } else { $target.state }
    $lines = @("$($target.name) $($target.id)",$status,"Останній контакт: $contact","Версія агента: $version","Передавання файлів: $files","Остання помилка: $failure")
    $lines += ''
    $lines += @(Format-RemoteChatHealth $peer $report)
    if ($target.token) {
        $outcome = if ($result.token -ceq $target.token -and $result.id -ceq $target.id -and $result.pin -ceq $target.pin) {
            if ($result.status -ceq 'ok') { "Зв’язок підтверджено" } else { $result.status }
        } elseif ($target.clock.Elapsed.TotalSeconds -ge 30) { 'Час очікування вичерпано' } else { 'Перевіряємо…' }
        $lines += "Перевірка: $outcome"
    }
    $lines -join [Environment]::NewLine
}

function Start-SeatDiagnosticTest {
    $target = $script:diagnosticTarget
    if (-not $target.pin) { return }
    $target.token = [guid]::NewGuid().ToString()
    $target.clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        Write-ChatObject (Join-Path $MailboxRoot 'peer-test.json') @{id=$target.id;pin=$target.pin;token=$target.token}
    } catch { Show-ChatNotice 'Не вдалося розпочати перевірку.' $script:diagnosticWindow; $target.token = $null }
    Update-ConnectionDiagnosticsView
}

function Show-ConnectionDiagnostics($Target=$null) {
    if ($script:diagnosticWindow -and ($script:diagnosticTarget -or $Target)) { $script:diagnosticWindow.Dispose() }
    $script:diagnosticTarget = $Target
    if ($script:diagnosticWindow -and -not $script:diagnosticWindow.IsDisposed) {
        if ($script:diagnosticWindow.WindowState -eq 'Minimized') { $script:diagnosticWindow.WindowState = 'Normal' }
        $script:diagnosticWindow.Activate()
        return
    }
    $window = New-Object OfficeChatWindow
    $window.Text = if ($Target) { "Стан зв’язку — $($Target.name)" } else { "Стан зв’язку" }
    $window.Font = Get-ChatFont Body
    $window.BackColor = $chatColors.Canvas
    $window.ForeColor = $chatColors.Ink
    $window.Padding = 12
    $window.Size = New-Object Drawing.Size(860,560)
    $window.StartPosition = 'CenterScreen'
    $view = New-Object Windows.Forms.TextBox
    $view.Multiline = $true
    $view.ReadOnly = $true
    $view.ScrollBars = 'Vertical'
    $view.WordWrap = $true
    $view.Font = Get-ChatFont Body
    $view.BorderStyle = 'None'
    $view.HideSelection = $false
    $view.Dock = 'Fill'
    $view.AccessibleName = "Звіт про стан зв’язку"
    $view.BackColor = $chatColors.Surface
    $view.ForeColor = $chatColors.Ink
    $panel = New-Object Windows.Forms.FlowLayoutPanel
    $panel.Dock = 'Bottom'
    $panel.Height = 54
    $panel.Padding = New-Object Windows.Forms.Padding(0,6,0,0)
    $refresh = New-Object OfficeChatButton
    $refresh.Text = 'Оновити'
    $refresh.Size = New-Object Drawing.Size(120,36)
    if ($Target) {
        $refresh.Name = 'TestPeer'
        $refresh.Text = 'Перевірити'
        $refresh.Enabled = [bool]$Target.pin
        $refresh.Add_Click({ Start-SeatDiagnosticTest })
    } else { $refresh.Add_Click({ Update-ConnectionDiagnosticsView }) }
    $copy = New-Object OfficeChatButton
    $copy.Text = 'Копіювати'
    $copy.Size = New-Object Drawing.Size(120,36)
    $copy.Name = 'CopyReport'
    $copy.Add_Click({
        try { if ($script:diagnosticText) { Copy-ChatText $script:diagnosticText } }
        catch { Show-ChatNotice 'Не вдалося скопіювати звіт.' $script:diagnosticWindow }
    })
    $save = New-Object OfficeChatButton
    $save.Text = 'Зберегти звіт…'
    $save.Size = New-Object Drawing.Size(150,36)
    $save.Add_Click({ Save-ConnectionDiagnostics })
    $panel.Controls.AddRange(@($refresh,$copy,$save))
    $save.Visible = -not $Target
    foreach ($action in $panel.Controls) { Set-ChatButtonStyle $action }
    $heading = New-ChatLabel "Звіт про стан зв’язку"
    $heading.Font = Get-ChatFont Heading
    $heading.Dock = 'Top'
    $heading.Height = $heading.Font.Height + 16
    $reportSurface = [Windows.Forms.Panel]::new()
    $reportSurface.Dock = 'Fill'
    $reportSurface.BackColor = $chatColors.Surface
    $reportSurface.Padding = 12
    $reportSurface.Controls.Add($view)
    $window.MinimumSize = [Drawing.Size]::new(460,300)
    $window.Controls.Add($reportSurface)
    $window.Controls.Add($heading)
    $window.Controls.Add($panel)
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 3000
    $timer.Add_Tick({ Update-ConnectionDiagnosticsView })
    $window.Tag = $timer
    $window.Add_Disposed({ param($w,$e) $w.Tag.Dispose(); $script:diagnosticWindow = $null; $script:diagnosticView = $null })
    $script:diagnosticWindow = $window
    $script:diagnosticView = $view
    $script:diagnosticText = ''
    Update-ConnectionDiagnosticsView
    Add-ChatWindowCaption $window
    $window.Show()
    $timer.Start()
}

function Get-ConnectionDiagnosticsPath { Join-Path $MailboxRoot 'diagnostics.json' }

function Update-ConnectionDiagnosticsView {
    $file = Get-ConnectionDiagnosticsPath
    # Tells the worker to refresh the board roster more often while the report is visible.
    $marker = Join-Path $MailboxRoot 'diagnostics-active'
    try {
        if (-not [IO.File]::Exists($marker) -or ([DateTime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($marker)).TotalSeconds -ge 20) {
            [IO.File]::WriteAllText($marker,'')
        }
    } catch { }
    $report = $null
    try {
        if ([IO.File]::Exists($file) -and ([IO.FileInfo]::new($file)).Length -le 262144) {
            $report = [IO.File]::ReadAllText($file,[Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
        }
    } catch { }
    if ($script:diagnosticTarget) {
        $result = Read-ChatDiagnosticFile (Join-Path $MailboxRoot 'peer-test-result.json')
        $script:diagnosticText = Format-SeatDiagnostics $script:diagnosticTarget $report $result
    } else { $script:diagnosticText = Format-ConnectionDiagnostics $report }
    $view = $script:diagnosticView
    if ($view -and $view.Text -cne $script:diagnosticText) {
        $caret = $view.SelectionStart
        $view.Text = $script:diagnosticText
        $view.SelectionStart = [Math]::Min($caret,$view.TextLength)
        $view.ScrollToCaret()
    }
}

function Save-ConnectionDiagnostics {
    $dialog = New-Object Windows.Forms.SaveFileDialog
    try {
        $dialog.Filter = 'Текстовий звіт (*.txt)|*.txt'
        $dialog.FileName = "stan-zviazku-$($env:COMPUTERNAME)-$(Get-Date -Format 'yyyyMMdd-HHmm').txt"
        if ($dialog.ShowDialog() -ne 'OK') { return }
        $file = Get-ConnectionDiagnosticsPath
        $raw = if ([IO.File]::Exists($file)) { [IO.File]::ReadAllText($file,[Text.Encoding]::UTF8) } else { '' }
        [IO.File]::WriteAllText($dialog.FileName, $script:diagnosticText + [Environment]::NewLine + [Environment]::NewLine +
            '--- JSON ---' + [Environment]::NewLine + $raw, [Text.UTF8Encoding]::new($true))
    } catch { Show-ChatNotice 'Не вдалося зберегти звіт.' $script:diagnosticWindow }
    finally { $dialog.Dispose() }
}

function Update-TrayCheckFeedback($item,$icon,[switch]$Request) {
    if (-not $item -or (-not $Request -and -not $item.Tag)) { return }
    $code = Get-LocalAgentUpdateStatus -Request:$Request
    if ($Request) { $item.Tag = [Diagnostics.Stopwatch]::StartNew() }
    if ($code -in @(1,2) -and $item.Tag.Elapsed.TotalSeconds -lt 90) {
        if (-not $Request) { return }
        $item.Enabled = $false
        $item.Text = 'Перевіряємо оновлення…'
        $message = 'Запит на перевірку оновлень передано агенту.'
    } else {
        $item.Tag = $null
        $item.Enabled = $true
        $item.Text = 'Перевірити оновлення'
        $message = switch ($code) {
            3 { 'Доступних для встановлення оновлень немає.' }
            4 { 'Перевірка не вдалася. Повторіть спробу за хвилину.' }
            5 { 'Оновлення перевірено та підготовлено до встановлення.' }
            6 { 'Оновленнями цього агента керує Windows-хаб. Перевірте оновлення в хабі.' }
            7 { 'Повторну перевірку можна запустити за хвилину.' }
            8 { 'Перевірку відкладено. Повторіть спробу після завершення поточної дії.' }
            default { 'Агент не відповів. Спробуйте ще раз пізніше.' }
        }
    }
    $item.ToolTipText = $message
    $item.AccessibleDescription = $message
    if ($icon) { $icon.ShowBalloonTip(4000,'Оновлення агента',$message,[Windows.Forms.ToolTipIcon]::Info) }
}

function New-ChatTrayMenu {
    $menu = [Windows.Forms.ContextMenuStrip]::new()
    $menu.Font = Get-ChatFont Body
    $menu.AccessibleName = 'Офісний чат'
    $menu.ShowImageMargin = $true
    $menu.Items.Add('Написати повідомлення',$null,{ Open-ChatWindow }).Name = 'Compose'
    $journal = New-JournalMenuItem
    $journal.Name = 'Journal'
    [void]$menu.Items.Add($journal)
    $menu.Items.Add('Відновити непідтверджене повідомлення',$null,{ Restore-ChatDraft }).Name = 'Recover'
    [void]$menu.Items.Add([Windows.Forms.ToolStripSeparator]::new())
    $menu.Items.Add("Комп’ютери мережі",$null,{ Show-PeerTrust }).Name = 'Computers'
    $menu.Items.Add("Стан зв’язку",$null,{ Show-ConnectionDiagnostics }).Name = 'Connection'
    $menu.Items.Add('Підключити табло',$null,{
        try {
            . (Join-Path $PSScriptRoot 'agent_update.ps1')
            . (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
            Show-AgentChatPairing $MailboxRoot (Join-Path $PSScriptRoot 'controller-endpoint.json')
        } catch { Show-ChatNotice 'Не вдалося відкрити форму підключення табло.' $form }
    }).Name = 'Pair'
    [void]$menu.Items.Add([Windows.Forms.ToolStripSeparator]::new())
    if ($env:LED_FORGE_TRAY_UPDATE) {
        $menu.ShowItemToolTips = $true
        $menu.Items.Add('Перевірити оновлення',$null,{ param($item,$eventArgs)
            Update-TrayCheckFeedback $item $tray -Request
        }).Name = 'UpdateCheck'
    }
    if ($env:LED_FORGE_TRAY_RESTART) {
        $menu.Items.Add('Перезапустити агента',$null,{ param($item,$eventArgs)
            if (Request-LocalAgentRestart) { $item.Enabled = $false }
        }).Name = 'Restart'
    }
    $menu.Items.Add('Вийти',$null,{ [Windows.Forms.Application]::ExitThread() }).Name = 'Exit'
    foreach ($item in $menu.Items) {
        if ($item -is [Windows.Forms.ToolStripMenuItem]) { $item.Padding = [Windows.Forms.Padding]::new(10,8,16,8) }
    }
    $menu.Padding = [Windows.Forms.Padding]::new(6,8,6,8)
    $menu.Add_Opening({ param($sender,$eventArgs)
        $failed = Join-Path $MailboxRoot 'failed'
        $sender.Items['Recover'].Enabled = [IO.Directory]::Exists($failed) -and
            [bool]([IO.Directory]::EnumerateFiles($failed,'*.json') | Select-Object -First 1)
        $hc = [Windows.Forms.SystemInformation]::HighContrast
        if ($hc) {
            $sender.RenderMode = 'System'
            $sender.ResetBackColor()
            $sender.ResetForeColor()
        } else {
            if ($sender.Renderer -isnot [OfficeChatTrayRenderer]) {
                $sender.Renderer = [OfficeChatTrayRenderer]::new($chatColors.Soft,$chatColors.Line,$chatColors.Accent)
            }
            $sender.BackColor = $chatColors.Canvas
            $sender.ForeColor = $chatColors.Ink
        }
        [OfficeChatTrayRenderer]::ApplyCorners($sender.Handle,$hc)
    })
    return ,$menu
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $path = [IO.Path]::GetFullPath($MailboxRoot).TrimEnd('\').ToUpperInvariant()
        $scope = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($path)),0,8)
    } finally { $hash.Dispose() }
    $mutex = New-Object Threading.Mutex($false,"Local\CodexOfficeChat-$sid-$scope")
    $previousDpi = [IntPtr]::Zero
    try {
        try { $owner = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owner = $true }
        if (-not $owner) { return }
        $previousDpi = [OfficeChatDpi]::Enter()
        Initialize-Mailbox
        [Windows.Forms.Application]::EnableVisualStyles()
        New-ChatWindow
        $menu = New-ChatTrayMenu
        $tray = New-Object Windows.Forms.NotifyIcon
        $tray.Text = 'Офісний чат'
        $chatIcon = [OfficeChatIcon]::Create($chatColors.Accent,$chatColors.Surface,$true)
        $unreadIcon = [OfficeChatIcon]::Create($chatColors.Accent,$chatColors.Surface,$true,$true)
        $tray.Icon = $chatIcon
        $tray.ContextMenuStrip = $menu
        $tray.Add_MouseClick({ param($src,$e)
            if ($e.Button -eq 'Left') {
                if ((Get-UnreadJournalIds).Count) { Show-History } else { Open-ChatWindow }
            }
        })
        Update-JournalTray
        $tray.Visible = $true
        $openTimer = $null
        if ($ChatOpenEvent) {
            $openTimer = New-Object Windows.Forms.Timer
            $openTimer.Interval = 75
            $openTimer.Add_Tick({ if ($ChatOpenEvent.WaitOne(0)) { Open-ChatWindow } })
            $openTimer.Start()
        }
        $timer = New-Object Windows.Forms.Timer
        $timer.Interval = 1500
        $timer.Add_Tick({ Update-TrayCheckFeedback $menu.Items['UpdateCheck'] $tray })
        $timer.Add_Tick({
            if ($ChatStopEvent -and $ChatStopEvent.WaitOne(0)) { [Windows.Forms.Application]::ExitThread(); return }
            if ($form.Visible) { Update-Seats; Update-DeliveryView }
            Receive-Incoming
            Update-JournalTray
            if ($historyWindow -and !$historyWindow.IsDisposed) { Update-Journal }
        })
        $timer.Start()
        if ($ShowComposer -and (-not $ChatStopEvent -or -not $ChatStopEvent.WaitOne(0))) { Open-ChatWindow }
        [Windows.Forms.Application]::Run()
    } finally {
        try {
            foreach ($item in $openTimer,$timer,$tray,$menu,$popup,$trustWindow,$historyWindow,$form,$chatIcon,$unreadIcon) { if ($item) { $item.Dispose() } }
            foreach ($font in $script:chatFonts.Values) { $font.Dispose() }
            $script:chatFonts.Clear()
        } finally {
            [OfficeChatDpi]::Restore($previousDpi)
            if ($owner) { $mutex.ReleaseMutex() }
            $mutex.Dispose()
        }
    }
}
