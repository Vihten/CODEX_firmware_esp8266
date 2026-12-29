#requires -Version 5.1
param([string]$Builder)
if (!$Builder) {
    $Builder=Join-Path $PSScriptRoot 'tool/build_agent_release.ps1'
    if (!(Test-Path -LiteralPath $Builder -PathType Leaf)) { $Builder=Join-Path $PSScriptRoot '../../tool/build_agent_release.ps1' }
}
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class OfficeChatFixtureMenu {
    delegate bool EnumProc(IntPtr h,IntPtr p);
    [DllImport("user32")] static extern bool EnumWindows(EnumProc cb,IntPtr p);
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr h,out int pid);
    [DllImport("user32",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h,StringBuilder name,int max);
    [DllImport("user32")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32")] static extern bool PostMessage(IntPtr h,uint msg,IntPtr w,IntPtr l);
    [StructLayout(LayoutKind.Sequential)] struct Point { public int x,y; }
    [DllImport("user32")] static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32")] static extern bool ScreenToClient(IntPtr hwnd, ref Point point);
    public static bool Click(int process,int x,int y) {
        var pt=new Point {x=x,y=y};
        IntPtr h=WindowFromPoint(pt);
        int pid; GetWindowThreadProcessId(h,out pid);
        if(pid!=process || !ScreenToClient(h,ref pt)) return false;
        IntPtr position=(IntPtr)((pt.y<<16)|(pt.x&0xffff));
        PostMessage(h,0x201,(IntPtr)1,position);
        return PostMessage(h,0x202,IntPtr.Zero,position);
    }
    public static int Visible(int process) {
        int n=0;
        EnumWindows(delegate(IntPtr h,IntPtr p) {int pid;GetWindowThreadProcessId(h,out pid);
            if(pid==process && IsWindowVisible(h)) n++;return true;},IntPtr.Zero);
        return n;
    }
    public static void Open(int process) {
        EnumWindows(delegate(IntPtr h,IntPtr p) {
            int pid; GetWindowThreadProcessId(h,out pid);
            if(pid==process) {
                var name=new StringBuilder(256); GetClassName(h,name,256);
                if(name.ToString().StartsWith("WindowsForms10.Window"))
                    PostMessage(h,0x800,IntPtr.Zero,(IntPtr)0x205);
            }
            return true;
        },IntPtr.Zero);
    }
}
'@
$base=[IO.Path]::GetTempPath().TrimEnd('\')
$fixture=Join-Path $base ('wpf-life-'+[guid]::NewGuid().ToString('N'))
$install=Join-Path $fixture "clean install ' Ж"
$mailbox=Join-Path $fixture 'mailbox'
$release=Join-Path $fixture 'signed'
$publisher=Join-Path $fixture 'publisher'
$driver=$null
$stop=$null
function Await-Value($description,[scriptblock]$check) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $value=& $check
        if ($value) {return $value}
        if ($driver -and $driver.HasExited) {throw "Wrapper exited $($driver.ExitCode) before $description"}
        Start-Sleep -Milliseconds 100
    } while ($clock.Elapsed.TotalSeconds -lt 35)
    throw "Timed out waiting for $description"
}
function Get-FixtureChild {
    Get-Process OfficeChat -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($mailbox+'\',[StringComparison]::OrdinalIgnoreCase) }
}
function Find-Control($processId,$property,$value) {
    $pidFilter=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,$processId)
    $filter=[Windows.Automation.PropertyCondition]::new($property,$value)
    foreach($window in [Windows.Automation.AutomationElement]::RootElement.FindAll('Children',$pidFilter)) {
        try { $found=$window.FindFirst('Subtree',$filter); if($found -and !$found.Current.IsOffscreen){return $found} }
        catch [Windows.Automation.ElementNotAvailableException] {}
    }
}
function Wait-ChatWindow($child) {
    Await-Value 'visible conversations and broadcast navigation' { Find-Control $child.Id ([Windows.Automation.AutomationElement]::AutomationIdProperty) 'NewBroadcast' }
}
try {
    foreach($dir in $install,$publisher){[void][IO.Directory]::CreateDirectory($dir)}
    $rsa=[Security.Cryptography.RSACryptoServiceProvider]::new(2048);$rsa.PersistKeyInCsp=$false
    try {[IO.File]::WriteAllText((Join-Path $publisher 'agent-update-private.xml'),$rsa.ToXmlString($true))} finally {$rsa.Dispose()}
    & $Builder -Version 20261203000101 -PublisherDirectory $publisher -OutputDirectory $release
    $package=Test-AgentPackage $release $release 0
    if ($package.Files.Count -ne 10 -or $package.Files.Count -ne @(Get-AgentCodeFiles).Count) {throw 'Release entry set changed'}
    foreach($name in Get-AgentCodeFiles){[IO.File]::WriteAllBytes((Join-Path $install $name),$package.Files[$name])}
    if([IO.File]::ReadAllText((Join-Path $install 'agent_chat_ui.ps1')).Contains('@@OFFICE_CHAT_EXE@@')){throw 'Unpacked wrapper was signed'}
    $signalName='Local\OfficeChatFixtureStop-'+[guid]::NewGuid().ToString('N')
    $stop=[Threading.EventWaitHandle]::new($false,'ManualReset',$signalName)
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $driverPath=Join-Path $fixture 'host.ps1'
    [IO.File]::WriteAllText($driverPath,@'
$ErrorActionPreference='Stop'
if ($PSVersionTable.PSVersion.Major -ne 5) {throw 'Windows PowerShell 5.1 required'}
. (Join-Path $env:OFFICECHAT_FIXTURE_INSTALL 'agent_chat_ipc.ps1')
$stop=[Threading.EventWaitHandle]::OpenExisting($env:OFFICECHAT_FIXTURE_STOP)
try {Start-ChatTrayRole $env:OFFICECHAT_FIXTURE_INSTALL $env:OFFICECHAT_FIXTURE_ROOT $stop} finally {$stop.Dispose()}
'@)
    $info.Arguments='-NoProfile -STA -ExecutionPolicy Bypass -File "'+$driverPath+'"'
    $info.UseShellExecute=$false;$info.CreateNoWindow=$true
    $info.EnvironmentVariables['OFFICECHAT_FIXTURE_INSTALL']=$install
    $info.EnvironmentVariables['OFFICECHAT_FIXTURE_ROOT']=$mailbox
    $info.EnvironmentVariables['OFFICECHAT_FIXTURE_STOP']=$signalName
    $healthName='Local\LEDForgeTrayHealth-'+[guid]::NewGuid().ToString('N')
    $uiHealth=[Threading.EventWaitHandle]::new($false,'AutoReset',$healthName)
    $info.EnvironmentVariables['LED_FORGE_TRAY_HEALTH']=$healthName
    $since=[datetime]::UtcNow
    $driver=[Diagnostics.Process]::Start($info)
    $first=Await-Value 'initial standalone process' {Get-FixtureChild}
    $null=$first.Handle # Keep a query handle across exit for Get-Process on Windows PowerShell 5.1.
    . (Join-Path $install 'agent_chat_ipc.ps1')
    $open=[Threading.EventWaitHandle]::OpenExisting((Get-ChatOpenEventName $mailbox))
    try {
        Confirm-AgentChatWindow $mailbox (Get-ChatOpenEventName $mailbox) $since 35000
        $editor=Wait-ChatWindow $first
        if (!$uiHealth.WaitOne(6000) -or !$uiHealth.WaitOne(6000)) { throw 'No repeated dispatcher heartbeat' }
        if([OfficeChatFixtureMenu]::Visible($driver.Id) -ne 0){throw 'PowerShell host displayed a window'}
        $dupInfo=[Diagnostics.ProcessStartInfo]::new($first.Path,('--install "'+$install+'" --root "'+$mailbox+'" --show-composer'))
        $dupInfo.UseShellExecute=$false
        $duplicate=[Diagnostics.Process]::Start($dupInfo)
        try {if(!$duplicate.WaitForExit(5000) -or $duplicate.ExitCode -ne 0){throw 'Duplicate instance failed to hand off'}} finally {$duplicate.Dispose()}
        if(@(Get-FixtureChild).Count -ne 1 -or $first.HasExited){throw 'Duplicate tray instance'}
        $clicked=Await-Value 'real tray Exit menu item' {
            [OfficeChatFixtureMenu]::Open($first.Id)
            Start-Sleep -Milliseconds 150
            $more=Find-Control $first.Id ([Windows.Automation.AutomationElement]::NameProperty) 'Додатково'
            if(!$more){return}
            $moreRect=$more.Current.BoundingRectangle
            if(![OfficeChatFixtureMenu]::Click($first.Id,[int]($moreRect.X+$moreRect.Width/2),[int]($moreRect.Y+$moreRect.Height/2))){return}
            Start-Sleep -Milliseconds 150
            $item=Find-Control $first.Id ([Windows.Automation.AutomationElement]::NameProperty) 'Вийти'
            if ($item) {
                $rect=$item.Current.BoundingRectangle
                [OfficeChatFixtureMenu]::Click($first.Id,[int]($rect.X+$rect.Width/2),[int]($rect.Y+$rect.Height/2))
            }
        }
        $exited=$first.WaitForExit(12000)
        if(!$exited -or $first.ExitCode -ne 0){
            $log=Join-Path $mailbox 'office-chat-error.log'
            $reason=if([IO.File]::Exists($log)){[IO.File]::ReadAllText($log)}
            throw "Tray Exit failed (exited=$exited, code=$($first.ExitCode)): $reason"
        }
        try {
            Confirm-AgentChatWindow $mailbox (Get-ChatOpenEventName $mailbox) $since 500
            throw 'Accepted an idle tray event without a running window'
        } catch { if ($_.Exception.Message -notlike '*no OfficeChat process*') {throw} }
        [void]$open.Set()
        $second=Await-Value 'reopened standalone process' {Get-FixtureChild | Where-Object Id -ne $first.Id}
        $null=Wait-ChatWindow $second
        [void]$stop.Set()
        if(!$driver.WaitForExit(7000) -or $driver.ExitCode -ne 0 -or !$second.WaitForExit(1000)){throw 'Worker stop left the UI running'}
        if(Test-Path (Join-Path $mailbox 'office-chat-error.log')){throw ([IO.File]::ReadAllText((Join-Path $mailbox 'office-chat-error.log')))}
    } finally {$open.Dispose()}
    'PASS signed ten-file clean install, PS 5.1 hidden host, visible conversation navigation, duplicate activation, tray Exit, reopen and worker stop'
} finally {
    if($stop){[void]$stop.Set();$stop.Dispose()}
    if($uiHealth){$uiHealth.Dispose()}
    if($driver){if(!$driver.WaitForExit(6000)){$driver.Kill();$driver.WaitForExit()};$driver.Dispose()}
    foreach($remaining in Get-FixtureChild){if(!$remaining.WaitForExit(3000)){$remaining.Kill();$remaining.WaitForExit()}}
    if([IO.Path]::GetDirectoryName($fixture) -ceq $base -and [IO.Path]::GetFileName($fixture) -cmatch '^wpf-life-[0-9a-f]{32}$' -and [IO.Directory]::Exists($fixture)) {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
