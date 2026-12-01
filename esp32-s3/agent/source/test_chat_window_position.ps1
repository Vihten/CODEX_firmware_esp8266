#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot (Join-Path $env:TEMP ('lf-position-'+[guid]::NewGuid()))
function Get-TrustRoster { @{agents=@(); candidates=@()} }
function Assert-Position($message) {
    [Windows.Forms.Application]::DoEvents()
    if ($form.Location -ne $chosen) { throw "$message moved the window from $chosen to $($form.Location)" }
}
function Assert-CaptionPaint {
    # Sample the empty right half of the caption over a contrasting window on the real desktop.
    $origin = $form.CaptionStrip.PointToScreen([Drawing.Point]::new([int]($form.CaptionStrip.Width * 0.65),8))
    $sample = [Drawing.Bitmap]::new(12,8)
    $graphics = [Drawing.Graphics]::FromImage($sample)
    try {
        $graphics.CopyFromScreen($origin,[Drawing.Point]::Empty,$sample.Size)
        $expected = $form.CaptionStrip.BackColor.ToArgb()
        if ($sample.GetPixel(6,4).ToArgb() -ne $expected) { throw 'Caption background was not painted after resize' }
    } finally { $graphics.Dispose(); $sample.Dispose() }
}
$dpi = [OfficeChatDpi]::Enter()
$backdrop = New-Object Windows.Forms.Form
try {
    $backdrop.ShowInTaskbar = $false
    $backdrop.FormBorderStyle = 'None'
    $backdrop.BackColor = [Drawing.Color]::Magenta
    New-ChatWindow
    Open-ChatWindow
    $area = [Windows.Forms.Screen]::FromControl($form).WorkingArea
    $chosen = [Drawing.Point]::new($area.Left + 24,$area.Top + 30)
    $backdrop.Bounds = [Drawing.Rectangle]::new($chosen,[Drawing.Size]::new($form.Width,$form.Height+175))
    $backdrop.Show()
    $form.Location = $chosen
    $form.TopMost = $true
    $form.Activate()
    foreach ($open in @($true,$false,$true)) {
        Set-ComposerMode $open
        Assert-Position 'Changing composer mode'
    }
    $draft.Text = "one`r`ntwo`r`nthree`r`nfour`r`nfive"
    Assert-Position 'Word wrap'
    Start-Sleep -Milliseconds 200
    Assert-CaptionPaint
    $form.Hide()
    Open-ChatWindow
    Assert-Position 'Reopening from tray'
    if (-not $draft.Visible -or $draft.TextLength -eq 0) { throw 'Reopening hid the current draft' }
    'PASS: compose, resize, real caption repaint and reopen preserve window position.'
} finally {
    if ($form) { $form.Dispose() }
    $backdrop.Dispose()
    [OfficeChatDpi]::Restore($dpi)
}
