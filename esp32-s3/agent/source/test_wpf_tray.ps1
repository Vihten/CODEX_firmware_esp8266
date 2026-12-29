#requires -Version 5.1
param([string]$TestExe)
$ErrorActionPreference='Stop'
if (!$TestExe) {
    $stage=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('wpf-tray-'+[guid]::NewGuid()))).FullName
    try {
        & (Join-Path $PSScriptRoot 'wpf/build.ps1') -OutputDirectory $stage
        $wrapper=[IO.File]::ReadAllText((Join-Path $stage 'agent_chat_ui.ps1'))
        $encoded=[regex]::Match($wrapper, '\$packedExe = ''([A-Za-z0-9+/=]+)''').Groups[1].Value
        if (!$encoded) {throw 'Missing packed WPF executable'}
        $exe=Join-Path $stage 'OfficeChat.exe'
        [IO.File]::WriteAllBytes($exe,[Convert]::FromBase64String($encoded))
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -TestExe $exe
        if ($LASTEXITCODE) {throw "Tray test failed ($LASTEXITCODE)"}
    } finally {
        [IO.Directory]::Delete($stage,$true)
    }
    return
}

Add-Type -AssemblyName PresentationFramework,System.Windows.Forms,System.Drawing
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$mailbox=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('tray-mailbox-'+[guid]::NewGuid()))).FullName
$app.Root=$mailbox
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
function Field($name) {$type.GetField($name,$flags).GetValue($app)}
function Invoke-Tray($name,[object[]]$parameters=@()) {$type.GetMethod($name,$flags).Invoke($app,$parameters)}
function Check($condition,$reason) {if(!$condition){throw $reason}}
function Pixels($icon) {
    $bitmap=$icon.ToBitmap()
    $stream=[IO.MemoryStream]::new()
    try {
        $bitmap.Save($stream,[Drawing.Imaging.ImageFormat]::Png)
        [Convert]::ToBase64String($stream.ToArray())
    } finally {$bitmap.Dispose();$stream.Dispose()}
}
$rs=[RunspaceFactory]::CreateRunspace()
$rs.Open()
$ps=[PowerShell]::Create()
try {
    $type.GetField('backend',$flags).SetValue($app,$rs)
    $rs.SessionStateProxy.SetVariable('InstallDirectory',$PSScriptRoot)
    $rs.SessionStateProxy.SetVariable('MailboxRoot',$mailbox)
    $ps.Runspace=$rs
    [void]$ps.AddScript({
        $ErrorActionPreference='Stop'
        . (Join-Path $InstallDirectory 'agent_chat_ui.ps1') -MailboxRoot $MailboxRoot
        . (Join-Path $InstallDirectory 'wpf/Bridge.ps1')
        Initialize-ChatMailbox $MailboxRoot
    },$false).Invoke()
    if($ps.HadErrors){throw ($ps.Streams.Error -join [Environment]::NewLine)}
    foreach($gated in $false,$true) {
        $env:LED_FORGE_TRAY_UPDATE=$env:LED_FORGE_TRAY_RESTART=if($gated){'fixture'}else{''}
        Invoke-Tray 'BuildTray'
        $tray=Field 'tray'
        $menu=$tray.ContextMenuStrip
        try {
            Check (($menu.Items.Name -join '/') -eq 'Compose/More') 'Unexpected primary menu'
            Check ($menu.Items[0].Text -ceq 'Відкрити чат' -and $menu.Items[1].Text -ceq 'Додатково') 'Tray labels changed'
            $extra=$menu.Items['More'].DropDownItems
            $actions=@($extra | Where-Object {$_ -is [Windows.Forms.ToolStripMenuItem]})
            $expected=if($gated){'LimitPanel/AirDropSettings/Connection/UpdateCheck/Restart/Exit'}else{'LimitPanel/AirDropSettings/Connection/Exit'}
            Check ($extra['AirDropSettings'].DropDownItems['EdgeDrop'] -and $extra['AirDropSettings'].DropDownItems['AirDropSpeed']) 'Missing nested settings'
            Check (($actions.Name -join '/') -ceq $expected) 'Unexpected advanced actions'
            $base=Pixels $tray.Icon
            Invoke-Tray 'SetTrayUnread' @(1)
            $one=Pixels $tray.Icon
            Invoke-Tray 'SetTrayUnread' @(2)
            Check ($base -cne $one -and $one -cne (Pixels $tray.Icon)) 'Unread badge does not show distinct counts'
            Invoke-Tray 'SetTrayUnread' @(100)
            $capped=$tray.Icon
            Invoke-Tray 'SetTrayUnread' @(101)
            Check ([object]::ReferenceEquals($capped,$tray.Icon) -and $tray.Text.EndsWith('(101)')) 'Overflow badge or exact tooltip count failed'
            Invoke-Tray 'SetTrayUnread' @(0)
            Check ((Pixels $tray.Icon) -ceq $base -and $tray.Text -ceq 'Офісний чат') 'Read state did not restore app icon'
            $extra['Connection'].PerformClick()
            $window=Field 'networkWindow'
            $tabs=Field 'networkTabs'
            Check ($window.IsVisible -and $window.Title -ceq 'Мережа і діагностика' -and $tabs.SelectedIndex -eq 0) 'Missing network tab'
            Invoke-Tray 'ShowDiagnostics' @('')
            [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{},'Background')
            Check ([object]::ReferenceEquals($window,(Field 'networkWindow')) -and $tabs.SelectedIndex -eq 1) 'Diagnostics opened a separate window'
            Check ([IO.File]::Exists((Join-Path $mailbox 'diagnostics-active'))) 'Visible diagnostics did not request a report'
            $window.Close()
            if($gated) {
                foreach($folder in 'read','unread'){[void][IO.Directory]::CreateDirectory((Join-Path $mailbox $folder))}
                $id=[guid]::NewGuid().ToString()
                [IO.File]::WriteAllText((Join-Path $mailbox "unread/$id.json"),'{}')
                Invoke-Tray 'RefreshTray'
                Check ($tray.Text.EndsWith('(1)')) 'Polling omitted persisted unread marker'
                $mouse=[Windows.Forms.MouseEventArgs]::new('Left',1,0,0,0)
                $tray.GetType().GetMethod('OnMouseClick',$flags).Invoke($tray,@($mouse))
                $chat=Field 'composerWindow'
                Check ($chat.IsVisible -and (Field 'threadPane').IsVisible) 'Unread tray click did not open the conversations'
                $chat.Hide()
                $menu.Items['Compose'].PerformClick()
                Check ([object]::ReferenceEquals($chat,(Field 'composerWindow')) -and $chat.IsVisible) 'Open chat did not reuse unified window'
                $chat.Hide()
                [IO.File]::WriteAllText((Join-Path $mailbox "read/$id.json"),'{}')
                $deadline=[datetime]::UtcNow.AddSeconds(6)
                do {
                    [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{},'Background')
                    Invoke-Tray 'RefreshTray'
                    if($tray.Text -ceq 'Офісний чат'){break}
                    Start-Sleep -Milliseconds 25
                } while([datetime]::UtcNow -lt $deadline)
                Check ($tray.Text -ceq 'Офісний чат') 'Polling did not clear badge after read'
                $app.SaveOnExit()
            }
        } finally {
            if(Field 'networkWindow'){(Field 'networkWindow').Close()}
            $tray.Dispose()
            $menu.Dispose()
            (Field 'appIcon').Dispose()
        }
    }
    Check ($type::FormatTransferProgress(52428800,104857600,0) -ceq '50 / 100 МБ') 'Mismatched size units'
    Check ($type::FormatTransferProgress(52428800,104857600,1048576) -ceq '50 / 100 МБ · 1 МБ/с · ~50 с') 'Size and speed must share the binary divisor'
    Check ($type::FormatTransferProgress(512,1023,1023) -ceq '512 / 1023 Б · 1023 Б/с · ~1 с') 'Promoted units below 1024 bytes'
    Check ($type::FormatTransferProgress(256,1024,256) -ceq '0,25 / 1 КБ · 256 Б/с · ~3 с') 'Progress lost speed, ETA or locale'
    Check ($type::FormatTransferProgress(1025,1024,[double]::NaN) -ceq '1 / 1 КБ') 'Invalid progress bounds'
    'PASS WPF tray menus, counted icons, combined network diagnostics and transfer formatting'
} finally {
    $ps.Dispose()
    $rs.Dispose()
    [IO.Directory]::Delete($mailbox,$true)
}
