#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_chat_ipc.ps1)
. (Join-Path $PSScriptRoot agent_chat_ui.ps1)

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ChatDpiProbe {
    [DllImport("user32.dll")] public static extern IntPtr GetThreadDpiAwarenessContext();
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr mode);
    [DllImport("user32.dll")] public static extern IntPtr GetWindowDpiAwarenessContext(IntPtr window);
    [DllImport("user32.dll")] public static extern bool AreDpiAwarenessContextsEqual(IntPtr a, IntPtr b);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
}
'@
function Assert-Context($actual,$expected) {
    if (-not [ChatDpiProbe]::AreDpiAwarenessContextsEqual($actual,[IntPtr]$expected)) {
        throw "Unexpected DPI context $actual (expected $expected)"
    }
}
function Get-ChatEndpoint { @{Device='00000001';Base='http://localhost'} }
function Get-ChatSecret { return ,(New-Object byte[] 32) }

$original = [ChatDpiProbe]::GetThreadDpiAwarenessContext()
foreach ($known in -1,-2,-3,-4,-5) {
    if ([ChatDpiProbe]::AreDpiAwarenessContextsEqual($original,[IntPtr]$known)) {
        Write-Host "Windows PowerShell $($PSVersionTable.PSVersion) initial DPI context $known"
    }
}
$override = [ChatDpiProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
if ($override -eq [IntPtr]::Zero) { throw 'Per-monitor v2 required for the native-monitor fixture' }
try {
    foreach ($screen in [Windows.Forms.Screen]::AllScreens) {
        $probe = [Windows.Forms.Form]::new()
        try {
            $probe.StartPosition = 'Manual'
            $probe.Location = $screen.WorkingArea.Location
            $nativeDpi = [ChatDpiProbe]::GetDpiForWindow($probe.Handle)
            Write-Host "$($screen.DeviceName) native DPI $nativeDpi"
        } finally { $probe.Dispose() }
    }
    foreach ($mode in -1,-2,-3,-4,-5) {
        [void][ChatDpiProbe]::SetThreadDpiAwarenessContext([IntPtr]$mode)
        $expected = if ($mode -eq -1) { -5 } else { $mode }
        $scope = [OfficeChatDpi]::Enter()
        try {
            if (($mode -eq -1) -ne ($scope -ne [IntPtr]::Zero)) { throw "Unexpected DPI override for $mode" }
            Assert-Context ([ChatDpiProbe]::GetThreadDpiAwarenessContext()) $expected
            New-ChatWindow
            try {
                Assert-Context ([ChatDpiProbe]::GetWindowDpiAwarenessContext($form.Handle)) $expected
                Set-ComposerMode $true
                $size = $form.ClientSize
                $fontSize = $draft.Font.SizeInPoints
                Set-ComposerMode $false
                Set-ComposerMode $true
                if ($form.ClientSize -ne $size -or $draft.Font.SizeInPoints -ne $fontSize) { throw 'Composer scale drift' }
            } finally { $form.Dispose() }
        } finally { [OfficeChatDpi]::Restore($scope) }
        Assert-Context ([ChatDpiProbe]::GetThreadDpiAwarenessContext()) $mode
    }

    [void][ChatDpiProbe]::SetThreadDpiAwarenessContext([IntPtr](-2))
    $observed = @{}
    $closer = [Windows.Forms.Timer]::new()
    $closer.Interval = 100
    $closer.Add_Tick({
        foreach ($window in @([Windows.Forms.Application]::OpenForms)) {
            if ($window.Modal) {
                $observed.context = [ChatDpiProbe]::GetWindowDpiAwarenessContext($window.Handle)
                $window.Close()
            }
        }
    })
    try {
        $closer.Start()
        Show-AgentChatPairing $env:TEMP 'unused'
    } finally { $closer.Dispose() }
    Assert-Context $observed.context (-2)
    Assert-Context ([ChatDpiProbe]::GetThreadDpiAwarenessContext()) (-2)

    [void][ChatDpiProbe]::SetThreadDpiAwarenessContext([IntPtr](-1))
    $mailbox = Join-Path ([IO.Path]::GetTempPath()) ('chat-dpi-' + [guid]::NewGuid())
    $stop = [Threading.ManualResetEvent]::new($true)
    try {
        [IO.File]::WriteAllText($mailbox,'fixture')
        $failed = $false
        try { & (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $mailbox -ChatStopEvent $stop }
        catch { $failed = $true }
        finally { [IO.File]::Delete($mailbox) }
        if (-not $failed) { throw 'Expected invalid mailbox startup failure' }
        Assert-Context ([ChatDpiProbe]::GetThreadDpiAwarenessContext()) (-1)
        & (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $mailbox -ChatStopEvent $stop
        Assert-Context ([ChatDpiProbe]::GetThreadDpiAwarenessContext()) (-1)
    } finally {
        $stop.Dispose()
        if (Test-Path -LiteralPath $mailbox) {
            # The tray creates three empty directories in this unique fixture.
            foreach ($sub in 'inbox','outbox','seen') { [IO.Directory]::Delete((Join-Path $mailbox $sub)) }
            [IO.Directory]::Delete($mailbox)
        }
    }
} finally { [void][ChatDpiProbe]::SetThreadDpiAwarenessContext($override) }
Assert-Context ([ChatDpiProbe]::GetThreadDpiAwarenessContext()) $original
Write-Host 'UI-thread DPI tests passed.'
