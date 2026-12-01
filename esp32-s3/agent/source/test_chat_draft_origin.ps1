#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1)
Add-Type -TypeDefinition @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
public static class ChatDraftOriginProbe {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll", EntryPoint="SendMessageW")]
    public static extern IntPtr Format(IntPtr edit, int msg, IntPtr unused, ref Rect rect);
    [DllImport("user32.dll")]
    public static extern bool GetCaretPos(out Point point);
}
'@ -ReferencedAssemblies System.Drawing
function Assert($condition,$message) { if (-not $condition) { throw $message } }
function Get-InkOrigin($editor) {
    $image = [Drawing.Bitmap]::new($editor.Width,$editor.Height)
    try {
        $editor.DrawToBitmap($image,$editor.ClientRectangle)
        $left = $image.Width
        $top = $image.Height
        for ($y = 0; $y -lt $image.Height; $y++) {
            for ($x = 0; $x -lt $image.Width; $x++) {
                if ($image.GetPixel($x,$y).GetBrightness() -lt 0.5) {
                    $left = [Math]::Min($left,$x)
                    $top = [Math]::Min($top,$y)
                }
            }
        }
        Assert ($left -lt $image.Width) 'Expected visible ink'
        [Drawing.Point]::new($left,$top)
    } finally { $image.Dispose() }
}
$window = [Windows.Forms.Form]::new()
try {
    $editor = [OfficeChatDraft]::new()
    $editor.Multiline = $true
    $editor.BorderStyle = 'None'
    $editor.Bounds = [Drawing.Rectangle]::new(4,4,220,50)
    $editor.BackColor = [Drawing.Color]::White
    $editor.ForeColor = $editor.HintColor = [Drawing.Color]::Black
    $window.Controls.Add($editor)
    $rect = [ChatDraftOriginProbe+Rect]::new()
    $rect.Left = 17; $rect.Top = 8; $rect.Right = 200; $rect.Bottom = 45
    [void][ChatDraftOriginProbe]::Format($editor.Handle,0xB3,[IntPtr]::Zero,[ref]$rect) # EM_SETRECT
    [void][ChatDraftOriginProbe]::Format($editor.Handle,0xB2,[IntPtr]::Zero,[ref]$rect) # EM_GETRECT
    $window.Show()
    [void]$editor.Focus()
    $caret = [Drawing.Point]::Empty
    Assert ($editor.Focused -and [ChatDraftOriginProbe]::GetCaretPos([ref]$caret)) 'Native caret unavailable'
    $hint = Get-InkOrigin $editor
    Assert ($editor.TextLength -eq 0 -and -not $editor.CanUndo) 'Hint changed editor contents or undo history'
    $editor.Text = [OfficeChatDraft]::Hint
    $origin = $editor.GetPositionFromCharIndex(0)
    Assert ($origin -eq $caret -and $origin.X -eq $rect.Left -and $origin.Y -eq $rect.Top) "Caret $caret and native text origin $origin disagree with formatting rectangle"
    $ink = Get-InkOrigin $editor
    Assert ($hint -eq $ink) "Hint ink $hint differs from native text ink $ink (caret $caret)"
    $editor.Select(2,3)
    $editor.Refresh()
    Assert ($editor.SelectionStart -eq 2 -and $editor.SelectionLength -eq 3) 'Repaint changed selection'
    "Draft origin passed: native caret $caret, hint and text ink $ink"
} finally { $window.Dispose() }
