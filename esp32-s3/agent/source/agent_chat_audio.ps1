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

        // PCM at 2x gain, with a soft knee above 90% full scale. Myinstants, Fart by Blackstar: https://www.myinstants.com/ru/instant/fart/
        public static byte[] BoardChimeWave() {
            return Convert.FromBase64String("UklGRiQ2AABXQVZFZm10IBAAAAABAAEAIlYAAESsAAACABAAZGF0YQA2AAABAAMAAgABAAEA//8AAAIAAwABAP3///8CAAEAAQABAAAAAQAAAP7//f///wQAAwD//wEAAAD8//v//v////3//f8BAAEA/v8AAP///v8AAAAAAAAAAP//AgABAP3//v/9//v/AQABAP7/AAD9//z//P/5//z//f/8/wIAAQD7//3//v8BAAYAAgACAAUABAAEAP///P8DAAMA//8AAP7//f8AAP//AAADAAMABwAGAAIAAwABAP7//f/8//z////+//7/AgAEAAIA//8AAAQAAwD/////AgADAAIAAAAAAAAAAgABAAAAAgADAAIAAAD+//7//P/7/wAAAwACAAMAAgAAAAEAAAABAAIAAAABAAEA/P/8//7/AAACAP///f////z/+/8BAAIAAgACAAEAAgD+//r/AAACAAEAAwABAP//AQABAAAA/v///wUAAgD6//z/AQABAAAA//////7/+v/2//X/9v/8/////f///wMAAwACAAMABQAGAAIA/v/+//z/+v/9/wEAAwABAP3/AAAAAPr/+f/+/////f/6//r//v/8//z//v/7//7/AQD9//v//v/+//7/+//6/////P/8////+//5//7//v/9//3//P8BAP7/+f/8//v/+P/8//z//f//////AgABAPr//P8AAP//AQABAAIAAwD8//j//P/8//z/AAACAAMAAAD9///////+/wEAAgACAAYACAAIAAgACAAGAAEA//8AAAIAAQADAAYABAD//////v/7//3/AAAAAPv/9v/6//z/9P/0//7/AwACAP///v////n/9v/6//v//P////3/9//0//L/9v/5//z/BQAGAAEAAgACAAAA/v/9//z/+f/2//j/+//8/wMACQAGAAEAAgAAAPr/+f/9//z/9v/5/wIAAQD0//P/+//5//P/+f8IABAACAABAAQAAQD4//X/+P/6//H/4P/d/+j/7//y//L/+P8AAPX/4//m//b/AQD+//j//f/9//b//P8LABEAEQASABAABAD6//7/AgD+////AwD9//T/+f8DAP//+f8BAAYABwAIAAcABwAHAAUABAAAAAMADgAGAP3/BQD///X/+P8DABQAFQAJABAADwD+//T/4v/a/+T/4f/m//X/8//4/wAA+f/y/+P/4//7//b/5f/0/wEACAASAA0AEAAWAAsABgAAAAEAFAAKAPf////1/9z/3f/x/wYADAAKABUAEQAEAA4AEAADAAYACQD8/+//7v/5/wUAFQAkAB0AEQAbACAAEAABAAEA///y/+3/7P/k/+z//P/6//j/AgATAB0AHgAlACUADgAFAAkAAgAIABQAEgAbAB8ADwD3/+T/7P/2/+f/7v8DAPn/8//0/+f/5v/z/wQADwAFAP///v/r//L/CQAAAP3/DAAFAPP/6v/x/wAABQAMAAoA6v/g//T/7f/e/+3//f/4/+v/7v/6//T/7f/z//H/8f///wcAFAAtADIAHgAPABYAGAAIAAAA///u/93/4f/l/+H/6P8BABAACgAKABUAHwAjABMA+v/4/wYACAAHABAAHAAOAPz/DAAiACMALgA4AB0A7f/P/9H/5f/8/xwALwAhAAwA+v/x/wgAJwAzAD0ASQA6ABUA//8PABwACwAHABoAGQAKAAoAEQAOAP//8f/o/9f/wv+5/8D/1//q//D//P8KAP//4f/U/9//5v/l//L//v/z/+L/4//x//n/+v8HABgAHAAaAB0ALAA3ACYAEAALAAgA///9/wgACgDt/9X/4f/4/w4AKwBHAFAAPgAgABIAFwAnADkAPAA1ACYADgAJABoAIgAdABUAFQAIAOT/1f/p//L/5P/X/+D/8v/1////HwAqAA4A9P/3/wIA6//V//P/FQAFAOn/7f8HAAsA9//u//H/+/8TAB8AHgArADsANAAPAOr/4f/b/9f/5v/z//v/FQA3AEUANQAuAEUAQwAWAPv/AwAJAPb/5//5//3/3v/Y/+r/7P/s/wMAIAAaAP7/AQABAOH/3//8//r/2//D/8T/wP+4/9//FAAqAEkAXQBBAB8AGwAwADcAMwBRAFsALwAhADIAIwAKABgATwBjAC4AGQA8AD8AKwAiACUAJQAFAAEAGgDz/8r/+P8vAB4A1//D////DADh/9f/1//v/x8ADADR/9P/IwBhACgA9P8xAEUADAACABsAKAAnACoAMwAJAOr/HAAkAPr/BwAPAOH/pv+T/8v/9P/n//3/HAAyAEgAGwD1/yAAMgANANf/v//w/wgA7v/6/wcAAwAHAPj/DwAsAPP/0f/8/xMA7//A//D/QgARAMD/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8P///xUAIAAMABAAGgD3/+r/8P/d/+n//////wIACwAWAAcA5//u/+//2//u//b/2//d/+j/3f/U/9X/3P/c/+D/7f/l/9f/6//7//T//f8JAP3/8//r/+f///8WABgAGQAaAB0AIAAZABkADQD7/woADQD9/woAFAAIAAQA/P/y/+//6v/i/9T/zP/d/+3/8//3/+v/4f/p/+X/2//s//r/7P/s//X/9f/7/wcADAAHAAUAFgATAAEAEgAaAA4AHwAjAAsAAgACAAMA/P/4/wwAEgASACQAGwAKABEABADy//H/+f8HAAgABQAGAP//AAADAP7/BQAHAPv///8NAA4ADwAZABwABgD6/woAEQAHAAAAAAD8//P/8f/9/xMAHwATAAoABQDs/+D/7v/6//r/8v/z//P/5f/n/+z/4f/m/+j/3f/n/+7/7f/y//j/CAAMAAIABgD6/+7/AQAAAPL/+f/9//r/9f/1/wQABgACAAcA///3//n/9f/5/wEAAQADAAoACgADAAEABAD8//X/AQANAA8ADgAOAAsABAAFAAgAAQACAAcACgAPAAgA+f/5//3//////wEAAwD+//f/+v/4//j/AwAGAP////8BAP3/+f/5//7/BAADAPn/8v/2///////5//r/+P/w//T//P8AAAUABQABAAAA/P/6//3/AQAEAP//9//+/wUABQAHAAcABgAGAAMABAAKAAwACAACAAIABwAIAAkACwAGAAIAAQD9//j/9//6////AQAAAP7//f///wEA/v/+/////P/8////AAAAAP//AQAEAAQABAAEAAAA///+//3/AAACAAMAAwACAAIAAgD///7//////wAAAQABAAIAAwACAAEA//8AAAAAAAABAAMAAQAAAP////8AAAAAAAAAAAAA///+//7//////////////////v/9//7//////////////////v///////////wAAAAAAAAAA//////////////////8AAAAAAAAAAP//////////AAAAAAAAAAAAAAAAAAAAAP////8AAAAAAAAAAP///////wAA/////wAAAAD///////8AAAAAAAAAAAAAAAD/////AAAAAP////8AAP//////////////////AAD///////8AAAAAAAD//////////wAAAAD/////////////////////AAD///////////////8AAAAAAAAAAAAA//8AAAAAAAD//////////wAAAAD//wAAAAAAAAAAAAD///////8AAP////8AAAAAAAAAAAAA/////wAA/////wAA/////wAAAAD//////////wAA/////////////wAA/////////////////////wAAAAAAAAAAAAD//wAA//////////////////////////8AAAAA/////wAA//8AAAAA//8AAAAA/////wAA/////////////wAAAAD/////AAD/////AAAAAP////////////////////////////8AAP////////////8AAAAAAAAAAAAAAAAAAP///////////////wAA//////////8AAAAA/////////////wAA////////////////////////AAAAAP////////////////////////////////////8=");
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

