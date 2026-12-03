#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$previousLocal = $env:LOCALAPPDATA
$fixture = Join-Path $env:TEMP ('chat-taskbar-' + [guid]::NewGuid())
$root = Join-Path $fixture 'LED Forge\Codex LAN Agent'
$pins = Join-Path $fixture 'pins'
function Check($condition,$message) { if (-not $condition) { throw $message } }
function New-TestLink($path,$exe,$arguments,$directory) {
    $link = $shell.CreateShortcut($path)
    try {
        $link.TargetPath = $exe
        $link.Arguments = $arguments
        $link.WorkingDirectory = $directory
        $link.Save()
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($link) }
}
function Get-LinkId($path) {
    $folder = $explorer.NameSpace([IO.Path]::GetDirectoryName($path))
    $item = $folder.ParseName([IO.Path]::GetFileName($path))
    try { $item.ExtendedProperty('System.AppUserModel.ID') }
    finally {
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($item)
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($folder)
    }
}
try {
    $env:LOCALAPPDATA = $fixture
    [void][IO.Directory]::CreateDirectory($root)
    [void][IO.Directory]::CreateDirectory($pins)
    foreach ($file in 'agent_update.ps1','agent_chat_ui.ps1','agent_chat_ipc.ps1','agent_chat_peer.ps1','agent_chat_audio.ps1') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $root
    }
    . (Join-Path $root 'agent_update.ps1')
    function Get-AgentChatPinsDirectory { $pins }
    function Get-AgentChatShortcutPath { Join-Path $fixture 'start.lnk' }
    $shell = New-Object -ComObject WScript.Shell
    $explorer = New-Object -ComObject Shell.Application
    $exe = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $arguments = '//B //Nologo "' + (Join-Path $root 'open_office_chat.vbs') + '"'
    $owned = Join-Path $pins 'renamed chat.lnk'
    New-TestLink $owned $exe $arguments $root
    $hashes = @{}
    foreach ($entry in @(
        @('PowerShell.lnk',(Join-Path $PSHOME 'powershell.exe'),'',$root),
        @('wscript.lnk',$exe,'',$root),
        @('other directory.lnk',$exe,$arguments,$fixture)
    )) {
        $path = Join-Path $pins $entry[0]
        New-TestLink $path $entry[1] $entry[2] $entry[3]
        $hashes[$path] = (Get-FileHash -LiteralPath $path).Hash
    }
    Sync-AgentChatShortcut $root
    Sync-AgentChatShortcut $root
    foreach ($path in @((Get-AgentChatShortcutPath),$owned)) {
        Check ((Get-LinkId $path) -ceq 'LEDForge.OfficeChat') "Incorrect shortcut ID on $path"
    }
    $link = $shell.CreateShortcut($owned)
    try {
        Check (($link.IconLocation -replace ',\s*0$',',0') -ieq ((Join-Path $root 'office-chat.ico') + ',0')) 'Stale pin icon'
        Check ($link.TargetPath -ieq $exe -and $link.Arguments -ceq $arguments) 'Pin launch route changed'
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($link) }
    foreach ($path in $hashes.Keys) {
        Check ((Get-FileHash -LiteralPath $path).Hash -eq $hashes[$path]) "Modified foreign pin $path"
    }
    . (Join-Path $root 'agent_chat_ui.ps1') -MailboxRoot (Join-Path $fixture 'mailbox')
    Initialize-Mailbox
    New-ChatWindow
    Open-ChatWindow
    $expected = @{2=('"' + $exe + '" ' + $arguments);3=((Join-Path $root 'office-chat.ico') + ',0');4=$form.Text;5='LEDForge.OfficeChat'}
    $recreate = [Windows.Forms.Control].GetMethod('RecreateHandle',[Reflection.BindingFlags]'Instance,NonPublic')
    foreach ($iteration in 1,2) {
        if ($iteration -eq 2) { $recreate.Invoke($form,@()) }
        foreach ($id in $expected.Keys) {
            Check ([LedForge.OfficeChatTaskbar]::ReadWindow($form.Handle,$id) -ceq $expected[$id]) "Wrong window property $id"
        }
    }
    # Execute the command Windows read from the HWND. Only the fixture handles the request.
    Set-Content -LiteralPath (Join-Path $root 'start_agent_supervisor.ps1') -Encoding UTF8 -Value @(
        'param([switch]$OpenOfficeChat)'
        'if (-not $OpenOfficeChat) { exit 1 }'
        '[IO.File]::WriteAllText((Join-Path $PSScriptRoot "open.received"),"ok")'
    )
    $relaunch = [LedForge.OfficeChatTaskbar]::ReadWindow($form.Handle,2)
    Check ($shell.Run($relaunch,0,$true) -eq 0 -and [IO.File]::Exists((Join-Path $root 'open.received'))) 'HWND relaunch failed to request chat'
    [Windows.Forms.Application]::DoEvents()
    $other = [Windows.Forms.Form]::new()
    $other.Show()
    [void]$other.Focus()
    $canActivate = [Windows.Forms.Form]::ActiveForm -eq $other
    $form.WindowState = "Minimized"
    $form.Hide()
    $handle = $form.Handle
    Open-ChatWindow
    [Windows.Forms.Application]::DoEvents()
    Check ($form.Visible -and $form.WindowState -eq "Normal" -and $form.Handle -eq $handle) "Failed to restore existing composer. Visible=$($form.Visible) state=$($form.WindowState) HWND=$($form.Handle) expected=$handle"
    if ($canActivate) {
        Check ([Windows.Forms.Form]::ActiveForm -eq $form) "Activation did not return to the composer"
    } else { Write-Output "Foreground focus check unavailable in this session" }

    Check (-not [LedForge.OfficeChatTaskbar]::ReadWindow($other.Handle,5)) 'Unexpected ID on unrelated window'
    Sync-AgentChatShortcut $root -Remove
    Check ([IO.File]::Exists($owned)) 'Uninstall removed a user pin'
    'PASS Office Chat taskbar association'
} finally {
    foreach ($window in $form,$other) { if ($window) { $window.Dispose() } }
    foreach ($com in $shell,$explorer) { if ($com) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($com) } }
    $env:LOCALAPPDATA = $previousLocal
    if ((Split-Path $fixture -Parent) -eq $env:TEMP -and (Split-Path $fixture -Leaf) -match '^chat-taskbar-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
