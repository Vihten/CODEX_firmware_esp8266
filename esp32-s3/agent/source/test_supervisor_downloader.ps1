$ErrorActionPreference = 'Stop'
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot 'start_agent_supervisor.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$helper = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Start-AgentUpdateDownloader'
}, $true)
if ($null -eq $helper) { throw 'Missing downloader helper' }
. ([scriptblock]::Create($helper.Extent.Text))
# Native snapshots work without WMI tracing privileges. Record short-lived
# conhost PIDs/parents every 2ms and prove detection with a positive control.
if (-not ('DownloaderProcessMonitor' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;
public sealed class DownloaderProcessMonitor : IDisposable {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    private struct Entry {
        public uint size, usage, pid;
        public UIntPtr heap;
        public uint module, threads, parent;
        public int priority;
        public uint flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=260)] public string name;
    }
    [DllImport("kernel32.dll", SetLastError=true)] private static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, EntryPoint="Process32FirstW")] private static extern bool First(IntPtr handle, ref Entry entry);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, EntryPoint="Process32NextW")] private static extern bool Next(IntPtr handle, ref Entry entry);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    private readonly object gate = new object();
    private readonly HashSet<uint> observed = new HashSet<uint>();
    private readonly Dictionary<uint,uint> hosts = new Dictionary<uint,uint>();
    private readonly Thread thread;
    private volatile bool stop;
    private Exception failure;
    public DownloaderProcessMonitor() {
        thread = new Thread(Run); thread.IsBackground = true; thread.Start();
    }
    private void Run() {
        try {
            while (!stop) {
                IntPtr snapshot = CreateToolhelp32Snapshot(2, 0);
                if (snapshot == new IntPtr(-1)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                try {
                    Entry entry = new Entry(); entry.size = (uint)Marshal.SizeOf(typeof(Entry));
                    if (!First(snapshot, ref entry)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                    lock (gate) {
                        do {
                            observed.Add(entry.pid);
                            if (String.Equals(entry.name, "conhost.exe", StringComparison.OrdinalIgnoreCase)) hosts[entry.pid] = entry.parent;
                        } while (Next(snapshot, ref entry));
                    }
                } finally { CloseHandle(snapshot); }
                Thread.Sleep(2);
            }
        } catch (Exception ex) { lock (gate) { failure = ex; } }
    }
    public bool Observed(uint pid) {
        lock (gate) { if (failure != null) throw new Exception("Process monitor failed", failure); return observed.Contains(pid); }
    }
    public uint[] HostsFor(uint parent) {
        lock (gate) {
            if (failure != null) throw new Exception("Process monitor failed", failure);
            var result = new List<uint>(); foreach (var item in hosts) if (item.Value == parent) result.Add(item.Key);
            return result.ToArray();
        }
    }
    public void Dispose() { stop = true; thread.Join(); }
}
'@
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('supervisor downloader ' + [guid]::NewGuid().ToString('N'))
$process = $null
$monitor = $null
$control = $null
try {
    $monitor = [DownloaderProcessMonitor]::new()
    $controlInfo = [Diagnostics.ProcessStartInfo]::new()
    $controlInfo.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $controlInfo.Arguments = '-NoProfile -WindowStyle Hidden -Command "Start-Sleep -Milliseconds 2000"'
    $controlInfo.UseShellExecute = $true
    $controlInfo.CreateNoWindow = $false
    $controlInfo.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $control = [Diagnostics.Process]::Start($controlInfo)
    if (-not $control.WaitForExit(10000)) { throw 'Console monitor positive control timed out' }
    if (-not $monitor.Observed($control.Id) -or $monitor.HostsFor($control.Id).Length -eq 0) {
        throw 'Native monitor failed to detect positive-control conhost'
    }
    $control.Dispose(); $control = $null
    [void][IO.Directory]::CreateDirectory($root)
    # Real production adapter, harmless helper fixture: no network, signing or
    # installed updater actions. Preserve staged/no-update/error result semantics.
    $fixture = @'
function Save-AgentRemoteUpdate([string]$Root, [string]$Stage, [ref]$CheckRequested) {
    if ($Stage -cne (Join-Path $Root '.agent-update-stage')) { throw 'Wrong staging directory' }
    [IO.File]::WriteAllText((Join-Path $Root 'probe.json'), (@{
        Root = $Root; Pid = $PID; Version = $PSVersionTable.PSVersion.ToString()
    } | ConvertTo-Json -Compress))
    $scenario = [IO.File]::ReadAllText((Join-Path $Root 'scenario.txt'))
    if ($scenario -eq '43') { $CheckRequested.Value = $true; return $false }
    if ($scenario -eq '42') { return $true }
    if ($scenario -eq '0') { return $false }
    if ($scenario -eq '1') { throw 'Simulated download failure' }
    if ($scenario -eq 'blocked') {
        [IO.File]::WriteAllText((Join-Path $Root 'entered'), '')
        [Threading.Thread]::Sleep(3000)
        return $true
    }
    if ($scenario -eq 'cancel') { Start-Sleep -Seconds 30; return $false }
    throw 'Unknown test scenario'
}
'@
    [IO.File]::WriteAllText((Join-Path $root 'agent_update.ps1'), $fixture)
    $baselineHosts = @($monitor.HostsFor($PID))
    foreach ($expectedExit in @(42, 43, 0, 1)) {
        [IO.File]::WriteAllText((Join-Path $root 'scenario.txt'), [string]$expectedExit)
        $process = Start-AgentUpdateDownloader $root
        if ($process -is [Diagnostics.Process]) { throw 'Updater still launches an OS process' }
        if (-not $process.WaitForExit(10000)) { throw 'Background update timed out' }
        if (-not $process.HasExited -or $process.ExitCode -ne $expectedExit) { throw "Downloader exit code lost: $($process.ExitCode)" }
        if ($process.ExitCode -ne $expectedExit) { throw 'Repeated exit-code read is not stable' }
        $report = [IO.File]::ReadAllText((Join-Path $root 'probe.json')) | ConvertFrom-Json
        if ($report.Root -cne $root -or $report.Pid -ne $PID) { throw 'Update did not run inside this process with literal root' }
        $process.Dispose(); $process.Dispose()
        if (-not $process.Closed) { throw 'Background worker not disposed' }
        $process = $null
    }
    [IO.File]::WriteAllText((Join-Path $root 'scenario.txt'), 'cancel')
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $process = Start-AgentUpdateDownloader $root
    if ($timer.ElapsedMilliseconds -ge 2000 -or $process.WaitForExit(0) -or $process.HasExited -or $null -ne $process.ExitCode) {
        throw 'Long update blocked the supervisor or reported completion early'
    }
    $process.Kill()
    if (-not $process.WaitForExit(2000)) { throw 'Cancellation failed to complete' }
    if ($process.ExitCode -ne 1) { throw 'Cancelled update must not look staged' }
    $process.Dispose(); $process = $null
    [IO.File]::WriteAllText((Join-Path $root 'scenario.txt'), 'blocked')
    $process = Start-AgentUpdateDownloader $root
    $timer.Restart()
    while (-not [IO.File]::Exists((Join-Path $root 'entered'))) {
        if ($timer.ElapsedMilliseconds -gt 5000) { throw 'Poll never entered the blocking call' }
        Start-Sleep -Milliseconds 10
    }
    $process.Kill()
    if ($process.WaitForExit(50)) { throw 'Cancellation blocked the supervisor until the native call returned' }
    if (-not $process.WaitForExit(5000) -or $process.ExitCode -ne 1) { throw 'Blocked poll did not finish cancellation' }
    $process.Dispose(); $process = $null
    $newHosts = @($monitor.HostsFor($PID) | Where-Object { $_ -notin $baselineHosts })
    if ($newHosts.Count) { throw "Runspace update allocated conhost PID(s): $newHosts" }
    Write-Host "PASS: native old-subprocess positive control creates conhost; production runspace creates zero conhosts; same PID=$PID PowerShell=$($PSVersionTable.PSVersion); exit codes 42/43/0/1; asynchronous cancellation; idempotent cleanup; literal spaced root. No installed agent/network/update actions."
} finally {
    if ($null -ne $control) {
        if (-not $control.HasExited) { $control.Kill(); $control.WaitForExit() }
        $control.Dispose()
    }
    if ($null -ne $monitor) { $monitor.Dispose() }
    if ($null -ne $process) {
        if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
        $process.Dispose()
    }
    $full = [IO.Path]::GetFullPath($root)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not $full.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe cleanup' }
    if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
}
