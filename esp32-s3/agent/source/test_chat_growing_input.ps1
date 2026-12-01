#requires -Version 5.1
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -ne 5 -or [Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    throw 'Run this fixture with powershell.exe 5.1 -STA.'
}
$preview = Join-Path $PSScriptRoot '..\..\build\office-chat-local-preview'
$mailbox = Join-Path ([IO.Path]::GetTempPath()) ('chat-growing-' + [guid]::NewGuid())
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $mailbox
function Get-TrustRoster { @{agents=@(); candidates=@()} }
function Assert($condition, $message) { if (-not $condition) { throw $message } }
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class GrowingDraftProbe {
    [DllImport("user32.dll", EntryPoint="GetWindowLongW")]
    public static extern int Style(IntPtr hwnd, int index);
    [DllImport("user32.dll", EntryPoint="SendMessageW")]
    public static extern IntPtr Send(IntPtr hwnd, int msg, IntPtr key, IntPtr data);
}
'@
function Read-DraftHeight {
    [Windows.Forms.Application]::DoEvents()
    $style = [GrowingDraftProbe]::Style($draft.Handle, -16)
    Assert (($style -band 0x00300000) -eq 0) 'Draft has a native horizontal or vertical scrollbar'
    $draft.ClientSize.Height
}
function Save-Composer($name) {
    $form.Refresh()
    $bitmap = [Drawing.Bitmap]::new($form.Width, $form.Height)
    try {
        $form.DrawToBitmap($bitmap, [Drawing.Rectangle]::new([Drawing.Point]::Empty, $form.Size))
        $bitmap.Save((Join-Path $preview $name), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose() }
}
function Press-DraftKey([Windows.Forms.Keys]$key) {
    foreach ($msg in 0x100, 0x101) {
        [void][GrowingDraftProbe]::Send($draft.Handle, $msg, [IntPtr][int]$key, [IntPtr]::Zero)
    }
    [Windows.Forms.Application]::DoEvents()
}
$dpi = [OfficeChatDpi]::Enter()
try {
    New-ChatWindow
    $form.Show()
    Set-ComposerMode $true
    Assert ($draft.Visible -and $draft.GetType().Name -ceq 'OfficeChatDraft') 'Expected visible OfficeChatDraft'
    [void][IO.Directory]::CreateDirectory($preview)
    $emptyHeight = Read-DraftHeight
    Assert ($draft.TextLength -eq 0) 'Expected an empty composer'
    Save-Composer 'growing-input-empty.png'

    $lines = @('Alpha', 'Bravo', 'Delta', 'Hotel', 'India', 'Juliet', 'Sierra')
    $heights = @(foreach ($count in 1..5) {
        $draft.Text = $lines[0..($count - 1)] -join "`r`n"
        Read-DraftHeight
    })
    Assert ($heights[0] -eq $emptyHeight) 'One line changed the empty editor height'
    foreach ($i in 1..4) {
        Assert ($heights[$i] -gt $heights[$i-1]) "Editor failed to grow at line $($i+1): $heights"
    }
    Write-Host "Draft heights (1-5 lines, px): $($heights -join ', ')"
    $draft.Text = "Привіт, командо! 👋`r`nЗустрінемось о 15:00.`r`nВізьміть оновлену схему.`r`nПеревіримо її разом.`r`nДо зустрічі!"
    Assert ((Read-DraftHeight) -eq $heights[4]) 'Preview should show five lines'
    Save-Composer 'growing-input-multi.png'

    $draft.Text = 'replace me'
    $draft.SelectAll()
    $payload = $lines -join "`r`n"
    $clipboard = [Windows.Forms.Clipboard]::GetDataObject()
    [Windows.Forms.Clipboard]::SetText($payload)
    try { $draft.Paste() } finally {
        if ($clipboard) { [Windows.Forms.Clipboard]::SetDataObject($clipboard, $true) }
        else { [Windows.Forms.Clipboard]::Clear() }
    }
    Assert ($draft.Text -ceq $payload) 'Paste lost text or line breaks'
    Assert ((Read-DraftHeight) -eq $heights[4]) 'Pasted editor exceeded or missed the five-line cap'
    Assert ($draft.VisualLines -eq $lines.Count) 'Native line count lost overflow lines after paste'
    Write-Host "Paste: $($draft.VisualLines) native lines, $($draft.ClientSize.Height) px"
    Press-DraftKey End
    Assert ($draft.SelectionStart -eq $payload.Length) 'Caret did not reach the end of pasted text'
    Press-DraftKey Up
    Press-DraftKey Home
    Assert ($draft.SelectionStart -eq $payload.IndexOf('Juliet')) 'Up/Home missed the previous line'
    Press-DraftKey Down
    Assert ($draft.SelectionStart -eq $payload.IndexOf('Sierra')) 'Down missed the final line'
    if ([Windows.Forms.SystemInformation]::MouseWheelScrollLines -ne 0) {
        # EM_GETFIRSTVISIBLELINE before and after WM_MOUSEWHEEL at the end of the draft.
        $before = [GrowingDraftProbe]::Send($draft.Handle, 0xCE, [IntPtr]::Zero, [IntPtr]::Zero).ToInt32()
        [void][GrowingDraftProbe]::Send($draft.Handle, 0x20A, [IntPtr](120 -shl 16), [IntPtr]::Zero)
        $after = [GrowingDraftProbe]::Send($draft.Handle, 0xCE, [IntPtr]::Zero, [IntPtr]::Zero).ToInt32()
        Assert ($after -lt $before) "Wheel failed to scroll upward from visual line $before"
    }
    $draft.Clear()
    Assert ((Read-DraftHeight) -eq $emptyHeight) 'Clearing pasted text failed to restore empty height'

    $editor = $draft.Parent
    $originalPadding = $editor.Padding
    # Observe the native EDIT after queued layout has run at the current font and DPI.
    $draft.Text = 'word'
    $wrapHeight = Read-DraftHeight
    Assert ($draft.VisualLines -eq 1 -and $wrapHeight -eq $emptyHeight) 'Expected a one-line starting draft'
    do {
        $wrappedText = $draft.Text
        $draft.AppendText(' word')
        Assert ($draft.TextLength -gt $wrappedText.Length) 'AppendText did not extend the draft'
        Assert ($draft.TextLength -lt 4096) 'Draft failed to soft-wrap'
        $wrapHeight = Read-DraftHeight
    } while ($draft.VisualLines -eq 1)
    Assert ($draft.VisualLines -eq 2 -and $wrapHeight -eq $heights[1]) "Soft wrap at width $($draft.ClientSize.Width) px: $($draft.VisualLines) native lines, height $wrapHeight px, expected 2 lines at $($heights[1]) px"
    $draft.Text = $wrappedText
    Assert ((Read-DraftHeight) -eq $emptyHeight -and $draft.VisualLines -eq 1) 'Shortening wrapped text failed to restore one line'
    # The product window has a fixed width. Vary the space available to its docked draft.
    $editor.Padding = [Windows.Forms.Padding]::new($originalPadding.Left, $originalPadding.Top,
        $originalPadding.Right + [int]($draft.Width / 4), $originalPadding.Bottom)
    $narrowHeight = Read-DraftHeight
    Assert ($draft.VisualLines -eq 2 -and $narrowHeight -eq $heights[1]) "Narrow reflow at width $($draft.ClientSize.Width) px: $($draft.VisualLines) lines, height $narrowHeight px (expected $($heights[1]) px)"
    $editor.Padding = $originalPadding
    Assert ((Read-DraftHeight) -eq $emptyHeight -and $draft.Text -ceq $wrappedText) 'Widening lost text or failed to shrink'
    $draft.Clear()
    Assert ((Read-DraftHeight) -eq $emptyHeight) 'Clearing failed to restore empty height'
    "Growing input passed. Editor heights in pixels: $heights"
} finally {
    if ($form) { $form.Dispose() }
    [OfficeChatDpi]::Restore($dpi)
}
