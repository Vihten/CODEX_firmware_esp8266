# Dot-source in Windows PowerShell 5.1. Native APIs load on first use.
function Initialize-AgentSpeaker {
    if ('CodexLan.SpeakerAudio' -as [type]) { return }
    if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Speaker playback requires Windows PowerShell 5.1.' }
    $runtime = [Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
    $references = @('System.dll', 'System.Core.dll', 'System.Runtime.dll',
        'System.Runtime.InteropServices.WindowsRuntime.dll', 'System.Runtime.WindowsRuntime.dll') |
        ForEach-Object { Join-Path $runtime $_ }
    $references += @('Foundation', 'Devices', 'Media', 'Storage') |
        ForEach-Object { Join-Path $env:SystemRoot "System32/WinMetadata/Windows.$_.winmd" }

    $source = @"
using System;
using System.Linq;
using System.Threading.Tasks;
using Windows.Devices.Enumeration;
using Windows.Media.Devices;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.Foundation;

namespace CodexLan {
    public static class SpeakerAudio {
        private static T Await<T>(IAsyncOperation<T> operation) {
            var done = new TaskCompletionSource<T>();
            operation.Completed = (op, status) => {
                try { done.TrySetResult(op.GetResults()); }
                catch (Exception ex) { done.TrySetException(ex); }
            };
            if (Task.WaitAny(new Task[] { done.Task }, TimeSpan.FromSeconds(3)) < 0) {
                operation.Cancel();
                throw new TimeoutException("Windows audio endpoint request timed out.");
            }
            return done.Task.GetAwaiter().GetResult();
        }

        public static DeviceInformation[] Devices() {
            var query = DeviceInformation.FindAllAsync(MediaDevice.GetAudioRenderSelector());
            return Await(query).Where(d => d.IsEnabled).ToArray();
        }

        public static Task Start(string endpointId, string path, int timeoutSeconds) {
            return Task.Run(() => {
                var device = Devices().FirstOrDefault(d => string.Equals(d.Id, endpointId, StringComparison.OrdinalIgnoreCase));
                if (device == null)
                    throw new InvalidOperationException("Audio render endpoint is unavailable: " + endpointId);
                Play(device, path, timeoutSeconds);
            });
        }

        private static void Play(DeviceInformation device, string path, int timeoutSeconds) {
            var file = Await(StorageFile.GetFileFromPathAsync(path));
            using (var source = MediaSource.CreateFromStorageFile(file))
            using (var player = new MediaPlayer()) {
                var finished = new TaskCompletionSource<bool>();
                player.AutoPlay = false;
                player.AudioDevice = device;
                player.MediaEnded += (sender, args) => finished.TrySetResult(true);
                player.MediaFailed += (sender, args) => finished.TrySetException(
                    new InvalidOperationException(args.Error + ": " + args.ErrorMessage, args.ExtendedErrorCode));
                player.Source = source;
                player.Play();
                if (Task.WaitAny(new Task[] { finished.Task }, TimeSpan.FromSeconds(timeoutSeconds)) < 0)
                    throw new TimeoutException("Speaker playback timed out.");
                finished.Task.GetAwaiter().GetResult();
            }
        }
    }
}
"@
    # CodeDOM can pass WinMD metadata directly to the framework compiler.
    $options = New-Object System.CodeDom.Compiler.CompilerParameters
    $options.GenerateInMemory = $true
    $options.ReferencedAssemblies.AddRange([string[]]$references)
    $compiler = New-Object Microsoft.CSharp.CSharpCodeProvider
    try {
        $result = $compiler.CompileAssemblyFromSource($options, $source)
        if ($result.Errors.HasErrors) { throw ($result.Errors -join [Environment]::NewLine) }
        $null = $result.CompiledAssembly
    } finally { $compiler.Dispose() }
}

function Get-AgentSpeakerRenderDevice {
    Initialize-AgentSpeaker
    [CodexLan.SpeakerAudio]::Devices()
}

function Get-HarmanKardonSpeaker {
    foreach ($device in Get-AgentSpeakerRenderDevice) {
        # Some Bluetooth endpoints advertise the model without the manufacturer.
        if ($device.Name -match '\b(harman[\s/._-]*kardon|(?:HK[\s_-]*)?(?:onyx[\s_-]*studio|aura[\s_-]*studio|go\s*\+\s*play|soundsticks))(?:[ _-]*[0-9]+)?\b') {
            [pscustomobject]@{ EndpointId = $device.Id; Name = $device.Name }
        }
    }
}

# Dispatch discovery, file opening and playback to a background thread.
# Keep the host process alive and observe the returned Task for playback errors.
function Start-SpeakerPlayback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EndpointId,
        [ValidateNotNullOrEmpty()][string]$Path = "$env:SystemRoot\Media\Notify.wav",
        [ValidateRange(1, 30)][int]$TimeoutSeconds = 5
    )
    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file -isnot [IO.FileInfo]) { throw 'Playback requires a file.' }
    Initialize-AgentSpeaker
    return ,([CodexLan.SpeakerAudio]::Start($EndpointId, $file.FullName, $TimeoutSeconds))
}

function Invoke-SpeakerPlayback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EndpointId,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Path,
        [ValidateRange(1, 30)][int]$TimeoutSeconds = 5
    )
    $task = Start-SpeakerPlayback @PSBoundParameters
    $null = $task.GetAwaiter().GetResult()
}

