#requires -Version 5.1
param([string]$PreviewPath)
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('chat-tray-' + [guid]::NewGuid().ToString('N'))
. (Join-Path $PSScriptRoot 'agent_chat_ui.ps1') -MailboxRoot $root
function Check($condition,$message) { if (-not $condition) { throw $message } }
function Show-History { $script:journalOpened = $true }
$prior = $env:LED_FORGE_TRAY_RESTART
$menu = $basic = $hostForm = $null
try {
    [Windows.Forms.Application]::EnableVisualStyles()
    $env:LED_FORGE_TRAY_RESTART = ''
    $basic = New-ChatTrayMenu
    Check (-not $basic.Items.ContainsKey('Restart')) 'Unexpected restart action'
    $env:LED_FORGE_TRAY_RESTART = 'fixture'
    $menu = New-ChatTrayMenu
    $names = foreach ($item in $menu.Items) {
        if ($item -is [Windows.Forms.ToolStripSeparator]) { '/' } else { $item.Name }
    }
    Check (($names -join ' ') -ceq 'Compose Journal Recover / Computers Connection Pair / Restart Exit') 'Wrong action groups'
    $hostForm = [Windows.Forms.Form]::new()
    $hostForm.FormBorderStyle = 'None'
    $hostForm.ShowInTaskbar = $false
    $hostForm.BackColor = [Drawing.ColorTranslator]::FromHtml('#EDF2F0')
    $hostForm.ClientSize = [Drawing.Size]::new(600,540)
    $hostForm.StartPosition = 'CenterScreen'
    $hostForm.TopMost = $true
    $hostForm.Show()
    $hostForm.Refresh()
    $point = [Drawing.Point]::new(32,32)
    $key = $menu.GetType().GetMethod('ProcessDialogKey',[Reflection.BindingFlags]'NonPublic,Instance')
    $menu.Show($hostForm,$point)
    Check (-not $menu.Items['Recover'].Enabled) 'Recovery enabled without a failed draft'
    $null = $key.Invoke($menu,@([Windows.Forms.Keys]::Escape))
    Check (-not $menu.Visible) 'Escape did not dismiss the tray menu'
    $failed = [IO.Directory]::CreateDirectory((Join-Path $root 'failed')).FullName
    $draft = Join-Path $failed 'fixture.json'
    [IO.File]::WriteAllText($draft,'{}')
    $menu.Show($hostForm,$point)
    $menu.Items['Compose'].Select()
    [Windows.Forms.Application]::DoEvents()
    Check ($menu.Visible -and $menu.Items['Recover'].Enabled) 'Recovery fixture did not enable action'
    if ($PreviewPath) {
        Start-Sleep -Milliseconds 350
        [Windows.Forms.Application]::DoEvents()
        $image = [Drawing.Bitmap]::new($menu.Width+24,$menu.Height+24)
        $g = [Drawing.Graphics]::FromImage($image)
        try {
            $g.CopyFromScreen($menu.Left-12,$menu.Top-12,0,0,$image.Size)
            $image.Save($PreviewPath,[Drawing.Imaging.ImageFormat]::Png)
        } finally { $g.Dispose(); $image.Dispose() }
    }
    $null = $key.Invoke($menu,@([Windows.Forms.Keys]::Down))
    Check ($menu.Items['Journal'].Selected) 'Down did not select Journal'
    $null = $key.Invoke($menu,@([Windows.Forms.Keys]::Enter))
    Check ($script:journalOpened -and -not $menu.Visible) 'Enter did not invoke Journal'
    'PASS: native tray actions, grouping, optional restart, recovery, arrow/Enter/Escape.'
} finally {
    $env:LED_FORGE_TRAY_RESTART = $prior
    foreach ($control in $menu,$basic,$hostForm) { if ($control) { $control.Dispose() } }
    if ($draft -and [IO.File]::Exists($draft)) { [IO.File]::Delete($draft) }
    if ($failed -and [IO.Directory]::Exists($failed)) { [IO.Directory]::Delete($failed) }
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root) }
}
