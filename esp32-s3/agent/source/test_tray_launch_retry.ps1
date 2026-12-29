#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('tray-retry-' + [guid]::NewGuid().ToString('N'))
$stop = [Threading.ManualResetEvent]::new($false)
$script:attempts = 0
$script:logs = @()
function Write-ChatDiagnosticLog($Context,[string]$Message) { $script:logs += $Message }
function Get-OfficeChatScript {
    {
        param($MailboxRoot,$ChatStopEvent,$ChatOpenEvent,[switch]$ShowComposer)
        $script:attempts++
        if ($script:attempts -eq 1) {
            [void]$ChatOpenEvent.Set()
            throw 'transient launch error, private details'
        }
        $script:reopened = $ShowComposer.IsPresent
        [void]$ChatStopEvent.Set()
    }
}
try {
    Start-ChatTrayRole $PSScriptRoot $root $stop
    if ($script:attempts -ne 2 -or !$script:reopened -or $script:logs.Count -ne 1 -or
        $script:logs[0] -notmatch 'tray startup failed' -or $script:logs[0] -match 'private details') {
        throw 'Tray retry did not preserve activation or log a sanitized error'
    }
    'PASS transient tray failure, immediate shortcut retry, safe log and stop'
} finally { $stop.Dispose() }
