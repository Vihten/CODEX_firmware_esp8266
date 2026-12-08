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
                            writer.WriteBytes(BoardChimeWave());
                            Await(writer.StoreAsync());
                            writer.DetachStream();
                        }
                        stream.Seek(0);
                        using (var source = MediaSource.CreateFromStream(stream, "audio/wav"))
                            Play(device, source, timeoutSeconds);
                    }
                } else {
                    var file = Await(StorageFile.GetFileFromPathAsync(path));
                    using (var source = MediaSource.CreateFromStorageFile(file))
                        Play(device, source, timeoutSeconds);
                }
            });
        }

        // Leave the Bluetooth audio path time to wake before the two short notes.
        public static byte[] BoardChimeWave() {
            const int rate = 44100, durationMs = 940;
            int frames = rate * durationMs / 1000;
            using (var buffer = new MemoryStream())
            using (var writer = new BinaryWriter(buffer)) {
                writer.Write(System.Text.Encoding.ASCII.GetBytes("RIFF"));
                writer.Write(36 + frames * 2);
                writer.Write(System.Text.Encoding.ASCII.GetBytes("WAVEfmt "));
                writer.Write(16); writer.Write((short)1); writer.Write((short)1);
                writer.Write(rate); writer.Write(rate * 2); writer.Write((short)2); writer.Write((short)16);
                writer.Write(System.Text.Encoding.ASCII.GetBytes("data"));
                writer.Write(frames * 2);
                for (int i = 0; i < frames; i++) {
                    double t = (double)i / rate;
                    double sample = Note(t - 0.19, 740, 0.23) + Note(t - 0.48, 988, 0.38);
                    writer.Write((short)(sample * 18000));
                }
                return buffer.ToArray();
            }
        }
        private static double Note(double t, double hz, double duration) {
            if (t < 0 || t >= duration) return 0;
            double envelope = Math.Min(1, t / 0.012) * Math.Min(1, (duration - t) / 0.055) * Math.Exp(-2 * t);
            return envelope * Math.Sin(2 * Math.PI * hz * t);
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

