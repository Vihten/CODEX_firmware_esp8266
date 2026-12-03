# Windows PowerShell 5.1. The release builder embeds this file at script scope.
function Initialize-ChatPeerWire {
    if ('CodexLan.PeerWireV1' -as [type]) { return }
    Add-Type -ReferencedAssemblies System.dll,System.Core.dll,System.Security.dll,System.Web.Extensions.dll -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Net;
using System.Net.Security;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace CodexLan {
public sealed class PeerWireV1 : IDisposable {
    const string Version = "LFPEER1";
    const int MaxFrame = 2048, DeadlineMs = 4500, MaxPeers = 64;
    const long MaxClockSkewMs = 300000;
    static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
    readonly object gate = new object();
    readonly X509Certificate2 cert;
    readonly string root, id, name;
    readonly IPAddress bind;
    readonly IPAddress discoveryAddress;
    readonly int discoveryPort;
    volatile HashSet<Guid> physical = new HashSet<Guid>();
    readonly TcpListener listener;
    readonly UdpClient udp;
    readonly Thread discovery;
    readonly Thread[] receivers = new Thread[4];
    readonly HashSet<TcpClient> active = new HashSet<TcpClient>();
    volatile bool stopped;
    public volatile string AgentVersion;
    static bool ValidRelease(string value) { return value != null && Regex.IsMatch(value, @"\A(?:[0-9]{14}|-)\z"); }
    string Release { get { return ValidRelease(AgentVersion) ? AgentVersion : "-"; } }
    public string Pin { get; private set; }
    public int TcpPort { get; private set; }
    public string MailboxRoot { get { return root; } }
    public bool PhysicalLanCandidatesOnly { get { return discoveryAddress == null || IPAddress.IsLoopback(bind); } }
    public string LastReceiveError { get; private set; }

    public sealed class Row {
        public string id, name, pin, address;
        public string contact_utc, agent_version, last_error;
        public bool? file_capable;
        public bool online;
    }
    // Diagnostics only. Claimed fields of rejected beacons are unverified and never
    // influence trust, routing or delivery.
    public sealed class DiagRow {
        public string id, name, address, reason, detail;
        public long skew_ms, age_ms, count;
    }
    sealed class Observation {
        public string Id, Name, Address, Reason, Detail;
        public long SkewMs, Count;
        public readonly Stopwatch Age = Stopwatch.StartNew();
    }
    const int MaxObservations = 64;
    readonly object diagGate = new object();
    readonly Dictionary<string, Observation> observations = new Dictionary<string, Observation>();
    readonly Dictionary<string, Observation> sendErrors = new Dictionary<string, Observation>();
    void Note(Dictionary<string, Observation> table, string key, string claimedId, string claimedName,
              IPAddress address, string reason, string detail, long skewMs) {
        if (table == sendErrors && reason != "ok") {
            lock (gate) {
                Binding b;
                if (claimedId != null && trust.TryGetValue(claimedId,out b)) b.LastError = detail ?? reason;
            }
        }
        lock (diagGate) {
            Observation o;
            if (!table.TryGetValue(key, out o)) {
                if (table.Count >= MaxObservations) {
                    string oldest = table.OrderByDescending(x => x.Value.Age.ElapsedMilliseconds).First().Key;
                    table.Remove(oldest);
                }
                o = new Observation();
                table[key] = o;
            }
            o.Id = claimedId; o.Name = claimedName;
            o.Address = address == null ? null : address.ToString();
            o.Reason = reason; o.Detail = detail; o.SkewMs = skewMs;
            o.Count++;
            o.Age.Restart();
        }
    }
    void NoteBeacon(string[] p, IPAddress source, string reason, string detail = null, long skewMs = 0) {
        string claimed = p != null && p.Length > 1 && ValidId(p[1]) ? p[1] : null;
        string claimedName = null;
        try { if (p != null && p.Length > 2) claimedName = Decode(p[2]); } catch (Exception) { }
        if (claimedName != null && (claimedName.Length > 128 || claimedName.Any(Char.IsControl))) claimedName = null;
        Note(observations, (claimed ?? "?") + "@" + source, claimed, claimedName, source, reason, detail, skewMs);
    }
    static DiagRow[] Snapshot(Dictionary<string, Observation> table) {
        return table.Values.OrderBy(x => x.Id).ThenBy(x => x.Address).Select(x => new DiagRow {
            id=x.Id, name=x.Name, address=x.Address, reason=x.Reason, detail=x.Detail,
            skew_ms=x.SkewMs, age_ms=x.Age.ElapsedMilliseconds, count=x.Count }).ToArray();
    }
    public DiagRow[] Observations() { lock (diagGate) return Snapshot(observations); }
    public DiagRow[] SendErrors() { lock (diagGate) return Snapshot(sendErrors); }
    // Discovery briefly clears lanLinks while refreshing it; diagnostics read a
    // separate snapshot published only after a completed refresh.
    volatile UnicastIPAddressInformation[] diagLinks = new UnicastIPAddressInformation[0];
    volatile bool linksKnown;
    public bool LanLinksKnown { get { return linksKnown; } }
    public string[] LanLinkText() {
        return diagLinks.Select(x => x.Address + "/" + MaskBits(x.IPv4Mask)).ToArray();
    }
    public string BindText { get { return bind.ToString(); } }
    public int DiscoveryPort { get { return discoveryPort; } }
    static int MaskBits(IPAddress mask) {
        int bits = 0;
        foreach (byte b in mask.GetAddressBytes()) for (int i = 7; i >= 0; i--) if ((b >> i & 1) != 0) bits++;
        return bits;
    }
    sealed class Location {
        public string Id, Name, Pin;
        public IPEndPoint Endpoint;
        public long Stamp;
        public readonly Stopwatch Age = Stopwatch.StartNew();
    }
    sealed class Binding {
        public string Name, Pin;
        public IPAddress Route;
        public string Contact, Release, LastError;
        public bool? Files;
        public long InfoStamp;
    }
    readonly Dictionary<string, Binding> trust = new Dictionary<string, Binding>();
    readonly Dictionary<string, Location> locations = new Dictionary<string, Location>();
    // Discovery thread only. Refresh once per announcement, never per incoming datagram.
    UnicastIPAddressInformation[] lanLinks = new UnicastIPAddressInformation[0];
    // Discovery-thread only. Charge attempts even if the socket send fails.
    readonly Stopwatch replyClock = Stopwatch.StartNew();
    readonly Dictionary<string,long> lastReply = new Dictionary<string,long>();
    readonly Queue<long> recentReplies = new Queue<long>();
    bool ReserveReply(string pin) {
        long now = replyClock.ElapsedMilliseconds;
        foreach (string key in lastReply.Where(x=>now-x.Value >= 8000).Select(x=>x.Key).ToArray())
            lastReply.Remove(key);
        while (recentReplies.Count != 0 && now-recentReplies.Peek() >= 1000) recentReplies.Dequeue();
        if (lastReply.ContainsKey(pin) || recentReplies.Count >= 16) return false;
        recentReplies.Enqueue(now);
        lastReply[pin] = now;
        return true;
    }

    static void Require(bool ok, string message) {
        if (!ok) throw new InvalidDataException(message);
    }
    static bool ValidId(string s) { return s != null && Regex.IsMatch(s, @"\A[0-9A-F]{8}\z"); }
    static bool ValidName(string s) {
        return !String.IsNullOrWhiteSpace(s) && s.Length <= 128 && !s.Any(Char.IsControl);
    }
    static void CheckMessage(string uuid, string body) {
        CheckUuid(uuid);
        Require(!String.IsNullOrEmpty(body) && body.Length <= 512 && Utf8.GetByteCount(body) <= 512 &&
            !body.Any(c => c != '\n' && Char.IsControl(c)), "Invalid message text");
    }
    static void CheckUuid(string uuid) {
        Guid parsed;
        Require(Guid.TryParseExact(uuid, "D", out parsed) && parsed.ToString("D") == uuid, "Invalid message ID");
    }
    static string Fingerprint(X509Certificate c) {
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(c.GetRawCertData())).Replace("-", "");
    }
    static bool Current(X509Certificate2 c) {
        return c.NotBefore.ToUniversalTime() <= DateTime.UtcNow && c.NotAfter.ToUniversalTime() > DateTime.UtcNow;
    }
    static string B64(string s) { return Convert.ToBase64String(Utf8.GetBytes(s)); }
    static string Decode(string s) { return Utf8.GetString(Convert.FromBase64String(s)); }
    readonly string downloadsOverride;
    [DllImport("shell32.dll")]
    static extern int SHGetKnownFolderPath(ref Guid folder, uint flags, IntPtr token, out IntPtr path);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFile(string path,uint access,uint share,
        IntPtr security,uint disposition,uint flags,IntPtr template);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern uint GetFinalPathNameByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle handle,
        StringBuilder buffer,uint length,uint flags);

    static string NormalizeDownloads(string path) {
        if (path!=null && path.StartsWith(@"\\?\UNC\",StringComparison.OrdinalIgnoreCase))
            path=@"\\"+path.Substring(8);
        else if (path!=null && path.StartsWith(@"\\?\",StringComparison.Ordinal))
            path=path.Substring(4);
        Require(!String.IsNullOrWhiteSpace(path) &&
            Regex.IsMatch(path,@"\A(?:[A-Za-z]:[\\/]|\\\\[^\\?.][^\\]*\\[^\\]+)"),"Invalid Downloads folder");
        string full=Path.GetFullPath(path);
        string volume=Path.GetPathRoot(full);
        return full.Length<=volume.Length ? volume : full.TrimEnd('\\');
    }
    static string ConfiguredDownloads() {
        Guid downloads=new Guid("374DE290-123F-4565-9164-39C4925E467B");
        IntPtr path;
        // DONT_VERIFY returns the user's configured, possibly redirected destination
        // even if the directory has not been created or the share is temporarily offline.
        int hr=SHGetKnownFolderPath(ref downloads,0x4000,IntPtr.Zero,out path);
        try {
            if (hr>=0 && path!=IntPtr.Zero) return Marshal.PtrToStringUni(path);
        } finally { Marshal.FreeCoTaskMem(path); }
        using (var folders=Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
            @"Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders")) {
            object configured=folders==null ? null : folders.GetValue(downloads.ToString("B"));
            if (configured!=null) return (string)configured;
        }
        string profile=Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        Require(!String.IsNullOrEmpty(profile),"Missing user profile");
        return Path.Combine(profile,"Downloads");
    }
    public static string DownloadsDirectory(string fixture) {
        string folder=NormalizeDownloads(String.IsNullOrEmpty(fixture) ? ConfiguredDownloads() : fixture);
        Directory.CreateDirectory(folder);
        for (var dir=new DirectoryInfo(folder);dir!=null;dir=dir.Parent) {
            if ((dir.Attributes&FileAttributes.ReparsePoint)==0) continue;
            // Resolve the locally configured directory once. Subsequent filename and
            // journal operations use the physical directory, independent of the junction.
            using (var handle=CreateFile(folder,0,7,IntPtr.Zero,3,0x02000000,IntPtr.Zero)) {
                if (handle.IsInvalid) throw new IOException("Cannot open Downloads folder");
                var buffer=new StringBuilder(32768);
                uint length=GetFinalPathNameByHandle(handle,buffer,(uint)buffer.Capacity,0);
                if (length==0 || length>=buffer.Capacity) throw new IOException("Cannot resolve Downloads folder");
                return NormalizeDownloads(buffer.ToString());
            }
        }
        return folder;
    }
    public PeerWireV1(string mailbox, string client, string displayName, X509Certificate2 certificate,
                      IPAddress local, IPAddress target, int discoveryPort, int tcpPort, string[] adapterIds) : this(mailbox,client,displayName,certificate,local,target,discoveryPort,tcpPort,adapterIds,null) { }
    public PeerWireV1(string mailbox, string client, string displayName, X509Certificate2 certificate,
                      IPAddress local, IPAddress target, int discoveryPort, int tcpPort, string[] adapterIds,string downloadsDirectory) {
        downloadsOverride = downloadsDirectory;
        Require(ValidId(client) && ValidName(displayName), "Invalid local identity");
        root = Path.GetFullPath(mailbox);
        foreach (var sub in new [] {"inbox","seen"}) {
            var dir = new DirectoryInfo(Path.Combine(root,sub));
            Require(dir.Exists, "Initialize private mailbox first");
            for (; dir != null; dir = dir.Parent)
                Require((dir.Attributes & FileAttributes.ReparsePoint) == 0, "Reparse mailbox rejected");
        }
        id = client; name = displayName; cert = certificate;
        Require(cert.HasPrivateKey && Current(cert), "Invalid local certificate");
        Pin = Fingerprint(cert);
        bind = local;
        discoveryAddress = target;
        this.discoveryPort = discoveryPort;
        foreach (string adapter in adapterIds) physical.Add(Guid.Parse(adapter));
        listener = new TcpListener(local,tcpPort);
        udp = new UdpClient(AddressFamily.InterNetwork);
        try {
            listener.ExclusiveAddressUse = true;
            listener.Start(8);
            TcpPort = ((IPEndPoint)listener.LocalEndpoint).Port;
            udp.ExclusiveAddressUse = true;
            udp.Client.Bind(new IPEndPoint(local,discoveryPort));
            udp.EnableBroadcast = true;
            discovery = new Thread(Discover) { IsBackground = true };
            for (int i=0; i<receivers.Length; i++) {
                receivers[i] = new Thread(Serve) { IsBackground = true };
                receivers[i].Start();
            }
            discovery.Start();
        } catch { Dispose(); throw; }
    }

    public void Trust(string peer, string displayName, string pin) {
        Require(ValidId(peer) && peer != id && ValidName(displayName) && pin != null &&
            Regex.IsMatch(pin, @"\A[0-9A-F]{64}\z") && pin != Pin, "Invalid peer binding");
        lock (gate) {
            Require(!stopped && (trust.ContainsKey(peer) || trust.Count < MaxPeers), "Trust table unavailable");
            Require(!trust.Any(x => x.Key != peer && x.Value.Pin == pin), "Pin already bound");
            var binding = new Binding {Name=displayName, Pin=pin};
            Location seen;
            if (locations.TryGetValue(pin,out seen) && seen.Id == peer && seen.Name == displayName) {
                binding.Route = seen.Endpoint.Address;
                binding.Contact = DateTime.UtcNow.Subtract(seen.Age.Elapsed).ToString("o");
            }
            trust[peer] = binding;
        }
    }
    public void Remove(string peer) { lock (gate) trust.Remove(peer); }
    public void RestoreRoute(string peer, string pin, string address) {
        IPAddress ip;
        if (!IPAddress.TryParse(address,out ip) || ip.AddressFamily != AddressFamily.InterNetwork) return;
        lock (gate) {
            Binding b;
            if (trust.TryGetValue(peer,out b) && b.Pin == pin && b.Route == null) b.Route = ip;
        }
    }
    public void RefreshAdapters(string[] adapterIds) {
        physical = new HashSet<Guid>(adapterIds.Select(Guid.Parse));
    }
    bool Fresh(Location loc) { return loc.Age.ElapsedMilliseconds < 16000; }
    bool Bound(Location loc) {
        Binding b;
        return trust.TryGetValue(loc.Id,out b) && b.Pin == loc.Pin && b.Name == loc.Name;
    }
    Location Find(string peer, Binding b) {
        Location loc;
        return locations.TryGetValue(b.Pin, out loc) && loc.Id == peer && loc.Name == b.Name &&
            loc.Age.ElapsedMilliseconds < 40000 ? loc : null;
    }
    public Row[] Roster() {
        lock (gate) return trust.Select(x => new Row {id=x.Key, name=x.Value.Name, pin=x.Value.Pin,
            contact_utc=x.Value.Contact, agent_version=x.Value.Release, file_capable=x.Value.Files, last_error=x.Value.LastError,
            address=x.Value.Route == null ? null : x.Value.Route.ToString(), online=Find(x.Key,x.Value)!=null}).ToArray();
    }
    public Row[] Candidates() {
        lock (gate) return locations.Values.Where(Fresh).Where(x => !trust.ContainsKey(x.Id) && locations.Values.Count(y => y.Id == x.Id && Fresh(y)) == 1).Select(x => new Row {
            id=x.Id, name=x.Name, pin=x.Pin, address=x.Endpoint.Address.ToString(), online=true
        }).ToArray();
    }

    byte[] Beacon(bool reply = false, bool info = false) {
        // A leading '+' marks a terminal reply inside the signature. Legacy LFPEER1
        // readers parse the same positive Int64 and accept it as ordinary presence.
        string data = String.Join("|", Version, id, B64(name), TcpPort.ToString(),
            (reply ? "+" : "") + DateTimeOffset.UtcNow.ToUnixTimeMilliseconds().ToString(),
            Convert.ToBase64String(cert.RawData));
        if (info) data += "|" + Release + "|FILE1";
        using (RSA key = cert.GetRSAPrivateKey()) {
            byte[] signature = key.SignData(Utf8.GetBytes(data),HashAlgorithmName.SHA256,RSASignaturePadding.Pkcs1);
            return Utf8.GetBytes(data + "|" + Convert.ToBase64String(signature));
        }
    }
    void AcceptBeacon(byte[] packet, int size, IPEndPoint source) {
        if (size > 4096) return;
        string data;
        try { data = Utf8.GetString(packet,0,size); } catch (ArgumentException) { return; }
        var p = data.Split('|');
        bool info = p.Length == 9 && ValidRelease(p[6]) && (p[7] == "FILE1" || p[7] == "NONE");
        if ((!info && p.Length != 7) || p[0] != Version) return;
        if (p[1] == id) return;
        if (!LocalPeer(source.Address)) {
            NoteBeacon(p, source.Address, "outside-lan", "source is not a host in this PC's LAN subnet");
            return;
        }
        int port; long stamp;
        if (!ValidId(p[1]) || !Int32.TryParse(p[3],out port) || port < 1 || port > 65535 ||
            !Int64.TryParse(p[4],out stamp)) { NoteBeacon(p, source.Address, "malformed"); return; }
        long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        // Office PCs often drift tens of seconds between Windows time syncs. Five minutes
        // keeps such peers visible; replay is still bounded by the signature and by the
        // per-key monotonic stamp check below, and delivery always requires the pinned TLS key.
        if (stamp < now-MaxClockSkewMs || stamp > now+MaxClockSkewMs) {
            NoteBeacon(p, source.Address, "clock-skew", "clock differs by more than 5 min", stamp-now);
            return;
        }
        string displayName;
        try { displayName = Decode(p[2]); } catch (Exception) { NoteBeacon(p, source.Address, "malformed"); return; }
        if (!ValidName(displayName)) { NoteBeacon(p, source.Address, "malformed", "invalid name"); return; }
        byte[] raw;
        try { raw = Convert.FromBase64String(p[5]); } catch (FormatException) { NoteBeacon(p, source.Address, "malformed"); return; }
        if (X509Certificate2.GetCertContentType(raw) != X509ContentType.Cert) { NoteBeacon(p, source.Address, "malformed", "certificate"); return; }
        using (var remote = new X509Certificate2(raw)) {
            string pin = Fingerprint(remote);
            if (pin == Pin) return;
            if (!Current(remote)) { NoteBeacon(p, source.Address, "certificate-expired"); return; }
            bool terminal = p[4][0] == '+';
            lock (gate) {
                Location old;
                if (info) {
                    Binding b;
                    if (!trust.TryGetValue(p[1],out b) || b.Name != displayName || b.Pin != pin || stamp <= b.InfoStamp) return;
                } else if (locations.TryGetValue(pin,out old) && stamp <= old.Stamp) return;
            }
            using (var key = remote.GetRSAPublicKey()) {
                byte[] signature;
                try { signature = Convert.FromBase64String(p[p.Length-1]); } catch (FormatException) { signature = null; }
                if (key == null || key.KeySize != 2048 || signature == null || !key.VerifyData(
                    Utf8.GetBytes(data.Substring(0,data.LastIndexOf('|'))),signature,
                    HashAlgorithmName.SHA256,RSASignaturePadding.Pkcs1)) {
                    NoteBeacon(p, source.Address, "bad-signature");
                    return;
                }
            }
            bool reply;
            string rejected = null, detail = null;
            lock (gate) {
                Binding b;
                // Check the current bindings when committing discovery, including terminal replies.
                var other = trust.FirstOrDefault(x=>x.Value.Pin == pin && x.Key != p[1]);
                trust.TryGetValue(p[1],out b);
                if (info) {
                    if (b != null && b.Pin == pin && b.Name == displayName && stamp > b.InfoStamp) {
                        b.InfoStamp = stamp;
                        b.Release = p[6] == "-" ? null : p[6];
                        b.Files = p[7] == "FILE1";
                        b.Contact = DateTime.UtcNow.ToString("o");
                    }
                    return;
                }
                if (other.Value != null) {
                    rejected = "key-bound-to-other-id"; detail = "trusted as " + other.Key;
                } else if (b != null && b.Pin != pin) {
                    rejected = "key-changed"; detail = "trusted " + b.Pin.Substring(0,16) + ", received " + pin.Substring(0,16);
                } else if (b != null && b.Name != displayName) {
                    rejected = "name-changed"; detail = "trusted as '" + b.Name + "'";
                }
                if (rejected == null) {
                    if (b != null) { b.Route = source.Address; b.Contact = DateTime.UtcNow.ToString("o"); }
                    foreach (var k in locations.Where(x=>!Fresh(x.Value) &&
                        (!Bound(x.Value) || x.Value.Age.ElapsedMilliseconds >= 300000)).Select(x=>x.Key).ToArray())
                        locations.Remove(k);
                    if (!locations.ContainsKey(pin) && locations.Count >= MaxPeers) {
                        var victim = trust.Values.Any(x=>x.Pin == pin) ?
                            locations.Keys.FirstOrDefault(k=>!trust.Values.Any(x=>x.Pin == k)) : null;
                        if (victim == null) rejected = "table-full";
                        else locations.Remove(victim);
                    }
                }
                if (rejected == null) {
                    locations[pin] = new Location {Id=p[1],Name=displayName,Pin=pin,
                        Endpoint=new IPEndPoint(source.Address,port),Stamp=stamp};
                    reply = !terminal && ReserveReply(pin);
                } else reply = false;
            }
            NoteBeacon(p, source.Address, rejected ?? "ok", detail, stamp-now);
            if (reply) Announce(Beacon(true),source.Address);
        }
    }
    IEnumerable<UnicastIPAddressInformation> ActiveLanLinks() {
        foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces()) {
            Guid guid;
            if (adapter.OperationalStatus != OperationalStatus.Up || !Guid.TryParse(adapter.Id,out guid) ||
                !(physical.Contains(guid) || (discoveryAddress != null && !bind.Equals(IPAddress.Any)))) continue;
            foreach (var item in adapter.GetIPProperties().UnicastAddresses) {
                if (item.Address.AddressFamily != AddressFamily.InterNetwork || item.IPv4Mask == null ||
                    (!bind.Equals(IPAddress.Any) && !bind.Equals(item.Address))) continue;
                var ip = item.Address.GetAddressBytes();
                var mask = item.IPv4Mask.GetAddressBytes();
                bool lan = ip[0]==10 || (ip[0]==172 && ip[1]>=16 && ip[1]<=31) || (ip[0]==192 && ip[1]==168);
                if (!lan || mask[0]==0 || mask[3]>=254) continue;
                yield return item;
            }
        }
    }
    static bool SameLanHost(IPAddress target, IPAddress address, IPAddress subnetMask) {
        if (target.AddressFamily != AddressFamily.InterNetwork || target.Equals(address)) return false;
        var peer = target.GetAddressBytes();
        var ip = address.GetAddressBytes();
        var mask = subnetMask.GetAddressBytes();
        bool network = true, broadcast = true;
        for (int i=0;i<4;i++) {
            if (((peer[i] ^ ip[i]) & mask[i]) != 0) return false;
            int host = peer[i] & (255 ^ mask[i]);
            network &= host == 0;
            broadcast &= host == (255 ^ mask[i]);
        }
        return !network && !broadcast;
    }
    bool LocalPeer(IPAddress address) {
        if (IPAddress.IsLoopback(bind))
            return IPAddress.IsLoopback(address) && !address.Equals(bind);
        return lanLinks.Any(link => SameLanHost(address,link.Address,link.IPv4Mask));
    }
    void Announce(byte[] packet, IPAddress replyTo = null) {
        if (discoveryAddress != null && (replyTo == null ||
            (IPAddress.IsLoopback(bind) && LocalPeer(replyTo)))) {
            udp.Send(packet,packet.Length,new IPEndPoint(replyTo ?? discoveryAddress,discoveryPort));
            return;
        }
        foreach (var item in lanLinks) {
            if (replyTo != null && !SameLanHost(replyTo,item.Address,item.IPv4Mask)) continue;
            var ip = item.Address.GetAddressBytes();
            var mask = item.IPv4Mask.GetAddressBytes();
            for (int i=0;i<4;i++) ip[i] |= (byte)~mask[i];
            try {
                using (var outbound = new UdpClient(new IPEndPoint(item.Address,0))) {
                    outbound.EnableBroadcast = replyTo == null;
                    outbound.Send(packet,packet.Length,new IPEndPoint(replyTo ?? new IPAddress(ip),discoveryPort));
                    if (replyTo != null) return;
                }
            } catch (SocketException) { }
        }
    }
    void Discover() {
        var clock = Stopwatch.StartNew();
        long next = 0, nextDirect = 0;
        var buffer = new byte[4097];
        while (!stopped) {
            try {
                if (clock.ElapsedMilliseconds >= next) {
                    next = clock.ElapsedMilliseconds + 4000;
                    lanLinks = new UnicastIPAddressInformation[0];
                    if (!IPAddress.IsLoopback(bind)) lanLinks = ActiveLanLinks().ToArray();
                    diagLinks = lanLinks;
                    linksKnown = true;
                    var packet = Beacon();
                    var info = Beacon(false,true);
                    Announce(packet);
                    Announce(info);
                    if (clock.ElapsedMilliseconds >= nextDirect) {
                        nextDirect = clock.ElapsedMilliseconds + 12000;
                        IPAddress[] targets;
                        lock (gate) targets = trust.Where(x => {
                            if (x.Value.Route == null) return false;
                            Location loc = Find(x.Key,x.Value);
                            return loc == null || loc.Age.ElapsedMilliseconds >= 8000;
                        }).Select(x => x.Value.Route).Distinct().ToArray();
                        foreach (var target in targets) { Announce(packet,target); Announce(info,target); }
                    }
                }
                if (!udp.Client.Poll(250000,SelectMode.SelectRead)) continue;
                EndPoint source = new IPEndPoint(IPAddress.Any,0);
                int n = udp.Client.ReceiveFrom(buffer,ref source);
                AcceptBeacon(buffer,n,(IPEndPoint)source);
            } catch (Exception) { if (stopped) break; }
            Thread.Sleep(15);
        }
    }
    static byte[] Exact(Stream stream, int n) {
        var data = new byte[n];
        for (int offset=0; offset<n;) {
            int read = stream.Read(data,offset,n-offset);
            if (read == 0) throw new EndOfStreamException();
            offset += read;
        }
        return data;
    }
    static string[] ReadFrame(Stream stream) {
        byte[] header = Exact(stream,2);
        int n = header[0]*256 + header[1];
        Require(n > 0 && n <= MaxFrame, "Invalid peer frame length");
        return Utf8.GetString(Exact(stream,n)).Split('|');
    }
    static void Frame(Stream stream, params string[] fields) {
        byte[] data = Utf8.GetBytes(String.Join("|",fields));
        Require(data.Length <= MaxFrame, "Oversized peer frame");
        stream.Write(new byte[]{(byte)(data.Length>>8),(byte)data.Length},0,2);
        stream.Write(data,0,data.Length);
        stream.Flush();
    }
    bool AcceptCert(X509Certificate candidate, string expected) {
        if (candidate == null) return false;
        using (var c = new X509Certificate2(candidate)) {
            string pin = Fingerprint(c);
            if (!Current(c) || pin == Pin) return false;
            lock (gate) return !stopped && trust.Any(x=>x.Value.Pin == pin && (expected == null || expected == x.Key));
        }
    }
    static void CheckTls(SslStream tls) {
        Require(tls.IsSigned && tls.IsEncrypted && tls.IsMutuallyAuthenticated && tls.RemoteCertificate != null,
                "Mutual TLS required");
    }
    string AssertBinding(string peer, string pin) {
        Binding b;
        Require(!stopped && peer != id && trust.TryGetValue(peer,out b) && trust[peer].Pin == pin,
                "Peer certificate binding rejected");
        return trust[peer].Name;
    }
    bool AlreadyDelivered(string path, string uuid, string sender, string pin, string body) {
        try {
            using (var f = new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read|FileShare.Delete)) {
                Require(f.Length > 0 && f.Length <= 8192 &&
                    (File.GetAttributes(path) & FileAttributes.ReparsePoint) == 0, "Invalid receipt record");
                var json = Utf8.GetString(Exact(f,(int)f.Length)).TrimStart('\uFEFF');
                var record = new JavaScriptSerializer {MaxJsonLength=8192,RecursionLimit=4}
                    .Deserialize<Dictionary<string,object>>(json);
                Require((string)record["id"]==uuid && (string)record["sender_id"]==sender &&
                    record.ContainsKey("sender_fingerprint") && (string)record["sender_fingerprint"]==pin && !record.ContainsKey("attachment") && (string)record["text"]==body, "Message ID conflict");
                return true;
            }
        } catch (FileNotFoundException) { return false; }
    }
    void Deliver(string uuid, string sender, string senderName, string pin, string body) {
        string inbox = Path.Combine(root,"inbox");
        string path = Path.Combine(inbox,uuid+".json");
        string seen = Path.Combine(root,"seen",uuid+".json");
        Require(!receivingFiles.Contains(uuid) && !File.Exists(FileJournal(uuid)),"Message ID conflict");
        // The tray moves inbox to seen in this direction. Hold an open read handle across the move.
        if (AlreadyDelivered(path,uuid,sender,pin,body) || AlreadyDelivered(seen,uuid,sender,pin,body)) return;
        Require(Directory.EnumerateFiles(inbox,"*.json").Take(64).Count()<64,"Inbox full");
        byte[] data = Utf8.GetBytes(new JavaScriptSerializer().Serialize(new {
            id=uuid, sender_id=sender, sender_name=senderName, sender_fingerprint=pin, text=body
        }));
        string temp = Path.Combine(inbox,Guid.NewGuid().ToString("N")+".tmp");
        try {
            using (var f = new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {
                f.Write(data,0,data.Length);
                f.Flush(true);
            }
            File.Move(temp,path);
        } finally { File.Delete(temp); }
    }
    readonly object chimeGate = new object();
    const int MaxChimeRecords = 128, ChimeQueryBudgetMs = 1800;
    public void PruneChimeRecords() {
        lock (chimeGate) lock (gate) PruneChimeRecordsLocked();
    }
    void PruneChimeRecordsLocked() {
        var cutoff = DateTime.UtcNow.AddMinutes(-15);
        foreach (string folder in new[]{"chime-owners","chime-pending","chime-claimed"}) {
            var dir = new DirectoryInfo(Path.Combine(root,folder));
            if (!dir.Exists) continue;
            Require((dir.Attributes & FileAttributes.ReparsePoint)==0,"Invalid chime directory");
            foreach (var file in dir.EnumerateFiles()) {
                if ((file.Extension==".json" || file.Extension==".tmp") && file.LastWriteTimeUtc<cutoff)
                    file.Delete();
            }
        }
    }
    static int RecordCount(string path) {
        return Directory.EnumerateFiles(Path.GetDirectoryName(path)).Take(MaxChimeRecords).Count();
    }
    bool chimeEligible, chimeActive;
    public void SetChimeEligible(bool eligible) { SetChimeEligible(eligible,false); }
    public void SetChimeEligible(bool eligible,bool activeEndpoint) {
        lock (gate) { chimeEligible = eligible; chimeActive = eligible && activeEndpoint; }
    }

    static void CheckChime(string device, string uuid) {
        Require(device != null && Regex.IsMatch(device, @"\A[0-9A-F]{6}\z"), "Invalid board identity");
        CheckUuid(uuid);
    }
    string ChimePath(string folder, string device, string sender, string uuid) {
        var dir = Directory.CreateDirectory(Path.Combine(root,folder));
        Require((dir.Attributes & FileAttributes.ReparsePoint)==0, "Invalid chime directory");
        return Path.Combine(dir.FullName,device+"-"+sender+"-"+uuid+".json");
    }
    static void CreateRecord(string path, object record,bool replace=false) {
        string temp = Path.Combine(Path.GetDirectoryName(path),Guid.NewGuid().ToString("N")+".tmp");
        try {
            byte[] data = Utf8.GetBytes(new JavaScriptSerializer().Serialize(record));
            using (var f = new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {
                f.Write(data,0,data.Length);
                f.Flush(true);
            }
            if (replace) File.Replace(temp,path,null);
            else File.Move(temp,path);
        } finally { File.Delete(temp); }
    }
    // A retry of an existing claim needs no new mailbox space.
    string ChimeStatus(string pending,string claimed) {
        if (File.Exists(pending) || File.Exists(claimed)) return "QUEUED";
        return chimeEligible && RecordCount(pending)+RecordCount(claimed)<MaxChimeRecords ? "ELIGIBLE" : "INELIGIBLE";
    }
    // Called under gate after binding verification, or directly by the local coordinator.
    string CheckOrQueueChime(string device,string sender,string uuid,bool commit,bool ranked=false) {
        string pending = ChimePath("chime-pending",device,sender,uuid);
        string claimed = ChimePath("chime-claimed",device,sender,uuid);
        string status = ChimeStatus(pending,claimed);
        if (!commit && status!="INELIGIBLE") return ranked && chimeActive ? "ACTIVE" : "ELIGIBLE";
        if (status!="ELIGIBLE") return status;
        CreateRecord(pending,new {device=device,sender_id=sender,id=uuid});
        return "QUEUED";
    }
    // Only the board worker records delivered after validating the board send receipt.
    void RequireBoardReceipt(string device,string uuid) {
        string folder = Path.Combine(root,"board-attempts");
        Require((File.GetAttributes(folder) & FileAttributes.ReparsePoint)==0,"Invalid board journal directory");
        string path = Path.Combine(folder,uuid+".json");
        Require((File.GetAttributes(path) & FileAttributes.ReparsePoint)==0,"Invalid board journal");
        // The board polls for display for ten minutes. Expire authorizations before
        // the fifteen-minute deduplication history can be pruned.
        var age = DateTime.UtcNow - File.GetLastWriteTimeUtc(path);
        Require(age>=TimeSpan.Zero && age<TimeSpan.FromMinutes(11),"Expired board receipt");
        using (var f = new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read|FileShare.Delete)) {
            Require(f.Length>0 && f.Length<=8192,"Invalid board journal size");
            var record = new JavaScriptSerializer {MaxJsonLength=8192,RecursionLimit=8}
                .Deserialize<Dictionary<string,object>>(Utf8.GetString(Exact(f,(int)f.Length)).TrimStart('\uFEFF'));
            var targets = record["targets"] as System.Collections.IList;
            var board = targets!=null && targets.Count==1 ? targets[0] as Dictionary<string,object> : null;
            Require((string)record["id"]==uuid && board!=null && (string)board["id"]=="board" &&
                (string)board["state"]=="delivered" && (string)board["device"]==device &&
                Regex.IsMatch((string)board["boot"],@"\A[0-9a-f]{16}\z"),"Accepted board receipt required");
        }
    }
    Row FindChimePeer(string device,string uuid,HashSet<string> declined,Stopwatch clock,Row fallback) {
        var rows = Roster().Where(x=>x.online && !declined.Contains(x.id)).OrderBy(x=>x.id,StringComparer.Ordinal).ToArray();
        Row activePeer = null;
        // Keep local, then preferred-PC order for connected-only fallbacks.
        foreach (var group in rows.GroupBy(x=>x.id=="885277C6" || x.id=="BD1A6B88").OrderByDescending(g=>g.Key)) {
            Parallel.ForEach(group,new ParallelOptions {MaxDegreeOfParallelism=4},(row,loop)=>{
                long deadline = Math.Min(ChimeQueryBudgetMs,clock.ElapsedMilliseconds+600);
                IPAddress target;
                foreach (string op in new [] {"CHIME_QUERY_V2","CHIME_QUERY"}) {
                    int left = (int)(deadline-clock.ElapsedMilliseconds);
                    if (left<=0 || loop.IsStopped) return;
                    string status;
                    try { status = Exchange(row.id,uuid,null,out target,op,device,row.pin,left); }
                    catch (Exception) { continue; } // A legacy receiver closes on the new query.
                    if (status=="ACTIVE") {
                        Interlocked.CompareExchange(ref activePeer,row,null);
                        loop.Stop();
                    } else if (status=="ELIGIBLE") Interlocked.CompareExchange(ref fallback,row,null);
                    return;
                }
            });
            if (activePeer!=null || clock.ElapsedMilliseconds>=ChimeQueryBudgetMs) break;
        }
        return activePeer ?? fallback;
    }
    public string SendBoardChime(string device,string uuid) {
        CheckChime(device,uuid);
        RequireBoardReceipt(device,uuid);
        lock (chimeGate) {
            string path = ChimePath("chime-owners",device,id,uuid);
            var clock = Stopwatch.StartNew();
            var declined = new HashSet<string>();
            while (clock.ElapsedMilliseconds<ChimeQueryBudgetMs) {
                string owner, pin;
                bool recovered = File.Exists(path);
                if (recovered) {
                    var record = new JavaScriptSerializer().Deserialize<Dictionary<string,string>>(File.ReadAllText(path,Utf8));
                    owner = record["owner"]; pin = record["pin"];
                } else {
                    if (RecordCount(path)>=MaxChimeRecords) return null;
                    string local;
                    lock (gate) local = declined.Contains(id) ? "INELIGIBLE" : CheckOrQueueChime(device,id,uuid,false,true);
                    Row row = local=="INELIGIBLE" ? null : new Row {id=id,pin=Pin};
                    if (local!="ACTIVE") row = FindChimePeer(device,uuid,declined,clock,row);
                    if (row==null) return null;
                    owner=row.id; pin=row.pin;
                    CreateRecord(path,new {owner=owner,pin=pin});
                }
                string result;
                if (owner==id) {
                    lock (gate) {
                        Require(!stopped && pin==Pin,"Local chime identity changed");
                        result=CheckOrQueueChime(device,id,uuid,true);
                    }
                } else {
                    // Exceptions (including a lost ACK) leave this exact owner and pin on disk.
                    IPAddress target;
                    result=Exchange(owner,uuid,null,out target,"CHIME",device,pin,900);
                }
                if (result=="QUEUED") return owner;
                // A recovered assignment may still have an earlier commit in flight.
                // A negative answer to this retry cannot cancel that earlier request.
                if (recovered) return null;
                File.Delete(path);
                declined.Add(owner);
            }
            return null;
        }
    }
    const long MaxFileBytes = 100L * 1024 * 1024;
    const int FileDeadlineMs = 180000;
    readonly HashSet<string> receivingFiles = new HashSet<string>();
    public sealed class FileOffer {
        public string name, sha256, path;
        public long size;
    }
    public sealed class FileReceipt {
        public string id, sender_id, sender_name, sender_fingerprint, text;
        public FileOffer attachment;
    }
    public sealed class PendingFile {
        public FileReceipt receipt;
        public string temp;
    }
    static void CheckOffer(FileOffer offer,string uuid,string caption) {
        CheckUuid(uuid);
        if (caption!="") CheckMessage(uuid,caption);
        string leaf = offer.name;
        Require(!String.IsNullOrWhiteSpace(leaf) && leaf.Length<=120 && leaf==leaf.Trim() &&
            !leaf.EndsWith(".",StringComparison.Ordinal) && leaf.IndexOfAny(Path.GetInvalidFileNameChars())<0 &&
            !leaf.Any(c=>Char.IsControl(c) || Char.GetUnicodeCategory(c)==UnicodeCategory.Format) &&
            !Regex.IsMatch(leaf,@"\A(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[0-9\u00b9\u00b2\u00b3]) *(?:\.|\z)",
                RegexOptions.IgnoreCase|RegexOptions.CultureInvariant),"Invalid attachment name");
        Require(offer.size>=0 && offer.size<=MaxFileBytes && offer.sha256!=null &&
            Regex.IsMatch(offer.sha256,@"\A[0-9a-f]{64}\z"),"Invalid attachment metadata");
    }
    sealed class FileFailure : IOException {
        public readonly string Reason;
        public FileFailure(string reason) : base(reason) {
            Reason=reason;
            Data["ChatFileReason"]=reason;
        }
    }
    static bool RemoteFileReason(string reason) {
        switch (reason) {
            case "remote-save-io": case "remote-busy": case "remote-inbox-full":
            case "remote-integrity": case "remote-conflict": case "remote-rejected": return true;
            default: return false;
        }
    }
    static string CopyFileBytes(Stream input,Stream output,long length,bool verify,Action<long> progress=null) {
        var buffer = new byte[65536];
        long total=length;
        var clock=Stopwatch.StartNew();
        bool receiving=input is SslStream, saveFailed=false;
        using (var hash = verify ? SHA256.Create() : null) {
            while (length>0) {
                int read;
                try { read=input.Read(buffer,0,(int)Math.Min(length,buffer.Length)); }
                catch (IOException) {
                    throw new FileFailure(receiving ? "connection-lost" : verify ? "remote-save-io" : "local-source-io");
                }
                if (read==0) throw new FileFailure(receiving ? "connection-lost" : verify ? "remote-save-io" : "local-source-io");
                if (hash!=null) hash.TransformBlock(buffer,0,read,buffer,0);
                if (!saveFailed) {
                    try { output.Write(buffer,0,read); }
                    catch (IOException) {
                        if (!receiving) throw;
                        // Drain the bounded upload so the sender can read the rejection.
                        saveFailed=true;
                    }
                }
                length-=read;
                if (progress!=null && (length==0 || clock.ElapsedMilliseconds>=250 || total-length==read)) {
                    progress(total-length);
                    clock.Restart();
                }
            }
            if (saveFailed) throw new FileFailure("remote-save-io");
            if (hash==null) return null;
            hash.TransformFinalBlock(buffer,0,0);
            return BitConverter.ToString(hash.Hash).Replace("-","").ToLowerInvariant();
        }
    }
    bool FileReply(Stream tls,string peer,string uuid,bool allowReady) {
        var ack = ReadFrame(tls);
        if (ack.Length<5 || ack[0]!=Version || ack[2]!=peer || ack[3]!=id || ack[4]!=uuid)
            throw new FileFailure("invalid-receipt");
        if (ack.Length==6 && ack[1]=="FILE1_ERROR" && RemoteFileReason(ack[5]))
            throw new FileFailure(ack[5]);
        if (ack.Length!=5 || (ack[1]!="FILE1_ACK" && (!allowReady || ack[1]!="FILE1_READY")))
            throw new FileFailure("invalid-receipt");
        return ack[1]=="FILE1_ACK";
    }
    public string SendFile(string recipient,string uuid,string path,string leaf,long size,string sha,string caption) {
        return SendFile(recipient,uuid,path,leaf,size,sha,caption,null);
    }
    public string SendFile(string recipient,string uuid,string path,string leaf,long size,string sha,string caption,Action<string,long> progress) {
        IPAddress target=null;
        string phase="invalid-attachment";
        try {
            var offer=new FileOffer {name=leaf,size=size,sha256=sha};
            CheckOffer(offer,uuid,caption);
            phase="local-source-io";
            using (var source=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read)) {
                Require(source.Length==size && (File.GetAttributes(path)&FileAttributes.ReparsePoint)==0,"Invalid staged attachment");
                phase="connection-lost";
                if (progress!=null) progress("waiting",0);
                string ack=ExchangeCore(recipient,uuid,caption,out target,"FILE1",null,null,DeadlineMs,source,offer,progress);
                Note(sendErrors,recipient,recipient,null,target,"ok",null,0);
                return ack;
            }
        } catch (Exception ex) {
            var failure=ex as FileFailure;
            string reason=failure!=null ? failure.Reason : phase;
            if (failure==null && phase=="connection-lost") {
                if (ex is SocketException) reason="connect-failed";
                else if (ex is AuthenticationException) reason="tls-rejected";
                else if (ex is InvalidDataException) {
                    if (ex.Message=="Peer offline") reason="peer-offline";
                    else if (ex.Message=="Invalid peer frame length") reason="invalid-receipt";
                    else reason="peer-untrusted";
                } else if (ex is DecoderFallbackException) reason="invalid-receipt";
            }
            Note(sendErrors,recipient ?? "?",recipient,null,target,reason,reason,0);
            throw new FileFailure(reason);
        }
    }
    string FileJournal(string uuid) { return Path.Combine(root,"file-"+uuid+".pending"); }
    static T ReadFileRecord<T>(string path) where T:class {
        try {
            using (var f=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read|FileShare.Delete)) {
                Require(f.Length>0 && f.Length<=8192 && (File.GetAttributes(path)&FileAttributes.ReparsePoint)==0,
                    "Invalid attachment record");
                return new JavaScriptSerializer {MaxJsonLength=8192,RecursionLimit=6}
                    .Deserialize<T>(Utf8.GetString(Exact(f,(int)f.Length)).TrimStart('\uFEFF'));
            }
        } catch (FileNotFoundException) { return null; }
    }
    static void MatchFile(FileReceipt actual,FileReceipt offered) {
        if (actual==null || actual.id!=offered.id || actual.sender_id!=offered.sender_id ||
            actual.sender_fingerprint!=offered.sender_fingerprint || actual.text!=offered.text ||
            actual.attachment==null || actual.attachment.name!=offered.attachment.name ||
            actual.attachment.size!=offered.attachment.size || actual.attachment.sha256!=offered.attachment.sha256)
            throw new FileFailure("remote-conflict");
    }
    string FileInbox(string uuid) { return Path.Combine(root,"inbox",uuid+".json"); }
    void FileInboxSpace() {
        if (Directory.EnumerateFiles(Path.Combine(root,"inbox"),"*.json").Take(64).Count()>=64) throw new FileFailure("remote-inbox-full");
    }
    // Journal precedes the no-replace rename. If the process exits between the
    // two moves, the staging name tells the retry which rename still needs doing.
    void PublishFile(FileReceipt receipt,string temp,string folder) {
        string journal = FileJournal(receipt.id);
        string leaf = receipt.attachment.name;
        for (int suffix=0;suffix<1000;suffix++) {
            string candidate = suffix==0 ? leaf : Path.GetFileNameWithoutExtension(leaf)+" ("+
                suffix.ToString(CultureInfo.InvariantCulture)+")"+Path.GetExtension(leaf);
            string dest = Path.Combine(folder,candidate);
            if (File.Exists(dest) || Directory.Exists(dest)) continue;
            receipt.attachment.path=dest;
            CreateRecord(journal,new PendingFile {receipt=receipt,temp=temp},true);
            try { File.Move(temp,dest); }
            catch (IOException) {
                if (!File.Exists(dest) && !Directory.Exists(dest)) throw;
                continue;
            }
            CreateRecord(FileInbox(receipt.id),receipt);
            File.Delete(journal);
            return;
        }
        throw new IOException("Too many Downloads filename collisions");
    }
    bool DeliveredFile(FileReceipt receipt) {
        string journal = FileJournal(receipt.id);
        var found = ReadFileRecord<FileReceipt>(FileInbox(receipt.id)) ??
            ReadFileRecord<FileReceipt>(Path.Combine(root,"seen",receipt.id+".json"));
        if (found!=null) {
            MatchFile(found,receipt);
            File.Delete(journal);
            return true;
        }
        return false;
    }
    bool RecoverFile(FileReceipt receipt,string folder) {
        string journal=FileJournal(receipt.id);
        var pending = ReadFileRecord<PendingFile>(journal);
        FileInboxSpace();
        if (pending==null) return false;
        MatchFile(pending.receipt,receipt);
        string dest = pending.receipt.attachment.path;
        Require((dest==null || String.Equals(Path.GetDirectoryName(dest),folder,StringComparison.OrdinalIgnoreCase)) && String.Equals(Path.GetDirectoryName(pending.temp),folder,StringComparison.OrdinalIgnoreCase) &&
            Regex.IsMatch(Path.GetFileName(pending.temp),@"\A\.lf-[a-f0-9]{32}\.partial\z"),"Invalid attachment journal");
        if (dest==null || File.Exists(pending.temp)) {
            // The rename never committed. Discard staging and request a clean stream.
            File.Delete(pending.temp);
            File.Delete(journal);
            return false;
        }
        // A user may replace or edit the destination before the peer retries.
        using (var saved=new FileStream(dest,FileMode.Open,FileAccess.Read,FileShare.Read)) {
            if (saved.Length!=receipt.attachment.size || (File.GetAttributes(dest)&FileAttributes.ReparsePoint)!=0 ||
                CopyFileBytes(saved,Stream.Null,saved.Length,true)!=receipt.attachment.sha256)
                throw new FileFailure("remote-integrity");
            lock (gate) {
                Require(AssertBinding(receipt.sender_id,receipt.sender_fingerprint)==receipt.sender_name,"Sender binding changed");
                FileInboxSpace();
                CreateRecord(FileInbox(receipt.id),pending.receipt);
                File.Delete(journal);
            }
        }
        return true;
    }
    void ReceiveFile(SslStream tls,string[] fields,Timer deadline) {
        long size;
        Require(fields.Length==10,"Invalid attachment frame");
        Require(Int64.TryParse(fields[8],NumberStyles.None,CultureInfo.InvariantCulture,out size),"Invalid attachment size");
        var receipt = new FileReceipt {id=fields[4],sender_id=fields[2],sender_name=Decode(fields[5]),
            sender_fingerprint=Fingerprint(tls.RemoteCertificate),text=Decode(fields[6]),
            attachment=new FileOffer {name=Decode(fields[7]),size=size,sha256=fields[9]}};
        CheckUuid(receipt.id);
        lock (gate) {
            Require(AssertBinding(receipt.sender_id,receipt.sender_fingerprint)==receipt.sender_name,"Sender name mismatch");
        }
        try {
            CheckOffer(receipt.attachment,receipt.id,receipt.text);
            lock (gate) {
                if (receivingFiles.Count>=2 || !receivingFiles.Add(receipt.id)) throw new FileFailure("remote-busy");
            }
            try { StoreFile(tls,receipt,deadline); }
            finally { lock (gate) receivingFiles.Remove(receipt.id); }
        } catch (Exception ex) {
            var failure=ex as FileFailure;
            string reason=failure!=null ? failure.Reason :
                ex is InvalidDataException ? "remote-rejected" : "remote-save-io";
            LastReceiveError=reason;
            if (RemoteFileReason(reason)) {
                lock (gate) AssertBinding(receipt.sender_id,receipt.sender_fingerprint);
                Frame(tls,Version,"FILE1_ERROR",id,receipt.sender_id,receipt.id,reason);
            }
            return;
        }
        Frame(tls,Version,"FILE1_ACK",id,receipt.sender_id,receipt.id);
    }
    void StoreFile(SslStream tls,FileReceipt receipt,Timer deadline) {
        if (DeliveredFile(receipt)) return;
        deadline.Change(FileDeadlineMs,Timeout.Infinite);
        string folder=DownloadsDirectory(downloadsOverride);
        if (RecoverFile(receipt,folder)) return;
        tls.ReadTimeout=15000;
        string journal=FileJournal(receipt.id);
        string staging=Path.Combine(folder,".lf-"+Guid.NewGuid().ToString("N")+".partial");
        lock (gate) {
            if (Directory.EnumerateFiles(root,"file-*.pending").Take(64).Count()>=64) throw new FileFailure("remote-busy");
            CreateRecord(journal,new PendingFile {receipt=receipt,temp=staging});
        }
        bool opened=false;
        try {
            using (var f=new FileStream(staging,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {
                opened=true;
                try { Frame(tls,Version,"FILE1_READY",id,receipt.sender_id,receipt.id); }
                catch (IOException) { throw new FileFailure("connection-lost"); }
                if (CopyFileBytes(tls,f,receipt.attachment.size,true)!=receipt.attachment.sha256)
                    throw new FileFailure("remote-integrity");
                f.Flush(true);
            }
            lock (gate) {
                Require(AssertBinding(receipt.sender_id,receipt.sender_fingerprint)==receipt.sender_name,"Sender binding changed");
                FileInboxSpace();
                PublishFile(receipt,staging,folder);
            }
        } finally {
            // After rename, retain any uncommitted journal for recovery on retry.
            if (!opened) File.Delete(journal);
            else if (File.Exists(staging)) {
                File.Delete(staging);
                File.Delete(journal);
            }
        }
    }
    void Receive(TcpClient client,Timer deadline) {
        using (var tls = new SslStream(client.GetStream(),false,
                (s,c,ch,e)=>AcceptCert(c,null))) {
            tls.AuthenticateAsServer(cert,true,SslProtocols.Tls12,false);
            CheckTls(tls);
            var p = ReadFrame(tls);
            Require(p.Length>=4 && p[0]==Version && ValidId(p[2]) && p[3]==id, "Invalid recipient or frame");
            var sender = p[2];
            if (p[1]=="INFO1") {
                Guid request;
                Require(p.Length==6 && Guid.TryParseExact(p[4],"D",out request),"Invalid diagnostic query");
                lock (gate) Require(AssertBinding(sender,Fingerprint(tls.RemoteCertificate))==Decode(p[5]),"Sender name mismatch");
                Frame(tls,Version,"INFO1_ACK",id,sender,p[4],Release,"FILE1");
                return;
            }
            if (p[1]=="FILE1") { ReceiveFile(tls,p,deadline); return; }
            if (p[1]=="CHIME_QUERY_V2" || p[1]=="CHIME_QUERY" || p[1]=="CHIME") {
                Require(p.Length==7,"Invalid chime frame");
                CheckChime(p[6],p[4]);
                string result;
                lock (gate) {
                    Require(AssertBinding(sender,Fingerprint(tls.RemoteCertificate))==Decode(p[5]),"Sender name mismatch");
                    result = CheckOrQueueChime(p[6],sender,p[4],p[1]=="CHIME",p[1]=="CHIME_QUERY_V2");
                }
                Frame(tls,Version,p[1]+"_ACK",id,sender,p[4],p[6],result);
                return;
            }
            Require(p.Length==7 && p[1]=="SEND","Invalid message frame");
            var senderName = Decode(p[5]);
            var body = Decode(p[6]);
            CheckMessage(p[4],body);
            lock (gate) {
                string pin = Fingerprint(tls.RemoteCertificate);
                string trustedName = AssertBinding(sender,pin);
                Require(trustedName == senderName, "Sender name mismatch");
                Deliver(p[4],sender,trustedName,pin,body);
            }
            Frame(tls,Version,"ACK",id,sender,p[4]);
        }
    }
    static void Close(object obj) {
        try { ((TcpClient)obj).Close(); } catch (ObjectDisposedException) { }
    }
    void Serve() {
        while (!stopped) {
            try {
                using (var client = listener.AcceptTcpClient()) {
                    lock (gate) {
                        if (stopped) return;
                        active.Add(client);
                    }
                    try {
                        using (var deadline = new Timer(Close,client,DeadlineMs,Timeout.Infinite)) Receive(client,deadline);
                    } finally { lock (gate) active.Remove(client); }
                }
            } catch (Exception ex) {
                if (stopped) break;
                LastReceiveError = ex.GetType().Name + ": " + ex.Message;
            }
        }
    }
    public Task<string> Probe(string recipient,string pin) {
        Require(pin != null && Regex.IsMatch(pin,@"\A[0-9A-F]{64}\z"),"Invalid diagnostic peer pin");
        return Task.Run(() => {
            IPAddress target;
            try {
                return Exchange(recipient,Guid.NewGuid().ToString(),null,out target,"INFO1",null,pin);
            } catch (Exception ex) {
                lock (gate) {
                    Binding b;
                    if (trust.TryGetValue(recipient,out b) && b.Pin==pin) b.LastError = ex.Message;
                }
                throw;
            }
        });
    }
    public string Send(string recipient,string uuid,string body) {
        IPAddress target = null;
        try {
            string receipt = Exchange(recipient,uuid,body,out target,"SEND",null,null);
            Note(sendErrors, recipient ?? "?", recipient, null, target, "ok", null, 0);
            return receipt;
        } catch (Exception ex) {
            string kind = ex is SocketException ? "connect-failed" :
                          ex is AuthenticationException ? "tls-rejected" :
                          ex is IOException || ex is ObjectDisposedException ? "connection-lost" : "rejected";
            Note(sendErrors, recipient ?? "?", recipient, null, target, kind, ex.GetType().Name + ": " + ex.Message, 0);
            throw;
        }
    }
    string Exchange(string recipient,string uuid,string body,out IPAddress target,string op,string device,string selectedPin,int timeoutMs=DeadlineMs) {
        return ExchangeCore(recipient,uuid,body,out target,op,device,selectedPin,timeoutMs,null,null);
    }
    string ExchangeCore(string recipient,string uuid,string body,out IPAddress target,string op,string device,string selectedPin,
                        int timeoutMs,FileStream source,FileOffer offer,Action<string,long> progress=null) {
        target = null;
        if (op=="SEND") CheckMessage(uuid,body);
        Binding b;
        IPEndPoint endpoint;
        using (var client = new TcpClient(new IPEndPoint(bind,0))) {
            lock (gate) {
                Require(!stopped && recipient != id && trust.ContainsKey(recipient), "Untrusted recipient");
                b = trust[recipient];
                Require(selectedPin==null || selectedPin==b.Pin,"Selected peer binding changed");
                Location loc = Find(recipient,b);
                Require(loc != null,"Peer offline");
                endpoint = loc.Endpoint;
                target = endpoint.Address;
                active.Add(client);
            }
            try {
                using (var deadline = new Timer(Close,client,timeoutMs,Timeout.Infinite)) {
                    client.Connect(endpoint);
                    using (var tls = new SslStream(client.GetStream(),false,
                        (s,c,ch,e)=>AcceptCert(c,recipient), (s,h,cs,r,issuers)=>cert)) {
                        tls.AuthenticateAsClient("codex-peer-"+recipient,new X509CertificateCollection {cert},SslProtocols.Tls12,false);
                        CheckTls(tls);
                        string pin = Fingerprint(tls.RemoteCertificate);
                        lock (gate) AssertBinding(recipient,pin);
                        Require(selectedPin==null || selectedPin==pin,"Selected peer certificate changed");
                        if (op=="INFO1") {
                            Frame(tls,Version,op,id,recipient,uuid,B64(name));
                            var info = ReadFrame(tls);
                            Require(info.Length==7 && info[0]==Version && info[1]=="INFO1_ACK" && info[2]==recipient &&
                                info[3]==id && info[4]==uuid && ValidRelease(info[5]) &&
                                (info[6]=="FILE1" || info[6]=="NONE"),"Invalid diagnostic receipt");
                            lock (gate) {
                                AssertBinding(recipient,pin);
                                b = trust[recipient];
                                b.Release = info[5]=="-" ? null : info[5];
                                b.Files = info[6]=="FILE1";
                                b.Contact = DateTime.UtcNow.ToString("o");
                            }
                            return "ok";
                        }
                        if (op=="FILE1") {
                            Require(pin==b.Pin,"Attachment recipient binding changed");
                            Frame(tls,Version,op,id,recipient,uuid,B64(name),B64(body),B64(offer.name),
                                  offer.size.ToString(CultureInfo.InvariantCulture),offer.sha256);
                            deadline.Change(FileDeadlineMs,Timeout.Infinite);
                            if (!FileReply(tls,recipient,uuid,true)) {
                                lock (gate) AssertBinding(recipient,pin);
                                CopyFileBytes(source,tls,offer.size,false,bytes=>{ if (progress!=null) progress("sending",bytes); });
                                tls.Flush();
                                if (progress!=null) progress("saving",offer.size);
                                FileReply(tls,recipient,uuid,false);
                            }
                            if (progress!=null) progress("receipt",offer.size);
                            return uuid;
                        }
                        if (op!="SEND") {
                            Frame(tls,Version,op,id,recipient,uuid,B64(name),device);
                            var reply = ReadFrame(tls);
                            Require(reply.Length==7 && reply[0]==Version && reply[1]==op+"_ACK" && reply[2]==recipient &&
                                reply[3]==id && reply[4]==uuid && reply[5]==device && (reply[6]=="INELIGIBLE" ||
                                (op=="CHIME_QUERY_V2" && reply[6]=="ACTIVE") ||
                                reply[6]==(op=="CHIME" ? "QUEUED" : "ELIGIBLE")),"Invalid chime receipt");
                            return reply[6];
                        }
                        Frame(tls,Version,"SEND",id,recipient,uuid,B64(name),B64(body));
                        var ack = ReadFrame(tls);
                        Require(ack.Length==5 && ack[0]==Version && ack[1]=="ACK" &&
                            ack[2]==recipient && ack[3]==id && ack[4]==uuid, "Invalid peer receipt");
                        return uuid;
                    }
                }
            } finally { lock (gate) active.Remove(client); }
        }
    }
    public void Dispose() {
        lock (gate) {
            if (stopped) return;
            stopped = true;
            foreach (var client in active) Close(client);
        }
        listener.Stop();
        udp.Close();
        foreach (Thread receiver in receivers) if (receiver != null && receiver.IsAlive) receiver.Join();
        if (discovery != null && discovery.IsAlive) discovery.Join();
    }
}
}
'@ -ErrorAction Stop
}

