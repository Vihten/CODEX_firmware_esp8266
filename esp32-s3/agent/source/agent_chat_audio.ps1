# Dot-source in Windows PowerShell 5.1. Native APIs load on first use.
function Get-AgentBoardSoundsSource {
@'
using System;
using System.IO;
using System.Text;
namespace OfficeChat {
    public static class BoardSounds {
        // Dry mono PCM from https://www.myinstants.com/ru/instant/fart/ (Blackstar).
        public static byte[] Wave(string id, int gainPercent) {
            if (gainPercent < 0 || gainPercent > 400) throw new ArgumentOutOfRangeException("gainPercent");
            if (id == "mute") gainPercent = 0;
            byte[] wave = id == "fart" ? Convert.FromBase64String("UklGRiQ2AABXQVZFZm10IBAAAAABAAEAIlYAAESsAAACABAAZGF0YQA2AAABAAIAAQABAAEAAAAAAAEAAgABAP//AAABAAEAAQABAAAAAQAAAP////8AAAIAAgAAAAEAAAD+//7///8AAP////8BAAEA//8AAAAA//8AAAAAAAAAAAAAAQABAP////////7/AQABAP//AAD///7//v/9//7////+/wEAAQD+//////8BAAMAAQABAAMAAgACAAAA/v8CAAIAAAAAAP////8AAAAAAAACAAIABAADAAEAAgABAP/////+//7/AAD/////AQACAAEAAAAAAAIAAgAAAAAAAQACAAEAAAAAAAAAAQABAAAAAQACAAEAAAD//////v/+/wAAAgABAAIAAQAAAAEAAAABAAEAAAABAAEA/v/+////AAABAAAA//8AAP7//v8BAAEAAQABAAEAAQD///3/AAABAAEAAgABAAAAAQABAAAA//8AAAMAAQD9//7/AQABAAAAAAAAAP///f/7//v/+//+/wAA//8AAAIAAgABAAIAAwADAAEA//////7//f///wEAAgABAP//AAAAAP3//f///wAA///9//3////+//7////+////AQD///7//////////v/9/wAA/v/+/wAA/v/9/////////////v8BAP///f/+//7//P/+//7///8AAAAAAQABAP3//v8AAAAAAQABAAEAAgD+//z//v/+//7/AAABAAIAAAD//wAAAAD//wEAAQABAAMABAAEAAQABAADAAEAAAAAAAEAAQACAAMAAgAAAAAA///+////AAAAAP7/+//9//7/+v/6////AgABAAAA//8AAP3/+//9//7//v8AAP///P/6//n/+//9//7/AwADAAEAAQABAAAA//////7//f/7//z//v/+/wIABQADAAEAAQAAAP3//f////7/+//9/wEAAQD6//r//v/9//r//f8EAAgABAABAAIAAQD8//v//P/9//n/8P/v//T/+P/5//n//P8AAPv/8v/z//v/AQD///z///////v//v8GAAkACQAJAAgAAgD9////AQD//wAAAgD///r//f8CAAAA/f8BAAMABAAEAAQABAAEAAMAAgAAAAIABwADAP//AwAAAPv//P8CAAoACwAFAAgACAD///r/8f/t//L/8f/z//v/+v/8/wAA/f/5//L/8v/+//v/8//6/wEABAAJAAcACAALAAYAAwAAAAEACgAFAPz/AAD7/+7/7//5/wMABgAFAAsACQACAAcACAACAAMABQD+//j/9//9/wMACwASAA8ACQAOABAACAABAAEAAAD5//f/9v/y//b//v/9//z/AQAKAA8ADwATABMABwADAAUAAQAEAAoACQAOABAACAD8//L/9v/7//T/9/8CAP3/+v/6//T/8//6/wIACAADAAAA///2//n/BQAAAP//BgADAPr/9f/5/wAAAwAGAAUA9f/w//r/9//v//f////8//b/9//9//r/9//6//n/+f8AAAQACgAXABkADwAIAAsADAAEAAAAAAD3/+//8f/z//H/9P8BAAgABQAFAAsAEAASAAoA/f/8/wMABAAEAAgADgAHAP7/BgARABIAFwAcAA8A9//o/+n/8//+/w4AGAARAAYA/f/5/wQAFAAaAB8AJQAdAAsAAAAIAA4ABgAEAA0ADQAFAAUACQAHAAAA+f/0/+z/4f/d/+D/7P/1//j//v8FAAAA8f/q//D/8//z//n////6//H/8v/5//3//f8EAAwADgANAA8AFgAcABMACAAGAAQAAAD//wQABQD3/+v/8f/8/wcAFgAkACgAHwAQAAkADAAUAB0AHgAbABMABwAFAA0AEQAPAAsACwAEAPL/6//1//n/8v/s//D/+f/7/wAAEAAVAAcA+v/8/wEA9v/r//r/CwADAPX/9/8EAAYA/P/3//n//v8KABAADwAWAB4AGgAIAPX/8f/u/+z/8//6//7/CwAcACMAGwAXACMAIgALAP7/AgAFAPv/9P/9////7//s//X/9v/2/wIAEAANAP//AQABAPH/8P/+//3/7v/i/+L/4P/c//D/CgAVACUALwAhABAADgAYABwAGgApAC4AGAARABkAEgAFAAwAKAAyABcADQAeACAAFgARABMAEwADAAEADQD6/+X//P8YAA8A7P/i/wAABgDx/+z/7P/4/xAABgDp/+r/EgAxABQA+v8ZACMABgABAA4AFAAUABUAGgAFAPX/DgASAP3/BAAIAPH/0//K/+b/+v/0////DgAZACQADgD7/xAAGQAHAOz/4P/4/wQA9//9/wQAAgAEAPz/CAAWAPr/6f/+/woA+P/g//j/IQAJAOD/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+v/N//X/MwBQAH8AigB8AG0AZQBsAEsAGQD8/+D/4P/Q/6D/lP+t/87/sf9o/3r/pv/G/yYARQAdAD0AXAAtANL/n//h/zYAUQBZADQAAgDq/77/p/+w/5r/g/+C/43/tf/k/wAAHgAxABoA7P+5/57/4/8oAPj/8P9HAE4AGAAMAA0AAADw//T/AQDz/+n/+f8KAAMA2P/B/8j/t/+8//j/LgA+ACwAFwASACMAVQBiACsAFQAhABkAFAAJAP//EwAVAAsADQACAA4AGQDp/8//4//K/6P/p/+4/8D/s/+Y/4j/fv+M/7f/1//p/+v/3f/i//T/CwAoAB0A+P/m//f/JwAzACYAOAAwACIAMwAJAOb/GAAxABwABgDx//L/+/8HABkAEAD7/+j/0v/W/9n/3f8JADAANwApABcAHAAgABYAHAAgAB8AJQAYAAMACAAYAA0A9f/1//v/9//z/+P/3f/z/wEA9v/l/+n/8f/f/+j/BAACAA8AGwD+//X//v/9/wUABwARABoAEQAlAC0ADAAMABUABgAKABIABgD3//r/CwAIAAMAFAASAPz/8P/v//r/CgAUABUAFQAZABMAEQAgACMAIAAaAAgA/v///wYADQAIAA4ACwDr/+j/9v/v//P//P8AAAsACAACAAIAAQAGAPr/6//8/woACgAUAA4AAQAAAPr/8//1/wAAAQDy//f/CQADAP3/BwAEAPv//P/8//b/8v/y//P//f8QABMACQAQABgACAD6//z/9f/3/wgACwD+//P/9P/8//r/+f/4/+3/7//t/+L/9f8GAPb/7v/z//r//v/8//7/+v/v//D/6//p////CAACAAgABwD7//v/DQAXAA4AAwAAAAAACAAOAAgAAwAHAAIA8v/0//7/+/8CAA0ABQAAAAEA/f/8/wIAEwAWAAUA///9//z/BgAFAP//CAAKAAEA/f/5/+7/5P/z/wMA/P/7/wAA+v/y//H/9f/w/+3/+v/9////CQD///j/+v/t/+7//f////z/9////wMA8P/5/w0AAAD9//v/6P/m/+r/7v/x/+7/+f////n/BAAGAAIAEAAQAAgADgAOAAQAAAAPACIAIAAZABYABwD3//b/AAAMABIADwAOABEACgD+/wcAFQALAP3//f/+//j/9v8BAAMA+/8AAAAA/v8EAAIA//8BAPn/+P8AAAsAEAAGAAgADQD8//X/+P/v//X/AAAAAAEABgALAAQA9P/3//j/7v/3//v/7v/v//T/7//q/+v/7v/u//D/9//z/+z/9v/+//r///8FAP//+v/2//T/AAALAAwADQANAA8AEAANAA0ABwD+/wUABwD//wUACgAEAAIA/v/5//j/9f/x/+r/5v/v//f/+v/8//b/8f/1//P/7v/2//3/9v/2//v/+//+/wQABgAEAAMACwAKAAEACQANAAcAEAASAAYAAQABAAIA/v/8/wYACQAJABIADgAFAAkAAgD5//n//f8EAAQAAwADAAAAAAACAP//AwAEAP7/AAAHAAcACAANAA4AAwD9/wUACQAEAAAAAAD+//r/+f///woAEAAKAAUAAwD2//D/9//9//3/+f/6//r/8//0//b/8f/z//T/7//0//f/9//5//z/BAAGAAEAAwD9//f/AQAAAPn//f////3/+//7/wIAAwABAAQAAAD8//3/+//9/wEAAQACAAUABQACAAEAAgD+//v/AQAHAAgABwAHAAYAAgADAAQAAQABAAQABQAIAAQA/f/9////AAAAAAEAAgD///z//f/8//z/AgADAAAAAAABAP///f/9////AgACAP3/+f/7/wAAAAD9//3//P/4//r//v8AAAMAAwABAAAA/v/9////AQACAAAA/P///wMAAwAEAAQAAwADAAIAAgAFAAYABAABAAEABAAEAAUABgADAAEAAQD///z//P/9/wAAAQAAAP////8AAAEA/////wAA/v/+/wAAAAAAAAAAAQACAAIAAgACAAAAAAD/////AAABAAIAAgABAAEAAQAAAP//AAAAAAAAAQABAAEAAgABAAEAAAAAAAAAAAABAAIAAQAAAAAAAAAAAAAAAAAAAAAAAAD/////AAAAAAAAAAAAAAAA////////AAAAAAAAAAAAAAAA//8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=") : SynthWave(id);
            // Fixed 44-byte RIFF header. Apply gain to samples only, before shared-mode playback.
            for (int i = 44; i < wave.Length; i += 2) {
                short original = (short)(wave[i] | (wave[i + 1] << 8));
                double sample = original * (gainPercent / (100.0 * 32768.0));
                double magnitude = Math.Abs(sample);
                if (magnitude > 0.90)
                    sample = Math.Sign(sample) * (0.90 + 0.09 * Math.Tanh((magnitude - 0.90) / 0.09));
                short pcm = (short)Math.Round(sample * 32768.0);
                wave[i] = (byte)pcm;
                wave[i + 1] = (byte)(pcm >> 8);
            }
            // Keep the Bluetooth stream active before and just after the short clip.
            // A quiet nonzero lead-in also opens output paths with a digital-silence gate.
            const int leadFrames = 8820, tailFrames = 2205, rate = 22050;
            byte[] playback = new byte[wave.Length + 2 * (leadFrames + tailFrames)];
            System.Buffer.BlockCopy(wave, 0, playback, 0, 44);
            System.Buffer.BlockCopy(BitConverter.GetBytes(playback.Length - 8), 0, playback, 4, 4);
            System.Buffer.BlockCopy(BitConverter.GetBytes(playback.Length - 44), 0, playback, 40, 4);
            for (int frame = 0; frame < leadFrames; ++frame) {
                double fade = Math.Min(1.0, Math.Min(frame, leadFrames - 1 - frame) / 220.0);
                short pilot = (short)(65 * Math.Min(1.0, gainPercent / 100.0) * fade *
                    Math.Sin(2 * Math.PI * 330 * frame / rate));
                playback[44 + frame * 2] = (byte)pilot;
                playback[45 + frame * 2] = (byte)(pilot >> 8);
            }
            System.Buffer.BlockCopy(wave, 44, playback, 44 + 2 * leadFrames, wave.Length - 44);
            return playback;
        }

        const int Rate = 22050;
        static byte[] SynthWave(string id) {
            double duration;
            switch (id) {
                case "mute": duration = 0.01; break;
                case "bell": duration = 0.66; break;
                case "pulse": duration = 0.48; break;
                case "rise": duration = 0.52; break;
                default: throw new ArgumentException("Unknown board sound", "id");
            }
            int frames = (int)(Rate * duration);
            using (var buffer = new MemoryStream())
            using (var writer = new BinaryWriter(buffer)) {
                writer.Write(Encoding.ASCII.GetBytes("RIFF")); writer.Write(36 + frames * 2);
                writer.Write(Encoding.ASCII.GetBytes("WAVEfmt ")); writer.Write(16);
                writer.Write((short)1); writer.Write((short)1); writer.Write(Rate);
                writer.Write(Rate * 2); writer.Write((short)2); writer.Write((short)16);
                writer.Write(Encoding.ASCII.GetBytes("data")); writer.Write(frames * 2);
                for (int i = 0; i < frames; ++i) {
                    double t = i / (double)Rate;
                    double sample = 0;
                    if (id == "bell")
                        sample = (Note(t, 880, duration) + 0.35 * Note(t, 1760, 0.35)) * Math.Exp(-5.2*t);
                    else if (id == "pulse")
                        sample = Note(t, 660, 0.13) + Note(t - 0.23, 660, 0.18);
                    else if (id == "rise")
                        sample = Note(t, 523.25, 0.18) + Note(t - 0.15, 659.25, 0.18) + Note(t - 0.30, 783.99, 0.22);
                    writer.Write((short)(sample * 12500));
                }
                return buffer.ToArray();
            }
        }
        static double Note(double time, double hz, double length) {
            if (time < 0 || time >= length) return 0;
            double envelope = Math.Min(1, time / 0.012) * Math.Min(1, (length - time) / 0.055);
            return envelope * Math.Sin(2 * Math.PI * hz * time);
        }
    }
}
'@
}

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

        public static Task Start(string endpointId, string path, int timeoutSeconds, int gainPercent, string soundId) {
            return Task.Run(() => {
                var device = Devices().FirstOrDefault(d => string.Equals(d.Id, endpointId, StringComparison.OrdinalIgnoreCase));
                if (device == null)
                    throw new InvalidOperationException("Audio render endpoint is unavailable: " + endpointId);
                if (String.IsNullOrEmpty(path)) {
                    using (var stream = new InMemoryRandomAccessStream()) {
                        using (var writer = new DataWriter(stream)) {
                            writer.WriteBytes(OfficeChat.BoardSounds.Wave(soundId, gainPercent));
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
        $result = $compiler.CompileAssemblyFromSource($options, [string[]]@($source,(Get-AgentBoardSoundsSource)))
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
        [ValidateRange(1, 30)][int]$TimeoutSeconds = 5,
        [ValidateRange(0, 400)][int]$GainPercent = 200,
        [ValidateSet('fart','bell','pulse','rise','mute')][string]$SoundId = 'fart'
    )
    $filename = $null
    if ($PSBoundParameters.ContainsKey('Path')) {
        $file = Get-Item -LiteralPath $Path -ErrorAction Stop
        if ($file -isnot [IO.FileInfo]) { throw 'Playback requires a file.' }
        $filename = $file.FullName
    }
    Initialize-AgentSpeaker
    return ,([CodexLan.SpeakerAudio]::Start($EndpointId, $filename, $TimeoutSeconds, $GainPercent, $SoundId))
}

function Invoke-SpeakerPlayback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EndpointId,
        [ValidateNotNullOrEmpty()][string]$Path,
        [ValidateRange(1, 30)][int]$TimeoutSeconds = 5,
        [ValidateRange(0, 400)][int]$GainPercent = 200,
        [ValidateSet('fart','bell','pulse','rise','mute')][string]$SoundId = 'fart'
    )
    $task = Start-SpeakerPlayback @PSBoundParameters
    $null = $task.GetAwaiter().GetResult()
}

