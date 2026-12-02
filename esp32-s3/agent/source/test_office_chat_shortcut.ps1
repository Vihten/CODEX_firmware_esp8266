$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
function Assert($condition, $message) { if (-not $condition) { throw $message } }

$previous = $env:LOCALAPPDATA
$temp = Join-Path $env:TEMP ('office-chat-' + [guid]::NewGuid())
$env:LOCALAPPDATA = $temp
$root = Join-Path $temp 'LED Forge\Codex LAN Agent'
$id = [guid]::NewGuid().ToString('N')
$clicks = @()
function Click-ChatShortcut {
    $info = [Diagnostics.ProcessStartInfo]::new($path)
    $info.UseShellExecute = $true
    [Diagnostics.Process]::Start($info)
}
function Wait-Click($process) {
    Assert ($process.WaitForExit(45000) -and $process.ExitCode -eq 0) 'Shortcut launch failed'
}
function Wait-File($file) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not [IO.File]::Exists($file)) {
        if ($clock.Elapsed.TotalSeconds -gt 10) { throw "Timed out waiting for $file" }
        Start-Sleep -Milliseconds 50
    }
}

try {
    [void][IO.Directory]::CreateDirectory($root)
    $filename = [IO.Path]::GetFileName((Get-AgentChatShortcutPath))
    Assert ($filename -ceq 'Офісний чат.lnk') 'Incorrect shortcut name'
    function Get-AgentChatShortcutPath { Join-Path $temp $filename }
    Copy-Item (Join-Path $PSScriptRoot 'agent_update.ps1'), (Join-Path $PSScriptRoot 'start_agent_supervisor.ps1') $root
    Sync-AgentChatShortcut $root
    Sync-AgentChatShortcut $root
    $path = Get-AgentChatShortcutPath
    $launcher = Join-Path $root 'open_office_chat.vbs'
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($path)
    $iconPath = Join-Path $root 'office-chat.ico'
    $savedBytes = [IO.File]::ReadAllBytes($iconPath)
    Assert ([BitConverter]::ToUInt16($savedBytes,2) -eq 1 -and [BitConverter]::ToUInt16($savedBytes,4) -eq 10) 'Missing multi-size chat icon'
    Assert (($link.IconLocation -replace ',\s*0$',',0') -ieq "$iconPath,0") 'Incorrect shortcut icon'
    $link.IconLocation = "$env:SystemRoot\System32\wscript.exe,0"
    $link.Save()
    Sync-AgentChatShortcut $root
    [void][Runtime.InteropServices.Marshal]::ReleaseComObject($link)
    $link = $shell.CreateShortcut($path)
    Assert (($link.IconLocation -replace ',\s*0$',',0') -ieq "$iconPath,0") 'Existing shortcut did not migrate'

    Assert ($link.TargetPath -ieq (Join-Path $env:SystemRoot 'System32\wscript.exe')) 'Shortcut must use GUI subsystem'
    Assert ($link.Arguments -ceq ('//B //Nologo "' + $launcher + '"') -and $link.WorkingDirectory -ieq $root) 'Incorrect owned shortcut arguments or directory'

    # Give only the fixture copies private kernel object names. A developer can
    # run this with a real worker open, even under the same SID and session.
    $helperPath = Join-Path $root 'agent_update.ps1'
    $helper = [IO.File]::ReadAllText($helperPath)
    Assert ($helper.Contains('"Local\LedForgeChatOpen-$sid"')) 'Worker event contract changed'
    $helper = $helper.Replace('Local\LedForgeChat', "Local\$id-Chat").Replace('Local\LEDForgeCodexLanAgent', "Local\$id-Agent")
    [IO.File]::WriteAllText($helperPath, $helper, [Text.Encoding]::UTF8)
    $supervisor = Join-Path $root 'start_agent_supervisor.ps1'
    $source = [IO.File]::ReadAllText($supervisor)
    $fixture = @'
[IO.File]::WriteAllText((Join-Path $PSScriptRoot "$PID.start"), '')
Start-Sleep -Seconds 17
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$workerMutex = [Threading.Mutex]::new($true, 'Local\TESTID-Agent')
$event = [Threading.EventWaitHandle]::new($false, 'AutoReset', "Local\TESTID-ChatOpen-$sid")
try {
    $sequence = 0
    $life = [Diagnostics.Stopwatch]::StartNew()
    while ($life.Elapsed.TotalSeconds -lt 45 -and -not [IO.File]::Exists((Join-Path $PSScriptRoot 'stop'))) {
        if ($event.WaitOne(100)) {
            $sequence++
            [IO.File]::WriteAllText((Join-Path $PSScriptRoot "signal-$sequence"), '')
        }
    }
} finally { $event.Dispose(); $workerMutex.Dispose() }
exit 0
'@
    # Keep the real -OpenOfficeChat branch and replace only normal worker startup.
    $offset = $source.IndexOf('$worker = Join-Path')
    Assert ($offset -gt $source.IndexOf('if ($OpenOfficeChat)')) 'Missing launcher entry point'
    [IO.File]::WriteAllText($supervisor, $source.Substring(0, $offset) + $fixture.Replace('TESTID', $id))
    Write-AgentGuiLauncher $root ('-NoProfile -ExecutionPolicy Bypass -File "' + $supervisor + '"')
    $clicks += Click-ChatShortcut
    $clicks += Click-ChatShortcut
    foreach ($click in $clicks) { Wait-Click $click }
    $first = Join-Path $root 'signal-1'
    Wait-File $first
    # AutoReset may coalesce simultaneous clicks. Verify the next warm click
    # independently after the first pair has completed and been consumed.
    $quiet = Join-Path $root 'signal-2'
    Start-Sleep -Milliseconds 300
    $next = if ([IO.File]::Exists($quiet)) { 'signal-3' } else { 'signal-2' }
    $clicks += Click-ChatShortcut
    Wait-Click $clicks[-1]
    Wait-File (Join-Path $root $next)
    Assert (@(Get-ChildItem -LiteralPath $root -Filter '*.start').Count -eq 1) 'Repeat click launched another startup route'
    [IO.File]::WriteAllText((Join-Path $root 'stop'), '')

    Sync-AgentChatShortcut $root -Remove
    Assert (-not ((Test-Path $path) -or (Test-Path $launcher))) 'Owned files survived removal'
    Sync-AgentChatShortcut $root
    foreach ($field in @('TargetPath', 'Arguments', 'WorkingDirectory', 'Launcher')) {
        if ($field -eq 'Launcher') {
            [IO.File]::WriteAllText($launcher, 'foreign launcher')
            $foreign = $launcher
            $owned = $path
        } else {
            $values = @{TargetPath=(Join-Path $env:SystemRoot 'System32\cscript.exe'); Arguments='//foreign'; WorkingDirectory=$temp}
            $link.$field = $values[$field]
            $link.Save()
            $foreign = $path
            $owned = $launcher
        }
        $hash = (Get-FileHash -LiteralPath $foreign).Hash
        $rejected = $false
        try { Sync-AgentChatShortcut $root } catch { $rejected = $true }
        Assert $rejected "Accepted foreign $field"
        Sync-AgentChatShortcut $root -Remove
        Assert ((Get-FileHash -LiteralPath $foreign).Hash -eq $hash) "Modified foreign $field"
        Assert (-not [IO.File]::Exists($owned)) "Failed to remove owned counterpart for $field"
        [IO.File]::Delete($foreign)
        Sync-AgentChatShortcut $root
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($link)
        $link = $shell.CreateShortcut($path)
    }

    # Measure the production deadline against a singleton that never becomes ready.
    . $helperPath
    function Test-AgentChatSingleton { return $true }
    function Start-AgentInstalledChatRoute { throw 'Unexpected second startup' }
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    Assert (-not (Open-AgentOfficeChat $root)) 'Missing event should time out'
    Assert ($elapsed.Elapsed.TotalSeconds -ge 89 -and $elapsed.Elapsed.TotalSeconds -lt 100) 'Unexpected cold-start deadline'
    'PASS office chat shortcut'
} finally {
    if ($link) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($link) }
    if ($shell) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
    foreach ($click in $clicks) { if ($click) { $click.Dispose() } }
    $env:LOCALAPPDATA = $previous
    if ((Split-Path $temp -Parent) -eq $env:TEMP -and (Split-Path $temp -Leaf) -match '^office-chat-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $temp -Recurse -Force
    }
}