function Get-ChatPeerCertificate([string]$Client) {
    if ($Client -cnotmatch '\A[0-9A-F]{8}\z') { throw 'Invalid peer client ID' }
    Import-Module (Join-Path $PSHOME 'Modules/Microsoft.PowerShell.Security/Microsoft.PowerShell.Security.psd1') -ErrorAction Stop
    $subject = "CN=Codex-LAN-Peer-v1-$Client"
    $mutex = [Threading.Mutex]::new($false,"Local\CodexLanPeerCertificate-$Client")
    $held = $false
    try {
        try { $held = $mutex.WaitOne(10000) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'Peer certificate initialization busy' }
        $found = @(Get-ChildItem Cert:\CurrentUser\My -ErrorAction Stop | Where-Object { $_.Subject -ceq $subject })
        if ($found.Count -gt 1) { throw 'Ambiguous local peer certificate' }
        if ($found.Count) { return $found[0] }
        Import-Module (Join-Path $PSHOME 'Modules/PKI/PKI.psd1') -ErrorAction Stop
        New-SelfSignedCertificate -Subject $subject -CertStoreLocation Cert:\CurrentUser\My -Type Custom -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy NonExportable -KeyUsage DigitalSignature,KeyEncipherment -TextExtension '2.5.29.37={text}1.3.6.1.5.5.7.3.1,1.3.6.1.5.5.7.3.2' -NotAfter ([datetime]::Now.AddYears(3)) -ErrorAction Stop
    } finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Start-ChatPeerRuntime {
    param([string]$Root,[string]$Client,[string]$Name,[ipaddress]$BindAddress='0.0.0.0',
          [ipaddress]$DiscoveryAddress,[ValidateRange(1,65535)][int]$DiscoveryPort=4214,
          [ValidateRange(0,65535)][int]$TcpPort=4215,[string]$DownloadsDirectory)
    Initialize-ChatPeerWire
    $certificate = Get-ChatPeerCertificate $Client
    $adapterIds = @()
    if (-not $DiscoveryAddress) {
        Import-Module (Join-Path $PSHOME 'Modules/NetAdapter/NetAdapter.psd1') -ErrorAction Stop
        $adapterIds = @(Get-NetAdapter -Physical -ErrorAction Stop | ForEach-Object { [string]$_.InterfaceGuid })
    }
    [CodexLan.PeerWireV1]::new($Root,$Client,$Name,$certificate,$BindAddress,$DiscoveryAddress,$DiscoveryPort,$TcpPort,[string[]]$adapterIds,$DownloadsDirectory)
}
function Stop-ChatPeerRuntime($Runtime) { if ($Runtime) { $Runtime.Dispose() } }
function Set-ChatPeerTrust($Runtime,$PeerId,$Name,$Pin) { $Runtime.Trust($PeerId,$Name,$Pin) }
function Remove-ChatPeerTrust($Runtime,$PeerId) { $Runtime.Remove($PeerId) }
function Get-ChatPeerRoster($Runtime) { $Runtime.Roster() }
function Get-ChatPeerCandidates($Runtime) { $Runtime.Candidates() }
function Send-ChatPeerMessage($Runtime,$RecipientId,$Id,$Text) { $Runtime.Send($RecipientId,$Id,$Text) }
function Set-ChatPeerChimeEligible($Runtime,[bool]$Eligible,[bool]$Active=$false) { $Runtime.SetChimeEligible($Eligible,$Active) }
function Send-ChatBoardChime($Runtime,$Device,$Id) { $Runtime.SendBoardChime($Device,$Id) }
function Get-ChatDownloadsDirectory([string]$DownloadsDirectory) {
    Initialize-ChatPeerWire
    [CodexLan.PeerWireV1]::DownloadsDirectory($DownloadsDirectory)
}
function Send-ChatPeerAttachment($Runtime,$RecipientId,$Id,$Path,$FileName,[long]$Size,$Sha256,[string]$Text,[Action[string,long]]$Progress) {
    if ($Progress) { return $Runtime.SendFile($RecipientId,$Id,$Path,$FileName,$Size,$Sha256,$Text,$Progress) }
    $Runtime.SendFile($RecipientId,$Id,$Path,$FileName,$Size,$Sha256,$Text)
}
