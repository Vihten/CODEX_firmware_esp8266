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
using System.IO;
using Windows.Storage.Streams;
using System.Runtime.InteropServices;
using System.Threading;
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
            var query = DeviceInformation.FindAllAsync(MediaDevice.GetAudioRenderSelector(),
                new[] { "System.Devices.ContainerId" });
            return Await(query).Where(d => d.IsEnabled).ToArray();
        }

        public static string DefaultId() {
            return MediaDevice.GetDefaultAudioRenderId(AudioDeviceRole.Default);
        }

        public static string[] ContainerNames(DeviceInformation endpoint) {
            object value;
            Guid id;
            if (!endpoint.Properties.TryGetValue("System.Devices.ContainerId", out value) ||
                !Guid.TryParse(Convert.ToString(value), out id) || id == Guid.Empty ||
                id == new Guid("00000000-0000-0000-ffff-ffffffffffff"))
                return new string[0];
            var keys = new[] { "System.ItemNameDisplay", "System.Devices.FriendlyName", "System.Devices.ModelName", "System.Devices.Manufacturer" };
            var container = Await(DeviceInformation.CreateFromIdAsync(id.ToString("B"), keys,
                DeviceInformationKind.DeviceContainer));
            if (container == null) return new string[0];
            return keys.Select(key => container.Properties.TryGetValue(key, out value) ? value as string : null)
                .ToArray();
        }

        // WinRT render interface IDs wrap the MMDevice ID between a prefix and class GUID.
        public static bool IsRendering(string interfaceId) {
            const string prefix = @"\\?\SWD#MMDEVAPI#";
            int end = interfaceId.LastIndexOf('#');
            if (!interfaceId.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) || end <= prefix.Length)
                return false;
            string id = interfaceId.Substring(prefix.Length, end - prefix.Length);
            var enumerator = (IMMDeviceEnumerator)new MMDeviceEnumerator();
            IMMDevice device = null;
            object meterObject = null;
            try {
                enumerator.GetDevice(id, out device);
                Guid iid = typeof(IAudioMeterInformation).GUID;
                device.Activate(ref iid, 1, IntPtr.Zero, out meterObject);
                var meter = (IAudioMeterInformation)meterObject;
                for (int i = 0; i < 4; ++i) {
                    float peak;
                    meter.GetPeakValue(out peak);
                    if (peak > 0) return true;
                    if (i < 3) Thread.Sleep(25);
                }
                return false;
            } finally {
                if (meterObject != null) Marshal.ReleaseComObject(meterObject);
                if (device != null) Marshal.ReleaseComObject(device);
                Marshal.ReleaseComObject(enumerator);
            }
        }

        [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
        private class MMDeviceEnumerator {}
        // Unused methods preserve native vtable slot order.
        [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IMMDeviceEnumerator {
            void EnumAudioEndpoints(int flow, uint mask, out IntPtr devices);
            void GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
            void GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
        }
        [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IMMDevice {
            void Activate(ref Guid iid, uint context, IntPtr parameters,
                [MarshalAs(UnmanagedType.IUnknown)] out object result);
        }
        [ComImport, Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IAudioMeterInformation {
            void GetPeakValue(out float peak);
        }

        public static Task Start(string endpointId, string path, int timeoutSeconds) {
            return Task.Run(() => {
                var device = Devices().FirstOrDefault(d => string.Equals(d.Id, endpointId, StringComparison.OrdinalIgnoreCase));
                if (device == null)
                    throw new InvalidOperationException("Audio render endpoint is unavailable: " + endpointId);
                if (String.IsNullOrEmpty(path)) {
                    using (var stream = new InMemoryRandomAccessStream()) {
                        using (var writer = new DataWriter(stream)) {
                            writer.WriteBytes(BoardChimeMp3());
                            Await(writer.StoreAsync());
                            writer.DetachStream();
                        }
                        stream.Seek(0);
                        using (var source = MediaSource.CreateFromStream(stream, "audio/mpeg"))
                            Play(device, source, timeoutSeconds);
                    }
                } else {
                    var file = Await(StorageFile.GetFileFromPathAsync(path));
                    using (var source = MediaSource.CreateFromStorageFile(file))
                        Play(device, source, timeoutSeconds);
                }
            });
        }

        // Myinstants, Fart by Blackstar: https://www.myinstants.com/ru/instant/fart/
        public static byte[] BoardChimeMp3() {
            return Convert.FromBase64String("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");
        }
        private static void Play(DeviceInformation device, MediaSource source, int timeoutSeconds) {
            using (var player = new MediaPlayer()) {
                var finished = new TaskCompletionSource<bool>();
                // MediaPlayer uses the shared Windows audio engine.
                player.AudioCategory = MediaPlayerAudioCategory.SoundEffects;
                player.Volume = 1.0;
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
    $defaultId = [CodexLan.SpeakerAudio]::DefaultId()
    foreach ($device in [CodexLan.SpeakerAudio]::Devices()) {
        $names = @()
        try { $names = [CodexLan.SpeakerAudio]::ContainerNames($device) }
        catch { Write-Verbose "Container unavailable for $($device.Id): $_" }
        [pscustomobject]@{ Id = $device.Id; Name = $device.Name; ContainerNames = $names; IsDefault = $device.Id -eq $defaultId }
    }
}

function Test-AgentSpeakerRendering([string]$EndpointId) {
    try { [CodexLan.SpeakerAudio]::IsRendering($EndpointId) }
    catch { Write-Verbose "Meter unavailable for ${EndpointId}: $_"; $false }
}

function Get-HarmanKardonSpeaker {
    $identity = '\b(harman[\s/._-]*kardon|HK[\s_-]*aura[\s_-]*bt|(?:HK[\s_-]*)?(?:onyx[\s_-]*studio|aura[\s_-]*studio|go\s*\+\s*play|soundsticks))(?:[ _-]*[0-9]+)?\b'
    $candidates = foreach ($device in Get-AgentSpeakerRenderDevice) {
        if ($device.Name -notmatch $identity -and -not ($device.ContainerNames -match $identity)) { continue }
        [pscustomobject]@{
            EndpointId = $device.Id
            Name = $device.Name
            Active = [bool](Test-AgentSpeakerRendering $device.Id)
            HandsFree = $device.Name -match 'hands[\s_-]*free|\b(?:HFP|HSP|AG Audio|headset)\b'
            Stereo = $device.Name -match '\b(?:stereo|A2DP)\b'
            IsDefault = $device.IsDefault
        }
    }
    $candidates | Sort-Object HandsFree, @{Expression='Active'; Descending=$true},
        @{Expression='Stereo'; Descending=$true}, @{Expression='IsDefault'; Descending=$true}, EndpointId |
        Select-Object EndpointId, Name, Active
}

# Dispatch discovery, file opening and playback to a background thread.
# Keep the host process alive and observe the returned Task for playback errors.
function Start-SpeakerPlayback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EndpointId,
        [ValidateNotNullOrEmpty()][string]$Path,
        [ValidateRange(1, 30)][int]$TimeoutSeconds = 5
    )
    $filename = $null
    if ($PSBoundParameters.ContainsKey('Path')) {
        $file = Get-Item -LiteralPath $Path -ErrorAction Stop
        if ($file -isnot [IO.FileInfo]) { throw 'Playback requires a file.' }
        $filename = $file.FullName
    }
    Initialize-AgentSpeaker
    return ,([CodexLan.SpeakerAudio]::Start($EndpointId, $filename, $TimeoutSeconds))
}

function Invoke-SpeakerPlayback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EndpointId,
        [ValidateNotNullOrEmpty()][string]$Path,
        [ValidateRange(1, 30)][int]$TimeoutSeconds = 5
    )
    $task = Start-SpeakerPlayback @PSBoundParameters
    $null = $task.GetAwaiter().GetResult()
}

