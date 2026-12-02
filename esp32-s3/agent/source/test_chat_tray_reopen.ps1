#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('chat-reopen-' + [guid]::NewGuid())
$root = Join-Path $fixture 'mailbox'
[void][IO.Directory]::CreateDirectory($root)
$stop = [Threading.ManualResetEvent]::new($false)
$state = [hashtable]::Synchronized(@{Starts=0; Ends=0; Visible=$false; Exit=$false})
$space = [RunspaceFactory]::CreateRunspace()
$space.ApartmentState = 'STA'
$space.ThreadOptions = 'ReuseThread'
$shell = [PowerShell]::Create()
function Await-State($description,[scriptblock]$predicate) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $predicate)) {
        if ($task.IsCompleted) { [void]$shell.EndInvoke($task); throw "Tray ended before $description" }
        if ($clock.Elapsed.TotalSeconds -gt 20) { throw "Timed out waiting for $description" }
        Start-Sleep -Milliseconds 30
    }
}
try {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $production = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CodexLanAgent\chat'
    $name = Get-ChatOpenEventName $root
    if ((Get-ChatOpenEventName $production) -cne "Local\LedForgeChatOpen-$sid" -or
        $name -ceq (Get-ChatOpenEventName $production)) { throw 'Incorrect event namespace' }

    # A timer on the UI thread observes the actual composer and clicks the real Exit item.
    @'
param($MailboxRoot,$ChatStopEvent,$ChatOpenEvent,[switch]$ShowComposer)
$state.Starts++
$probe = New-Object Windows.Forms.Timer
$probe.Interval = 50
$probe.Add_Tick({
    $state.Visible = $form -and $form.Visible
    if ($state.Exit) {
        $state.Exit = $false
        $menu.Items['Exit'].PerformClick()
    }
})
$probe.Start()
try {
    & (Join-Path $source 'agent_chat_ui.ps1') @PSBoundParameters
} finally { $probe.Dispose(); $state.Visible = $false; $state.Ends++ }
'@ | Set-Content (Join-Path $fixture 'agent_chat_ui.ps1') -Encoding UTF8
    $space.Open()
    $shell.Runspace = $space
    [void]$shell.AddScript({
        param($source,$fixture,$root,$stop,$state)
        $ErrorActionPreference = 'Stop'
        Add-Type -AssemblyName System.Windows.Forms
        . (Join-Path $source 'agent_chat_ipc.ps1')
        Start-ChatTrayRole $fixture $root $stop
    }).AddArgument($PSScriptRoot).AddArgument($fixture).AddArgument($root).AddArgument($stop).AddArgument($state)
    $task = $shell.BeginInvoke()
    Await-State 'initial tray' { $state.Starts -eq 1 }
    $signal = [Threading.EventWaitHandle]::OpenExisting($name,'FullControl')
    $rules = $signal.GetAccessControl().GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])
    if ($rules.Count -ne 1 -or $rules[0].IdentityReference -ne $sid -or
        $rules[0].AccessControlType -ne 'Allow') { throw 'Unexpected event ACL' }
    [void]$signal.Set()
    Await-State 'running composer' { $state.Visible }
    if ($state.Starts -ne 1 -or $signal.WaitOne(0)) { throw 'Live reopen duplicated UI or left event set' }
    $state.Exit = $true
    Await-State 'first Exit' { $state.Ends -eq 1 }
    [void]$signal.Set()
    Await-State 'reconstructed composer' { $state.Starts -eq 2 -and $state.Visible }
    $state.Exit = $true
    Await-State 'second Exit' { $state.Ends -eq 2 }
    [void]$stop.Set()
    if (-not $task.AsyncWaitHandle.WaitOne(3000)) { throw 'Dormant tray failed to stop' }
    [void]$shell.EndInvoke($task)
    if ($state.Starts -ne 2) { throw 'Unexpected reconstruction during shutdown' }
    'Office Chat tray reopen passed'
} finally {
    [void]$stop.Set()
    if ($signal) { $signal.Dispose() }
    $shell.Dispose()
    $space.Dispose()
    $stop.Dispose()
    if ((Split-Path $fixture -Parent) -eq [IO.Path]::GetTempPath().TrimEnd('\')) {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}

