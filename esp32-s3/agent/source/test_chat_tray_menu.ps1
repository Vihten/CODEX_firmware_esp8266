#requires -Version 5.1
param([string]$PreviewPath)
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('chat-tray-' + [guid]::NewGuid().ToString('N'))
. (Join-Path $PSScriptRoot 'agent_chat_ui.ps1') -MailboxRoot $root
function Check($condition,$message) { if (-not $condition) { throw $message } }
function Show-History { $script:journalOpened = $true }
$prior = $env:LED_FORGE_TRAY_RESTART
$priorUpdate = $env:LED_FORGE_TRAY_UPDATE
function Get-LocalAgentUpdateStatus([switch]$Request) { if ($Request) { return 1 }; return $script:checkResult }
$menu = $basic = $hostForm = $null
try {
    [Windows.Forms.Application]::EnableVisualStyles()
    $env:LED_FORGE_TRAY_RESTART = ''
    $env:LED_FORGE_TRAY_UPDATE = ''
    $basic = New-ChatTrayMenu
    Check (-not $basic.Items.ContainsKey('Restart')) 'Unexpected restart action'
    Check (-not $basic.Items.ContainsKey('UpdateCheck')) 'Unexpected update action'
    $env:LED_FORGE_TRAY_RESTART = 'fixture'
    $env:LED_FORGE_TRAY_UPDATE = 'fixture'
    $menu = New-ChatTrayMenu
    $names = foreach ($item in $menu.Items) {
        if ($item -is [Windows.Forms.ToolStripSeparator]) { '/' } else { $item.Name }
    }
    Check (($names -join ' ') -ceq 'Compose Journal Recover / Computers Connection Pair / UpdateCheck Restart Exit') 'Wrong action groups'
    $update = $menu.Items['UpdateCheck']
    foreach ($script:checkResult in @(3,4,5,6,7,8,-1)) {
        $update.PerformClick()
        Check (-not $update.Enabled -and $update.Tag) 'Repeated check allowed while pending'
        Update-TrayCheckFeedback $update $null
        Check ($update.Enabled -and -not $update.Tag -and $update.ToolTipText -and $update.AccessibleDescription -ceq $update.ToolTipText) 'Missing completion feedback'
        if ($script:checkResult -eq 6) { Check ($update.ToolTipText.Contains('Windows-хаб')) 'Missing hub policy feedback' }
    }
    $update.PerformClick()
    $script:checkResult = 2
    $update.Tag = @{Elapsed=@{TotalSeconds=91}}
    Update-TrayCheckFeedback $update $null
    Check ($update.Enabled -and -not $update.Tag) 'Unresponsive supervisor left check disabled'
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
    # A real mouse move during DoEvents or preview capture can change the selection.
    $menu.Items['Compose'].Select()
    $null = $key.Invoke($menu,@([Windows.Forms.Keys]::Down))
    Check ($menu.Items['Journal'].Selected) 'Down did not select Journal'
    $null = $key.Invoke($menu,@([Windows.Forms.Keys]::Enter))
    Check ($script:journalOpened -and -not $menu.Visible) 'Enter did not invoke Journal'
    'PASS: native tray actions, grouping, update-check feedback, optional restart, recovery, arrow/Enter/Escape.'
} finally {
    $env:LED_FORGE_TRAY_RESTART = $prior
    $env:LED_FORGE_TRAY_UPDATE = $priorUpdate
    foreach ($control in $menu,$basic,$hostForm) { if ($control) { $control.Dispose() } }
    if ($draft -and [IO.File]::Exists($draft)) { [IO.File]::Delete($draft) }
    if ($failed -and [IO.Directory]::Exists($failed)) { [IO.Directory]::Delete($failed) }
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root) }
}
