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
    readonly string recoveryAnnouncement;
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
    sealed class SharedGiphy {
        public string Key, Revision;
        public HashSet<string> Recipients;
    }
    volatile SharedGiphy sharedGiphy;
    public sealed class GiphyReceipt {
        public string id, status, checked_utc;
    }
    readonly Dictionary<string,GiphyReceipt> giphyReceipts=new Dictionary<string,GiphyReceipt>();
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
        public string certificate_key;
        public long certificate_expires;
        public int port;
        public string avatar_style, avatar_palette;
        public string contact_utc, agent_version, last_error, widget;
        public string network_report, visible_peers, transfer_status;
        public bool file3_capable;
        public long report_age_ms, view_age_ms;
        public bool? file_capable, file2_capable;
        public bool online, ai_working;
        public string ai_stats = "";
        public string stats_links_ms;
        public long stats_ack_ms = -1, stats_queue_ms = -1;
    }
    // Diagnostics only. Claimed fields of rejected beacons are unverified and never
    // influence trust, routing or delivery.
    public sealed class DiagRow {
        public string id, name, address, reason, detail, replacement_pin, certificate_key;
        public long certificate_expires;
        public long skew_ms, age_ms, count;
    }
    sealed class Observation {
        public string Id, Name, Address, Reason, Detail, ReplacementPin, CertificateKey;
        public long CertificateExpires;
        public long SkewMs, Count, ProofStamp;
        public readonly Stopwatch Age = Stopwatch.StartNew();
    }
    const int MaxObservations = 64;
    readonly object diagGate = new object();
    readonly Dictionary<string, Observation> observations = new Dictionary<string, Observation>();
    readonly Dictionary<string, Observation> recoveryProofs = new Dictionary<string, Observation>();
    readonly Dictionary<string, Observation> sendErrors = new Dictionary<string, Observation>();
    void Note(Dictionary<string, Observation> table, string key, string claimedId, string claimedName,
              IPAddress address, string reason, string detail, long skewMs, string replacementPin = null,
              string certificateKey = null, long certificateExpires = 0, long proofStamp = 0) {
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
            if (proofStamp > 0 && proofStamp <= o.ProofStamp) return;
            o.ProofStamp = proofStamp;
            o.Id = claimedId; o.Name = claimedName;
            o.Address = address == null ? null : address.ToString();
            o.Reason = reason; o.Detail = detail; o.SkewMs = skewMs;
            o.ReplacementPin = replacementPin;
            o.CertificateKey = certificateKey;
            o.CertificateExpires = certificateExpires;
            o.Count++;
            o.Age.Restart();
        }
    }
    void NoteBeacon(string[] p, IPAddress source, string reason, string detail = null, long skewMs = 0,
                    string replacementPin = null, string certificateKey = null, long certificateExpires = 0) {
        string claimed = p != null && p.Length > 1 && ValidId(p[1]) ? p[1] : null;
        string claimedName = null;
        try { if (p != null && p.Length > 2) claimedName = Decode(p[2]); } catch (Exception) { }
        if (claimedName != null && (claimedName.Length > 128 || claimedName.Any(Char.IsControl))) claimedName = null;
        Note(observations, (claimed ?? "?") + "@" + source, claimed, claimedName, source, reason, detail, skewMs,
             replacementPin,certificateKey,certificateExpires);
    }
    static DiagRow[] Snapshot(Dictionary<string, Observation> table) {
        return table.Values.OrderBy(x => x.Id).ThenBy(x => x.Address).Select(x => new DiagRow {
            id=x.Id, name=x.Name, address=x.Address, reason=x.Reason, detail=x.Detail, replacement_pin=x.ReplacementPin,
            certificate_key=x.CertificateKey, certificate_expires=x.CertificateExpires,
            skew_ms=x.SkewMs, age_ms=x.Age.ElapsedMilliseconds, count=x.Count }).ToArray();
    }
    public DiagRow[] Observations() { lock (diagGate) return Snapshot(observations); }
    public DiagRow[] RecoveryProofs() { lock (diagGate) return Snapshot(recoveryProofs); }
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
        public string CertificateKey;
        public long CertificateExpires;
        public IPEndPoint Endpoint;
        public long Stamp, AiClockStamp;
        public readonly Stopwatch Age = Stopwatch.StartNew();
    }
    sealed class Binding {
        public string Name, Pin;
        public IPAddress Route;
        public int RoutePort = 4215;
        public long NextReconnect, ReconnectedUntil;
        public string Contact, Release, LastError;
        public bool? Files, Files2;
        public bool SignalsSupported;
        public DateTime NextSignalProbe;
        public long InfoStamp, AvatarStamp, AiStamp;
        public string AiStats = "", LinkTimes;
        public bool SendingStats;
        public long FastCapStamp, FastCapUntil, QuotaRevision, SentChange;
        public long AckMs, QueueMs, AckUntil, LinkTimesUntil;
        public string Quota, Usage;
        public long EventCapStamp, EventCapUntil;
        public string Widget;
        public long WidgetUntil, WidgetStamp;
        public string Report, View;
        public long ReportStamp, ReportAt=-1, ViewAt=-1, NextView;
        public long DropStamp, DropAt=-1, TlsOk=-1, TlsFailed=-1;
        public long QuotaStamp, QuotaUntil, QuotaCapStamp, QuotaCapUntil;
        public long StatsStamp, StatsSupportedUntil, NextStats, RefreshStats;
        public long AiUntil; // Local monotonic milliseconds. Zero means idle.
        public string AvatarStyle, AvatarPalette;
    }
    readonly Dictionary<string, Binding> trust = new Dictionary<string, Binding>();
    readonly Dictionary<string, Location> locations = new Dictionary<string, Location>();
    // Discovery thread only. Refresh once per announcement, never per incoming datagram.
    volatile UnicastIPAddressInformation[] lanLinks = new UnicastIPAddressInformation[0];
    static readonly IPAddress discoveryGroup = IPAddress.Parse("239.255.42.14");
    readonly HashSet<IPAddress> multicastLinks = new HashSet<IPAddress>();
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
                      IPAddress local, IPAddress target, int discoveryPort, int tcpPort, string[] adapterIds,string downloadsDirectory) :
        this(mailbox,client,displayName,certificate,local,target,discoveryPort,tcpPort,adapterIds,downloadsDirectory,null) { }
    public PeerWireV1(string mailbox, string client, string displayName, X509Certificate2 certificate,
                      IPAddress local, IPAddress target, int discoveryPort, int tcpPort, string[] adapterIds,
                      string downloadsDirectory,X509Certificate2 recoveryCertificate) {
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
        if (recoveryCertificate != null) {
            using (var key = recoveryCertificate.GetRSAPrivateKey()) {
                var signature = key.SignData(RecoveryStatement(id,Pin),HashAlgorithmName.SHA256,RSASignaturePadding.Pkcs1);
                recoveryAnnouncement = "|REC1|" + Convert.ToBase64String(recoveryCertificate.RawData) + "|" + Convert.ToBase64String(signature);
            }
        }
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
            foreach (string sub in new[]{"typing","read-outgoing","peer-read"})
                Directory.CreateDirectory(Path.Combine(root,sub));
            typingWorker=new Thread(()=>SignalLoop(SendPulse)) { IsBackground=true };
            readWorker=new Thread(()=>SignalLoop(SendPendingRead)) { IsBackground=true };
            typingWorker.Start();
            readWorker.Start();
            discovery.Start();
            stageMaintenance=new Timer(SweepStages,null,60000,60000);
            WatchOutbox();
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
                binding.RoutePort = seen.Endpoint.Port;
                binding.Contact = DateTime.UtcNow.Subtract(seen.Age.Elapsed).ToString("o");
            }
            trust[peer] = binding;
        }
    }
    public void Remove(string peer) { lock (gate) trust.Remove(peer); }
    public void RestoreRoute(string peer, string pin, string address) {
        RestoreRoute(peer,pin,address,4215);
    }
    public void RestoreRoute(string peer, string pin, string address, int port) {
        IPAddress ip;
        if (!IPAddress.TryParse(address,out ip) || ip.AddressFamily != AddressFamily.InterNetwork || port<1 || port>65535) return;
        lock (gate) {
            Binding b;
            if (trust.TryGetValue(peer,out b) && b.Pin == pin && b.Route == null) {
                b.Route = ip;
                b.RoutePort = port;
            }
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
    const int AiLifetimeMs = 12000;
    readonly Stopwatch aiClock = Stopwatch.StartNew();
    Task reconnect;
    long nextReconnectCheck;
    IPEndPoint ReachableEndpoint(string peer, Binding b) {
        Location loc = Find(peer,b);
        if (loc != null && LocalPeer(loc.Endpoint.Address)) return loc.Endpoint;
        if (b.Route != null && b.ReconnectedUntil > aiClock.ElapsedMilliseconds && LocalPeer(b.Route))
            return new IPEndPoint(b.Route,b.RoutePort);
        return null;
    }
    volatile bool localAiWorking;
    public void SetAiWorking(bool working) { localAiWorking = working; }

    // Optional AI_STATS2 extension: only the pinned TLS channel carries election
    // state. The signed UDP beacon advertises protocol support, never usage.
    string localQuota;
    long localQuotaUntil;
    // V3 keeps event clocks and the Codex lease inside pinned TLS frames.
    // Only signed capabilities travel over UDP. Older peers retain the 90s wire TTL.
    string localUsage;
    static bool ValidUsage(string value) {
        return value!=null && value.Length<=85 && Regex.IsMatch(value,
            @"\A(?:0|[0-9]{10}),(?:0|[0-9]{10}),[01],(?:-|[A-F0-9]{8}),(?:0|[0-9]{10}),(?:0|[0-9]{10}),(?:-1|[0-9]{1,2}|100),(?:0|[0-9]{10})\z");
    }
    public void SetUsageState(string value) {
        Require(ValidUsage(value),"Invalid event state");
        lock(gate) {
            if(value==localUsage) return;
            localUsage=value;
            StatsChanged();
        }
    }
    public string[] UsageStates() {
        lock(gate) {
            long now=aiClock.ElapsedMilliseconds;
            return trust.Where(x=>x.Value.Usage!=null && x.Value.QuotaUntil>now && ReachableEndpoint(x.Key,x.Value)!=null)
                .Select(x=>x.Key+","+x.Value.Quota.Split(',')[0]+","+x.Value.Usage).ToArray();
        }
    }
    // V4 orders distinct changes within one second. Link timings are advisory,
    // anonymous, bounded, and sent only inside an already authenticated exchange.
    static bool ValidWireQuota(string value,string op) {
        if(op=="AI_STATS2") return ValidQuota(value);
        var parts=value.Split(';');
        if(parts.Length!=(op=="AI_STATS4" ? 4 : 2) || !ValidQuota(parts[0],true) || !ValidUsage(parts[1])) return false;
        return parts.Length==2 || (Regex.IsMatch(parts[2],@"\A[0-9]{1,18}\z") &&
            Regex.IsMatch(parts[3],@"\A(?:-|[0-9]{1,6}(?:,[0-9]{1,6}){0,63})\z"));
    }
    string RecentLinks(long now) {
        var times=trust.Values.Where(b=>b.AckUntil>now).Select(b=>b.AckMs).OrderBy(ms=>ms).ToArray();
        return times.Length==0 ? "-" : String.Join(",",times);
    }
    string WireQuota(string op) {
        lock(gate) {
            var value=LocalQuota();
            if(value==null) return null;
            if(op=="AI_STATS4" || op=="AI_STATS3") {
                if(localUsage==null) return null;
                string core=value+";"+localUsage;
                if(op=="AI_STATS3") return core;
                return core+";"+statsChange+";"+RecentLinks(aiClock.ElapsedMilliseconds);
            }
            if(ValidQuota(value)) return value;
            var f=value.Split(',');
            f[2]="-1"; f[3]=f[4]="0";
            return String.Join(",",f);
        }
    }
    static bool ValidQuota(string s,bool events=false) {
        if (s==null || s.Length>89 || !Regex.IsMatch(s,@"\A[0-9A-F]{8},[012],(?:-1|[0-9]{1,2}|100),(?:0|[0-9]{10}),(?:0|[0-9]{10}),(?:0|[0-9]{10}),[0-9]{10},(?:-|[A-F0-9]{8})\z")) return false;
        var f=s.Split(',');
        long sent=Int64.Parse(f[6]), observed=Int64.Parse(f[3]), reset=Int64.Parse(f[4]), retry=Int64.Parse(f[5]);
        if (retry>sent+86400 || (f[1]!="2" && retry!=0)) return false;
        if (f[2]=="-1") return observed==0 && reset==0;
        return f[1]=="2" && observed>sent-(events ? 900 : 90) && observed<=sent &&
            ((reset==0 && f[2]=="100") || (reset>sent && reset<=observed+604860));
    }
    public void SetClaudeState(string value) {
        Require(ValidQuota(value,true),"Invalid weekly quota state");
        lock(gate) {
            // The penultimate field is the heartbeat clock, not a quota change.
            if(QuotaKey(value)!=QuotaKey(localQuota)) {
                StatsChanged();
                quotaChange=statsChange;
            }
            localQuota=value;
            localQuotaUntil=aiClock.ElapsedMilliseconds+10000;
        }
    }
    string LocalQuota() {
        lock(gate) return localQuotaUntil>aiClock.ElapsedMilliseconds ? localQuota : null;
    }
    void ReceiveQuota(Binding b,string value) {
        string[] parts=value.Split(';');
        var fields=parts[0].Split(',');
        long sent=Int64.Parse(fields[6]);
        long clock=aiClock.ElapsedMilliseconds;
        long revision=parts.Length==4 ? Int64.Parse(parts[2]) : 0;
        if (Math.Abs(DateTimeOffset.UtcNow.ToUnixTimeSeconds()-sent)>300 ||
            (clock<b.QuotaUntil && (sent<b.QuotaStamp || (sent==b.QuotaStamp && revision<=b.QuotaRevision)))) return;
        string usage=parts.Length>=2 ? parts[1] : null;
        if(!stopped && (QuotaKey(b.Quota)!=QuotaKey(parts[0]) || b.Usage!=usage)) StatsReady.Set();
        if(sent!=b.QuotaStamp || clock>=b.QuotaUntil) b.QuotaUntil=clock+45000;
        b.QuotaStamp=sent;
        b.QuotaRevision=revision;
        b.Quota=parts[0];
        b.Usage=usage;
        if(parts.Length==4) {
            b.LinkTimes=parts[3];
            b.LinkTimesUntil=clock+45000;
        }
    }
    public string[] ClaudeStates() {
        lock(gate) {
            long now=aiClock.ElapsedMilliseconds;
            return trust.Where(x=>x.Value.QuotaUntil>now && ReachableEndpoint(x.Key,x.Value)!=null)
                .Select(x=>x.Key+","+x.Value.Quota).ToArray();
        }
    }
    volatile string localStats;
    readonly List<Task> statsSends=new List<Task>();
    const int StatsParallelism=4;
    long nextStatsCheck, statsChange, quotaChange, countersChange, changedAt;
    public readonly AutoResetEvent StatsReady=new AutoResetEvent(false);
    // A hint only. Missed/overflowed notifications are covered by the normal poll.
    public readonly AutoResetEvent OutboxReady=new AutoResetEvent(false);
    public static WaitHandle CompletionHandle(IAsyncResult task) { return task.AsyncWaitHandle; }
    FileSystemWatcher outboxWatcher;
    void WatchOutbox() {
        string path=Path.Combine(root,"outbox");
        try {
            if (!Directory.Exists(path) || (File.GetAttributes(path)&FileAttributes.ReparsePoint)!=0) return;
            outboxWatcher=new FileSystemWatcher(path,"*.json") {NotifyFilter=NotifyFilters.FileName};
            outboxWatcher.Created+=OutboxChanged;
            outboxWatcher.Renamed+=OutboxChanged;
            outboxWatcher.EnableRaisingEvents=true;
        } catch (IOException) { }
          catch (UnauthorizedAccessException) { }
          catch (ArgumentException) { }
          catch (System.ComponentModel.Win32Exception) { }
    }
    void OutboxChanged(object sender,FileSystemEventArgs args) {
        lock(gate) { if(!stopped) OutboxReady.Set(); }
    }
    static string QuotaKey(string value) {
        if(value==null) return null;
        int end=value.LastIndexOf(',');
        return value.Substring(0,value.LastIndexOf(',',end-1))+value.Substring(end);
    }
    static string StatsKey(string value) {
        return String.IsNullOrEmpty(value) ? "" : value.Substring(0,value.LastIndexOf(','));
    }
    void StatsChanged() {
        ++statsChange;
        changedAt=aiClock.ElapsedMilliseconds;
    }

    static bool ValidStats(string payload) {
        if (String.IsNullOrEmpty(payload) || payload.Length>148) return false;
        string[] fields=payload.Split(',');
        if (fields.Length!=8) return false;
        DateTime monday;
        if (fields[0]!="-1" && (!DateTime.TryParseExact(fields[0],"yyyyMMdd",CultureInfo.InvariantCulture,
                DateTimeStyles.None,out monday) || monday.DayOfWeek!=DayOfWeek.Monday)) return false;
        for (int i=0;i<fields.Length;i++) {
            if (fields[i]=="-1") continue;
            long value;
            if (fields[i].Length>19 || !Regex.IsMatch(fields[i],@"\A[0-9]+\z") ||
                !Int64.TryParse(fields[i],NumberStyles.None,CultureInfo.InvariantCulture,out value) ||
                ((i==5 || i==6) && value>100) || (i==7 && value>253402300799L)) return false;
        }
        return true;
    }
    public void SeedAiStats(string payload) {
        lock(gate) {
            if(localStats==null) SetAiStats(payload);
        }
    }
    public void SetAiStats(string payload) {
        Require(String.IsNullOrEmpty(payload) || ValidStats(payload),"Invalid AI statistics");
        lock(gate) {
            if(stopped) return;
            if(StatsKey(localStats)!=StatsKey(payload)) {
                StatsChanged();
                countersChange=quotaChange=statsChange;
                StatsReady.Set();
            }
            localStats=payload;
        }
    }

    long ChangeFor(Binding b,long now) {
        if(b.QuotaCapUntil<=now || localQuotaUntil<=now) return countersChange;
        return b.EventCapUntil>now && localUsage!=null ? statsChange : quotaChange;
    }

    // Discovery owns the bounded task list. A slow PC cannot occupy a second slot.
    // Capture the revision at dispatch so an update during TLS remains pending.
    void TrySendStats() {
        long now=aiClock.ElapsedMilliseconds;
        if(now<nextStatsCheck) return;
        nextStatsCheck=now+90;
        statsSends.RemoveAll(t=>t.IsCompleted);
        if(statsSends.Count>=StatsParallelism || String.IsNullOrEmpty(localStats)) return;
        lock(gate) {
            if(stopped || String.IsNullOrEmpty(localStats)) return;
            var candidates=trust.Where(x=>!x.Value.SendingStats && x.Value.StatsSupportedUntil>now &&
                x.Value.NextStats<=now && (x.Value.SentChange<ChangeFor(x.Value,now) || x.Value.RefreshStats<=now) &&
                ReachableEndpoint(x.Key,x.Value)!=null)
                .OrderBy(x=>x.Value.SentChange>=ChangeFor(x.Value,now)).ThenBy(x=>x.Value.NextStats)
                .Take(StatsParallelism-statsSends.Count).ToArray();
            foreach(var entry in candidates) {
                string peer=entry.Key;
                Binding b=entry.Value;
                string payload=localStats;
                long revision=ChangeFor(b,now), queued=b.SentChange>=revision ? now : changedAt;
                bool extend=b.QuotaCapUntil>now && LocalQuota()!=null;
                bool events=extend && b.EventCapUntil>now && localUsage!=null;
                string op=events ? (b.FastCapUntil>now ? "AI_STATS4" : "AI_STATS3") : extend ? "AI_STATS2" : "AI_STATS1";
                b.SendingStats=true;
                b.NextStats=now+850;
                statsSends.Add(Task.Run(()=>SendStats(peer,b,payload,op,revision,queued)));
            }
        }
    }
    void SendStats(string peer,Binding b,string payload,string op,long revision,long queued) {
        long start=aiClock.ElapsedMilliseconds;
        bool success=false;
        try {
            IPAddress target;
            success=Exchange(peer,Guid.NewGuid().ToString(),payload,out target,op,null,b.Pin,2000)!=null;
        } catch (IOException) { }
          catch (SocketException) { }
          catch (System.ComponentModel.Win32Exception) { }
          catch (AuthenticationException) { }
          catch (ObjectDisposedException) { }
          catch (InvalidDataException) { }
        finally {
            lock(gate) {
                long now=aiClock.ElapsedMilliseconds;
                b.SendingStats=false;
                if(success) {
                    b.SentChange=revision;
                    b.RefreshStats=now+15000;
                    b.AckMs=Math.Min(999999L,now-start);
                    b.QueueMs=Math.Max(0L,start-queued);
                    b.AckUntil=now+45000;
                } else b.NextStats=now+3000;
            }
        }
    }

    // Public discovery carries only a small fixed set of counters/status codes.
    // Identity lists are exchanged solely inside pinned, mutual TLS sessions.
    volatile string policyCode="000";
    long policyUntil, nextReport, nextView;
    Task viewTask;
    public void SetNetworkPolicy(string code) {
        Require(code!=null && Regex.IsMatch(code,@"\A[0-7][0-3]{2}\z"),"Invalid policy code");
        policyCode=code;
        Interlocked.Exchange(ref policyUntil,aiClock.ElapsedMilliseconds+210000);
    }
    static bool ValidReport(string value) {
        if (value==null || value.Length>12 || !Regex.IsMatch(value,@"\A[0-7][0-3]{2}(?:,(?:[0-9]|[1-5][0-9]|6[0-4])){3}\z")) return false;
        var fields=value.Split(',');
        return Int32.Parse(fields[3],CultureInfo.InvariantCulture)<=Int32.Parse(fields[2],CultureInfo.InvariantCulture);
    }
    string NetworkReport() {
        lock(gate) {
            var policy=aiClock.ElapsedMilliseconds<Interlocked.Read(ref policyUntil) ? policyCode : "000";
            return String.Format(CultureInfo.InvariantCulture,"{0},{1},{2},{3}",policy,
                locations.Values.Where(Fresh).Select(x=>x.Id).Distinct().Count(),trust.Count,
                trust.Count(x=>ReachableEndpoint(x.Key,x.Value)!=null));
        }
    }
    string VisiblePeers() {
        lock(gate) {
            var ids=trust.Where(x=>ReachableEndpoint(x.Key,x.Value)!=null).Select(x=>x.Key).OrderBy(x=>x,StringComparer.Ordinal).ToArray();
            return ids.Length==0 ? "-" : String.Join(",",ids);
        }
    }
    void SaveView(string peer,string pin,string displayName,string view) {
        var ids=view=="-" ? new string[0] : view.Split(',');
        Require(ids.Length<=MaxPeers && ids.All(x=>ValidId(x) && x!=peer) && ids.Distinct().Count()==ids.Length,"Invalid peer view");
        lock(gate) {
            string current=AssertBinding(peer,pin);
            Require(displayName==null || current==displayName,"Peer name changed");
            var b=trust[peer];
            b.View=view;
            b.ViewAt=aiClock.ElapsedMilliseconds;
            // Inbound probes must not suppress our own outbound check.
            if (displayName==null) b.NextView=b.ViewAt+45000;
        }
    }
    // One bounded background exchange refreshes both views. Either side can
    // initiate it, so a PC that only accepts outgoing connections can report.
    void TryExchangeView() {
        long now=aiClock.ElapsedMilliseconds;
        if (now<nextView || (viewTask!=null && !viewTask.IsCompleted)) return;
        nextView=now+2000;
        string peer, pin;
        lock(gate) {
            var entry=trust.Where(x=>x.Value.ReportAt>=0 && now-x.Value.ReportAt<45000 &&
                x.Value.NextView<=now && ReachableEndpoint(x.Key,x.Value)!=null)
                .OrderBy(x=>x.Value.NextView).FirstOrDefault();
            if(stopped || entry.Value==null) return;
            peer=entry.Key; pin=entry.Value.Pin;
            entry.Value.NextView=now+30000;
        }
        viewTask=Task.Run(()=>{
            try {
                IPAddress target;
                Exchange(peer,Guid.NewGuid().ToString(),null,out target,"NETVIEW1",null,pin,2200);
            } catch (Exception) {
                lock(gate) {
                    Binding b;
                    if(trust.TryGetValue(peer,out b) && b.Pin==pin && b.TlsOk<now) b.TlsFailed=aiClock.ElapsedMilliseconds;
                }
            }
        });
    }
    // A received announcement or inbound connection cannot prove the reverse route.
    public volatile bool EnableFile3=true;
    bool SupportsDrop(Binding b) {
        return EnableFile3 && b.DropAt>=0 && aiClock.ElapsedMilliseconds-b.DropAt<45000;
    }
    string FileStatus(string peer,Binding b) {
        if (ReachableEndpoint(peer,b)==null) return "offline";
        long now=aiClock.ElapsedMilliseconds;
        if (b.TlsOk>=0 && b.TlsOk>=b.TlsFailed && now-b.TlsOk<75000) return "ready";
        if ((b.TlsFailed>b.TlsOk && now-b.TlsFailed<45000) ||
            (b.ReportAt>=0 && now-b.ReportAt<45000 && b.Report[2]>='2')) return "blocked";
        return "unknown";
    }
    public Row[] Roster() {
        lock (gate) return trust.Select(x => {
            Location loc = Find(x.Key,x.Value);
            return new Row {id=x.Key, name=x.Value.Name, pin=x.Value.Pin,
            certificate_key=loc == null ? null : loc.CertificateKey, certificate_expires=loc == null ? 0 : loc.CertificateExpires,
            transfer_status=FileStatus(x.Key,x.Value),file3_capable=SupportsDrop(x.Value),
            network_report=x.Value.ReportAt>=0 && aiClock.ElapsedMilliseconds-x.Value.ReportAt<45000 ? x.Value.Report : null,
            report_age_ms=aiClock.ElapsedMilliseconds-x.Value.ReportAt,
            visible_peers=x.Value.ViewAt>=0 && aiClock.ElapsedMilliseconds-x.Value.ViewAt<75000 ? x.Value.View : null,
            view_age_ms=aiClock.ElapsedMilliseconds-x.Value.ViewAt,
            widget=x.Value.WidgetUntil>aiClock.ElapsedMilliseconds ? x.Value.Widget : null,
            ai_stats=x.Value.AiStats,
            stats_links_ms=x.Value.LinkTimesUntil>aiClock.ElapsedMilliseconds ? x.Value.LinkTimes : null,
            stats_ack_ms=x.Value.AckUntil>aiClock.ElapsedMilliseconds ? x.Value.AckMs : -1,
            stats_queue_ms=x.Value.AckUntil>aiClock.ElapsedMilliseconds ? x.Value.QueueMs : -1,
            ai_working=x.Value.AiUntil>aiClock.ElapsedMilliseconds,
            avatar_style=x.Value.AvatarStyle, avatar_palette=x.Value.AvatarPalette,
            contact_utc=x.Value.Contact, agent_version=x.Value.Release, file_capable=x.Value.Files, file2_capable=x.Value.Files2, last_error=x.Value.LastError,
            address=x.Value.Route == null ? null : x.Value.Route.ToString(), port=x.Value.RoutePort,
            online=ReachableEndpoint(x.Key,x.Value)!=null};
        }).ToArray();
    }
    public Row[] Candidates() {
        lock (gate) return locations.Values.Where(Fresh).Where(x => !trust.ContainsKey(x.Id) && locations.Values.Count(y => y.Id == x.Id && Fresh(y)) == 1).Select(x => new Row {
            id=x.Id, name=x.Name, pin=x.Pin, address=x.Endpoint.Address.ToString(), online=true
        }).ToArray();
    }

    static bool ValidAvatar(string style, string palette) {
        return style != null && style.Length <= 40 && palette != null && palette.Length <= 2 &&
            Regex.IsMatch(style, @"\A(?:(?:cap|beanie|crown|hair|bun|bow|flower|headset|tophat|party|glasses|sunglasses|square|monocle|goggles|mask|mustache|handlebar|beard|goatee|stubble|tie|scarf)(?:\.(?:cap|beanie|crown|hair|bun|bow|flower|headset|tophat|party|glasses|sunglasses|square|monocle|goggles|mask|mustache|handlebar|beard|goatee|stubble|tie|scarf)){0,2})?\z") &&
            Regex.IsMatch(palette, @"\A(?:[0-9]|1[0-5])?\z");
    }
    volatile string localAvatar = "AVATAR1||";
    public void SetAvatar(string style, string palette) {
        localAvatar = ValidAvatar(style,palette) ? "AVATAR1|" + style + "|" + palette : "AVATAR1||";
    }
    byte[] Beacon(bool reply = false, bool info = false, bool avatar = false) {
        // A leading '+' marks a terminal reply inside the signature. Legacy LFPEER1
        // readers parse the same positive Int64 and accept it as ordinary presence.
        return SignedBeacon(reply,avatar ? "|" + localAvatar : info ? "|" + Release + "|FILE2" : "");
    }
    byte[] SignedBeacon(bool reply,string suffix) {
        string data = String.Join("|", Version, id, B64(name), TcpPort.ToString(),
            (reply ? "+" : "") + DateTimeOffset.UtcNow.ToUnixTimeMilliseconds().ToString(),
            Convert.ToBase64String(cert.RawData)) + suffix;
        using (RSA key = cert.GetRSAPrivateKey()) {
            byte[] signature = key.SignData(Utf8.GetBytes(data),HashAlgorithmName.SHA256,RSASignaturePadding.Pkcs1);
            return Utf8.GetBytes(data + "|" + Convert.ToBase64String(signature));
        }
    }
    static byte[] RecoveryStatement(string peer,string pin) {
        return Utf8.GetBytes("LFCHAT-RECOVERY-1\n" + peer + "\n" + pin);
    }
    void AcceptRecovery(string[] fields,string displayName,X509Certificate2 current,string pin,IPAddress source,long stamp) {
        lock (gate) {
            Binding binding;
            if (!trust.TryGetValue(fields[1],out binding) || binding.Name != displayName) return;
        }
        var certificate = Convert.FromBase64String(fields[7]);
        if (X509Certificate2.GetCertContentType(certificate) != X509ContentType.Cert) return;
        using (var recovery = new X509Certificate2(certificate))
        using (var publicKey = recovery.GetRSAPublicKey()) {
            if (publicKey == null || publicKey.KeySize != 2048 || recovery.GetPublicKey().SequenceEqual(current.GetPublicKey()) ||
                !publicKey.VerifyData(RecoveryStatement(fields[1],pin),Convert.FromBase64String(fields[8]),
                    HashAlgorithmName.SHA256,RSASignaturePadding.Pkcs1)) return;
            string recoveryPin = Digest(recovery.GetPublicKey());
            Note(recoveryProofs,fields[1] + "/" + pin + "/" + recoveryPin,fields[1],displayName,source,"recovery-proof",null,0,pin,
                 recoveryPin,current.NotAfter.ToUniversalTime().Ticks,stamp);
        }
    }
    void AcceptBeacon(byte[] packet, int size, IPEndPoint source) {
        if (size > 4096) return;
        string data;
        try { data = Utf8.GetString(packet,0,size); } catch (ArgumentException) { return; }
        var p = data.Split('|');
        bool info = p.Length == 9 && ValidRelease(p[6]) && (p[7] == "FILE2" || p[7] == "FILE1" || p[7] == "NONE");
        bool avatar = p.Length == 10 && p[6] == "AVATAR1" && ValidAvatar(p[7],p[8]);
        bool ai = p.Length == 9 && p[6] == "AI1" && (p[7] == "ACTIVE" || p[7] == "IDLE");
        bool widget = p.Length==9 && p[6]=="PANEL1" && Regex.IsMatch(p[7],@"\A(shown|compact|space|measure|shell|covered|hidden|unknown)\z");
        bool drop=p.Length==8 && p[6]=="DROP3";
        bool netReport=p.Length==9 && p[6]=="NET1" && ValidReport(p[7]);
        bool fastCap = p.Length==8 && p[6]=="QSTATS4";
        bool eventCap = fastCap || (p.Length==8 && p[6]=="QSTATS3");
        bool quotaCap = p.Length == 8 && p[6] == "QSTATS2";
        bool statsCap = eventCap || quotaCap || (p.Length == 8 && p[6] == "STATS1");
        bool recovery = p.Length == 10 && p[6] == "REC1";
        if ((!info && !avatar && !ai && !widget && !drop && !netReport && !statsCap && !recovery && p.Length != 7) || p[0] != Version) return;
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
                if (info || avatar || ai || widget || drop || netReport || statsCap) {
                    Binding b;
                    if (!trust.TryGetValue(p[1],out b) || b.Name != displayName || b.Pin != pin ||
                        stamp <= (drop ? b.DropStamp : netReport ? b.ReportStamp : widget ? b.WidgetStamp : fastCap ? b.FastCapStamp : eventCap ? b.EventCapStamp : quotaCap ? b.QuotaCapStamp : statsCap ? b.StatsStamp : ai ? b.AiStamp : avatar ? b.AvatarStamp : b.InfoStamp)) return;
                } else if (!recovery && locations.TryGetValue(pin,out old) && stamp <= old.Stamp) return;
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
            if (drop) {
                lock(gate) {
                    Binding b;
                    if(trust.TryGetValue(p[1],out b) && b.Pin==pin && b.Name==displayName && stamp>b.DropStamp) {
                        b.DropStamp=stamp;
                        b.DropAt=aiClock.ElapsedMilliseconds;
                    }
                }
                return;
            }
            if (netReport) {
                lock(gate) {
                    Binding b;
                    if(trust.TryGetValue(p[1],out b) && b.Pin==pin && b.Name==displayName && stamp>b.ReportStamp) {
                        b.ReportStamp=stamp;
                        b.Report=p[7];
                        b.ReportAt=aiClock.ElapsedMilliseconds;
                    }
                }
                return;
            }
            if (widget) {
                lock(gate) {
                    Binding b;
                    if(trust.TryGetValue(p[1],out b) && b.Pin==pin && b.Name==displayName && stamp>b.WidgetStamp) {
                        b.WidgetStamp=stamp;
                        b.Widget=p[7];
                        b.WidgetUntil=aiClock.ElapsedMilliseconds+40000;
                    }
                }
                return;
            }
            if (statsCap) {
                lock (gate) {
                    Binding b;
                    if (trust.TryGetValue(p[1],out b) && b.Pin==pin && b.Name==displayName &&
                        stamp>(fastCap ? b.FastCapStamp : eventCap ? b.EventCapStamp : quotaCap ? b.QuotaCapStamp : b.StatsStamp)) {
                        if(eventCap) {
                            if(b.EventCapUntil<=aiClock.ElapsedMilliseconds) { b.NextStats=0; b.RefreshStats=0; }
                            if(fastCap) {
                                if(b.FastCapUntil<=aiClock.ElapsedMilliseconds) b.RefreshStats=0;
                                b.FastCapStamp=stamp;
                                b.FastCapUntil=aiClock.ElapsedMilliseconds+40000;
                            } else b.EventCapStamp=stamp;
                            b.EventCapUntil=aiClock.ElapsedMilliseconds+40000;
                            b.QuotaCapUntil=b.EventCapUntil;
                        } else if(quotaCap) {
                            b.QuotaCapStamp=stamp;
                            b.QuotaCapUntil=aiClock.ElapsedMilliseconds+40000;
                            if(b.QuotaUntil==0) { b.NextStats=0; b.RefreshStats=0; }
                        } else b.StatsStamp=stamp;
                        b.StatsSupportedUntil=aiClock.ElapsedMilliseconds+40000;
                    }
                }
                return;
            }
            if (recovery) { AcceptRecovery(p,displayName,remote,pin,source.Address,stamp); return; }
            // RSA public-key bytes are independent of the enclosing certificate.
            string certificateKey = info || avatar || ai ? null : Digest(remote.GetPublicKey());
            long certificateExpires = remote.NotAfter.ToUniversalTime().Ticks;
            bool reply;
            string rejected = null, detail = null;
            lock (gate) {
                Binding b;
                // Check the current bindings when committing discovery, including terminal replies.
                var other = trust.FirstOrDefault(x=>x.Value.Pin == pin && x.Key != p[1]);
                trust.TryGetValue(p[1],out b);
                if (ai) {
                    if (b!=null && b.Pin==pin && b.Name==displayName && stamp>b.AiStamp) {
                        // Both signed stamps are on the sender's clock. Project the
                        // latest ordinary presence forward using only local elapsed time.
                        Location presence=Find(p[1],b);
                        if (presence==null || !Fresh(presence)) return;
                        long age=presence.AiClockStamp+presence.Age.ElapsedMilliseconds-stamp;
                        if (age>=AiLifetimeMs || age < -2000) return;
                        b.AiStamp=stamp; // Duplicates never renew an expired lease.
                        b.AiUntil=p[7]=="ACTIVE" ? aiClock.ElapsedMilliseconds+AiLifetimeMs-Math.Max(0,age) : 0;
                    }
                    return;
                }
                if (avatar) {
                    if (other.Value == null && b != null && b.Pin == pin && b.Name == displayName && stamp > b.AvatarStamp) {
                        b.AvatarStamp = stamp;
                        b.AvatarStyle = p[7];
                        b.AvatarPalette = p[8];
                    }
                    return;
                }
                if (info) {
                    if (b != null && b.Pin == pin && b.Name == displayName && stamp > b.InfoStamp) {
                        b.InfoStamp = stamp;
                        b.Release = p[6] == "-" ? null : p[6];
                        b.Files = p[7] != "NONE";
                        b.Files2 = p[7] == "FILE2";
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
                    if (b != null) {
                        if (!source.Address.Equals(b.Route) || port != b.RoutePort) b.ReconnectedUntil = 0;
                        b.Route = source.Address;
                        b.RoutePort = port;
                        b.Contact = DateTime.UtcNow.ToString("o");
                    }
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
                    // A delayed but increasing presence stamp must not rewind the AI
                    // clock and make a sequence of old activity packets fresh again.
                    long aiClockStamp=stamp;
                    Location previous;
                    if (locations.TryGetValue(pin,out previous) && previous.Id==p[1] && previous.Name==displayName) {
                        long elapsed=previous.Age.ElapsedMilliseconds;
                        if (elapsed<MaxClockSkewMs) {
                            // Allow the peer clock to run slightly slower between observations.
                            aiClockStamp=Math.Max(stamp,previous.AiClockStamp+elapsed-elapsed/1000);
                        }
                    }
                    locations[pin] = new Location {Id=p[1],Name=displayName,Pin=pin,
                        CertificateKey=certificateKey,CertificateExpires=certificateExpires,
                        Endpoint=new IPEndPoint(source.Address,port),Stamp=stamp,AiClockStamp=aiClockStamp};
                    reply = !terminal && ReserveReply(pin);
                } else reply = false;
            }
            bool changedKey = rejected == "key-changed";
            NoteBeacon(p, source.Address, rejected ?? "ok", detail, stamp-now,changedKey ? pin : null,
                       changedKey ? certificateKey : null,changedKey ? certificateExpires : 0);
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
    // A wildcard listener can also route through a VPN or virtual NIC. Ask Winsock
    // which IPv4 source it would use before replacing an explicitly bound sender.
    static bool RoutesVia(Socket socket,IPEndPoint target,IPAddress address) {
        var endpoint=target.Serialize();
        var request=new byte[endpoint.Size];
        for (int i=0;i<request.Length;i++) request[i]=endpoint[i];
        var route=new byte[endpoint.Size];
        try {
            if (socket.IOControl(IOControlCode.RoutingInterfaceQuery,request,route)<8) return false;
            // sockaddr_in.sin_addr follows the two-byte family and port.
            var ip=address.GetAddressBytes();
            for (int i=0;i<4;i++) if (route[i+4]!=ip[i]) return false;
            return true;
        } catch (SocketException) { return false; }
    }
    void SendLan(IPAddress address,IPAddress destination,bool singleLink,bool broadcast,params byte[][] packets) {
        var target=new IPEndPoint(destination,discoveryPort);
        bool multicast=destination.Equals(discoveryGroup);
        // Keep both ends on the discovery port for a single LAN. Multiple links
        // still need a separate address-bound sender for each subnet.
        bool shared=singleLink && (bind.Equals(address) || (bind.Equals(IPAddress.Any) &&
            (multicast || RoutesVia(udp.Client,target,address))));
        using (var temporary=shared ? null : new UdpClient(new IPEndPoint(address,0))) {
            var outbound=temporary ?? udp;
            if (multicast) {
                outbound.Client.SetSocketOption(SocketOptionLevel.IP,SocketOptionName.MulticastTimeToLive,1);
                outbound.Client.SetSocketOption(SocketOptionLevel.IP,SocketOptionName.MulticastInterface,address.GetAddressBytes());
            } else if (!shared) outbound.EnableBroadcast=broadcast;
            foreach (var packet in packets) outbound.Send(packet,packet.Length,target);
        }
    }
    void Announce(byte[] packet, IPAddress replyTo = null) {
        if (discoveryAddress != null && (replyTo == null ||
            (IPAddress.IsLoopback(bind) && LocalPeer(replyTo)))) {
            udp.Send(packet,packet.Length,new IPEndPoint(replyTo ?? discoveryAddress,discoveryPort));
            return;
        }
        var links=lanLinks;
        foreach (var item in links) {
            if (replyTo != null && !SameLanHost(replyTo,item.Address,item.IPv4Mask)) continue;
            var ip = item.Address.GetAddressBytes();
            var mask = item.IPv4Mask.GetAddressBytes();
            for (int i=0;i<4;i++) ip[i] |= (byte)~mask[i];
            try {
                SendLan(item.Address,replyTo ?? new IPAddress(ip),links.Length==1,replyTo==null,packet);
                if (replyTo != null) return;
            } catch (SocketException) { }
        }
    }
    void AnnounceMulticast(params byte[][] packets) {
        if (discoveryAddress != null || IPAddress.IsLoopback(bind)) return;
        var addresses = lanLinks.Select(link=>link.Address).Distinct().ToArray();
        foreach (var address in multicastLinks.Except(addresses).ToArray()) {
            try { udp.Client.SetSocketOption(SocketOptionLevel.IP,SocketOptionName.DropMembership,
                                            new MulticastOption(discoveryGroup,address)); }
            catch (SocketException) { }
            multicastLinks.Remove(address);
        }
        foreach (var address in addresses) {
            try {
                if (!multicastLinks.Contains(address)) {
                    udp.JoinMulticastGroup(discoveryGroup,address);
                    multicastLinks.Add(address);
                }
                SendLan(address,discoveryGroup,addresses.Length==1,false,packets);
            } catch (SocketException) { }
        }
    }
    void Discover() {
        var clock = Stopwatch.StartNew();
        long next = 0, nextDirect = 0, nextAi = 0, earliestAi = 0, nextStatsCap = 0;
        bool lastAiWorking = false;
        var buffer = new byte[4097];
        while (!stopped) {
            try {
                if (clock.ElapsedMilliseconds >= next) {
                    next = clock.ElapsedMilliseconds + 4000;
                    if (!IPAddress.IsLoopback(bind)) lanLinks = ActiveLanLinks().ToArray();
                    diagLinks = lanLinks;
                    linksKnown = true;
                    var packet = Beacon();
                    var info = Beacon(false,true);
                    Announce(packet);
                    Announce(info);
                    var avatar = Beacon(false,false,true);
                    Announce(avatar);
                    AnnounceMulticast(packet,info,avatar);
                    if (clock.ElapsedMilliseconds>=nextReport) {
                        nextReport=clock.ElapsedMilliseconds+12000;
                        var report=SignedBeacon(false,"|NET1|"+NetworkReport());
                        Announce(report);
                        AnnounceMulticast(report);
                        if(EnableFile3) {
                            var capability=SignedBeacon(false,"|DROP3");
                            Announce(capability);
                            AnnounceMulticast(capability);
                        }
                    }
                    byte[] recovery = recoveryAnnouncement == null ? null : SignedBeacon(false,recoveryAnnouncement);
                    if (recovery != null) { Announce(recovery); AnnounceMulticast(recovery); }
                    if (clock.ElapsedMilliseconds >= nextDirect) {
                        nextDirect = clock.ElapsedMilliseconds + 12000;
                        IPAddress[] targets;
                        lock (gate) targets = trust.Where(x => {
                            if (x.Value.Route == null) return false;
                            Location loc = Find(x.Key,x.Value);
                            return loc == null || loc.Age.ElapsedMilliseconds >= 8000;
                        }).Select(x => x.Value.Route).Distinct().ToArray();
                        foreach (var target in targets) {
                            Announce(packet,target); Announce(info,target); Announce(avatar,target);
                            if (recovery != null) Announce(recovery,target);
                        }
                    }
                }
                TryReconnect();
                TrySendStats();
                TryExchangeView();
                bool working = localAiWorking;
                long elapsed = clock.ElapsedMilliseconds;
                if (elapsed >= nextAi || (working != lastAiWorking && elapsed >= earliestAi)) {
                    lastAiWorking = working;
                    earliestAi = elapsed + 250;
                    nextAi = elapsed + 4000;
                    IPAddress[] peers;
                    lock (gate) peers = trust.Values.Select(b=>b.Route).Where(ip=>ip!=null && LocalPeer(ip)).Distinct().ToArray();
                    if (peers.Length!=0) {
                        byte[] activity=SignedBeacon(false,working ? "|AI1|ACTIVE" : "|AI1|IDLE");
                        foreach (var ip in peers) Announce(activity,ip);
                        // Fixed capability only, independent of whether any usage has been measured.
                        if (elapsed>=nextStatsCap) {
                            nextStatsCap=elapsed+12000;
                            byte[] capability=SignedBeacon(false,"|STATS1");
                            foreach (var ip in peers) Announce(capability,ip);
                            string state="unknown";
                            try {
                                var report=new FileInfo(Path.Combine(root,"taskbar-state.txt"));
                                if(report.Exists && report.Length<16 && report.LastWriteTimeUtc>DateTime.UtcNow.AddSeconds(-50)) {
                                    var value=File.ReadAllText(report.FullName);
                                    state=Regex.IsMatch(value,@"\A(shown|compact|space|measure|shell|covered)\z") ? value : "hidden";
                                }
                            } catch(IOException) {} catch(UnauthorizedAccessException) {}
                            var panel=SignedBeacon(false,"|PANEL1|"+state);
                            foreach(var ip in peers) Announce(panel,ip);
                            if(LocalQuota()!=null) {
                                var extension=SignedBeacon(false,"|QSTATS2");
                                foreach(var ip in peers) Announce(extension,ip);
                                if(localUsage!=null) {
                                    var events=SignedBeacon(false,"|QSTATS3");
                                    foreach(var ip in peers) Announce(events,ip);
                                    var fast=SignedBeacon(false,"|QSTATS4");
                                    foreach(var ip in peers) Announce(fast,ip);
                                }
                            }
                        }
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
    void TryReconnect() {
        if (reconnect != null && !reconnect.IsCompleted) return;
        string peer, pin;
        Binding binding;
        IPEndPoint endpoint;
        long now = aiClock.ElapsedMilliseconds;
        if (now < nextReconnectCheck) return;
        nextReconnectCheck = now + 1000;
        lock (gate) {
            var candidate = trust.Where(x => {
                if (x.Value.Route == null || x.Value.NextReconnect > now || !LocalPeer(x.Value.Route)) return false;
                Location loc = Find(x.Key,x.Value);
                return loc == null || !Fresh(loc);
            })
                .OrderBy(x=>x.Value.NextReconnect).FirstOrDefault();
            if (candidate.Value == null) return;
            peer = candidate.Key;
            binding = candidate.Value;
            pin = binding.Pin;
            endpoint = new IPEndPoint(binding.Route,binding.RoutePort);
            binding.NextReconnect = now + 12000;
        }
        reconnect = Task.Run(() => {
            try {
                IPAddress target;
                ExchangeCore(peer,Guid.NewGuid().ToString(),null,out target,"INFO1",null,pin,1500,null,null,
                    reconnectEndpoint:endpoint,reconnectBinding:binding);
            } catch (IOException) { }
              catch (SocketException) { }
              catch (System.ComponentModel.Win32Exception) { }
              catch (AuthenticationException) { }
              catch (ObjectDisposedException) { }
              catch (InvalidDataException) { }
        });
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
    sealed class EmptyFrame : EndOfStreamException { }
    static string[] ReadFrame(Stream stream) {
        int first=stream.ReadByte();
        if (first<0) throw new EmptyFrame();
        return ReadFrameBody(stream,first);
    }
    static string[] ReadFrameBody(Stream stream,int first) {
        int second=stream.ReadByte();
        if (second<0) throw new EndOfStreamException();
        int n=first*256+second;
        Require(n > 0 && n <= MaxFrame, "Invalid peer frame length");
        return Utf8.GetString(Exact(stream,n)).Split('|');
    }
    static void Frame(Stream stream, params string[] fields) {
        string body=String.Join("|",fields);
        int length=Utf8.GetByteCount(body);
        Require(length <= MaxFrame, "Oversized peer frame");
        var data=new byte[length+2];
        data[0]=(byte)(length>>8);
        data[1]=(byte)length;
        Utf8.GetBytes(body,0,body.Length,data,2);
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
    static void CreateRecord(string path, object record,bool replace=false,DateTime? dueUtc=null) {
        string temp = Path.Combine(Path.GetDirectoryName(path),Guid.NewGuid().ToString("N")+".tmp");
        try {
            var serializer=(record is StageLease || record is BatchJournal || record is BatchReceipt) ? BatchJson() : new JavaScriptSerializer();
            byte[] data = Utf8.GetBytes(serializer.Serialize(record));
            using (var f = new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {
                f.Write(data,0,data.Length);
                f.Flush(true);
            }
            // Publish the retry deadline and attempt count together.
            if (dueUtc.HasValue) File.SetLastWriteTimeUtc(temp,dueUtc.Value);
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
    string CheckOrQueueChime(string device,string sender,string uuid,bool commit,bool ranked=false,int volume=200,string sound="fart") {
        string pending = ChimePath("chime-pending",device,sender,uuid);
        string claimed = ChimePath("chime-claimed",device,sender,uuid);
        string status = ChimeStatus(pending,claimed);
        if (!commit && status!="INELIGIBLE") return ranked && chimeActive ? "ACTIVE" : "ELIGIBLE";
        if (status!="ELIGIBLE") return status;
        CreateRecord(pending,new {device=device,sender_id=sender,id=uuid,volume=volume,sound=sound});
        return "QUEUED";
    }
    static void CheckChimeOwner(string owner,string pin) {
        Require(ValidId(owner) && pin!=null && Regex.IsMatch(pin,@"\A[0-9A-F]{64}\z"),"Invalid chime assignment");
    }
    static Dictionary<string,string> ReadChimeRecord(string path) {
        return ReadBatchRecord<Dictionary<string,string>>(path);
    }
    static bool ValidChimeReply(string op,string status) {
        if (op=="CHIME_GAIN_INFO") return status=="SUPPORTED";
        if (op=="CHIME_STATUS") return status=="PLAYED" || status=="FAILED" || status=="PENDING" || status=="UNKNOWN";
        if (status=="INELIGIBLE") return true;
        if (op=="CHIME" || op=="CHIME_GAIN" || op=="CHIME_SOUND") return status=="QUEUED";
        return status=="ELIGIBLE" || ((op=="CHIME_QUERY_V2" || op=="CHIME_SOUND_QUERY") && status=="ACTIVE");
    }
    static string ClaimResult(Dictionary<string,object> claim) {
        object value;
        if (!claim.TryGetValue("result",out value)) return "PENDING";
        string result=value as string;
        return result=="PLAYED" || result=="FAILED" ? result : "UNKNOWN";
    }
    public void CompleteChime(string device,string sender,string uuid,bool played) {
        CheckChime(device,uuid);
        Require(ValidId(sender),"Invalid chime sender");
        lock (gate) {
            string path=ChimePath("chime-claimed",device,sender,uuid);
            var claim=ReadBatchRecord<Dictionary<string,object>>(path);
            Require(claim!=null && (string)claim["device"]==device && (string)claim["sender_id"]==sender && (string)claim["id"]==uuid,"Missing chime claim");
            if (ClaimResult(claim)!="PENDING") return;
            claim["result"]=played ? "PLAYED" : "FAILED";
            CreateRecord(path,claim,true);
        }
    }
    string PlaybackStatus(string device,string sender,string uuid) {
        // The worker atomically renames pending to claimed. Inspect pending first.
        if (File.Exists(ChimePath("chime-pending",device,sender,uuid))) return "PENDING";
        var claim=ReadBatchRecord<Dictionary<string,object>>(ChimePath("chime-claimed",device,sender,uuid));
        return claim==null ? "UNKNOWN" : ClaimResult(claim);
    }
    public string BoardChimeStatus(string device,string uuid) {
        return ReadBoardChimeStatus(device,uuid,Int64.MaxValue);
    }
    string ReadBoardChimeStatus(string device,string uuid,long expires) {
        CheckChime(device,uuid);
        try {
            var record=ReadChimeRecord(ChimePath("chime-owners",device,id,uuid));
            if (record==null) return "UNKNOWN";
            string owner=record["owner"], pin=record["pin"];
            CheckChimeOwner(owner,pin);
            if (owner==id) {
                lock (gate) return !stopped && Pin==pin ? PlaybackStatus(device,id,uuid) : "UNKNOWN";
            }
            IPAddress target;
            long left=expires-DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            return left<=0 ? "UNKNOWN" : Exchange(owner,uuid,null,out target,"CHIME_STATUS",device,pin,(int)Math.Min(left,900));
        } catch (Exception) { return "UNKNOWN"; }
    }
    // The board worker journals either a short pre-send window or a confirmed delivery.
    long RequireBoardReceipt(string device,string uuid,bool preSend) {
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
                (string)board["state"]==(preSend ? "pending" : "delivered") && (string)board["device"]==device &&
                Regex.IsMatch((string)board["boot"],@"\A[0-9a-f]{16}\z"),"Accepted board receipt required");
            if (!preSend) return Int64.MaxValue;
            long deadline=Convert.ToInt64(board["chime_deadline_ms"]), started=Convert.ToInt64(board["started"]);
            long now=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            object selected;
            string sound = board.TryGetValue("board_sound",out selected) ? selected as string : null;
            int windowMs = sound=="siren" || sound=="clap" || sound=="gay" || sound=="blyat" ? 15000 : 5000;
            Require(started>0 && started<=now/1000 && deadline>now && deadline-now<=windowMs,
                "Expired pre-send chime");
            return deadline;
        }
    }
    static readonly string[] OfficeSpeakers = {"885277C6","BD1A6B88"};
    Row FindChimePeer(string device,string uuid,HashSet<string> excluded,HashSet<string> allowed,Stopwatch clock,Row fallback,long budgetMs,bool retryQueries,string sound,bool selectedProtocol) {
        var rows = Roster().Where(x=>x.online && !excluded.Contains(x.id) && (allowed==null || allowed.Contains(x.id)))
            .OrderBy(x=>x.id,StringComparer.Ordinal);
        var probes=!selectedProtocol && sound=="fart" ? new [] {"CHIME_QUERY_V2","CHIME_QUERY"} : new [] {"CHIME_SOUND_QUERY"};
        foreach (var group in rows.GroupBy(x=>OfficeSpeakers.Contains(x.id)).OrderByDescending(g=>g.Key)) {
            var candidates=group.ToArray();
            var answers=new string[candidates.Length];
            Parallel.For(0,candidates.Length,new ParallelOptions {MaxDegreeOfParallelism=4},i=>{
                Row row=candidates[i];
                // Only unanswered pre-send probes get a second round, before ranking or assignment.
                for (int attempt=0; attempt<(retryQueries ? 2 : 1); attempt++) {
                    long deadline=Math.Min(budgetMs,clock.ElapsedMilliseconds+600);
                    IPAddress target;
                    foreach (string op in probes) {
                        int left=(int)(deadline-clock.ElapsedMilliseconds);
                        if (left<=0) break;
                        try { answers[i]=Exchange(row.id,uuid,sound,out target,op,device,row.pin,left); return; }
                        catch (Exception) { } // Legacy peers close the ranked query.
                    }
                }
            });
            for (int i=0;i<candidates.Length;i++) {
                if (answers[i]=="ACTIVE") return candidates[i];
                if (answers[i]=="ELIGIBLE" && fallback==null) fallback=candidates[i];
            }
            if (clock.ElapsedMilliseconds>=budgetMs) break;
        }
        return fallback;
    }
    public string SendBoardChime(string device,string uuid) {
        return SendBoardChime(device,uuid,OfficeSpeakers);
    }
    public string SendBoardChime(string device,string uuid,string[] allowedOwners) {
        return ElectChime(device,uuid,allowedOwners,false);
    }
    public string SendPreBoardChime(string device,string uuid) {
        return SendPreBoardChime(device,uuid,200);
    }
    public string SendPreBoardChime(string device,string uuid,int volume) {
        return SendPreBoardChime(device,uuid,volume,"fart");
    }
    static void CheckSound(string sound) {
        switch (sound) {
            case "note": case "duet": case "chord": case "echo": case "meow":
            case "fart": case "mute": case "bell": case "pulse": case "rise":
            case "siren": case "bark": case "pipe": case "gay": case "pig": case "clap": case "ahh": case "blyat": return;
            default: throw new IOException("Invalid chime sound");
        }
    }
    public string SendPreBoardChime(string device,string uuid,int volume,string sound) {
        CheckSound(sound);
        Require(volume>=0 && volume<=400,"Invalid chime volume");
        if (volume==0 || sound=="mute") return null;
        return ElectChime(device,uuid,OfficeSpeakers,true,volume,sound);
    }
    public string SendDisplayedBoardChime(string device,string uuid,int volume,string sound,long deadline) {
        CheckSound(sound);
        Require(volume>=0 && volume<=400,"Invalid chime volume");
        long now=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        Require(deadline>now && deadline<=now+3000,"Invalid displayed chime deadline");
        if (volume==0 || sound=="mute") return null;
        return ElectChime(device,uuid,OfficeSpeakers,false,volume,sound,deadline);
    }
    string ElectChime(string device,string uuid,string[] allowedOwners,bool preSend,int volume=200,string sound="fart",long deadline=Int64.MaxValue) {
        CheckChime(device,uuid);
        bool displayed=deadline!=Int64.MaxValue;
        long expires=Math.Min(deadline,RequireBoardReceipt(device,uuid,preSend));
        var allowed=allowedOwners==null ? null : new HashSet<string>(allowedOwners);
        long wait=expires-DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        if (wait<=0 || !Monitor.TryEnter(chimeGate,displayed ? (int)Math.Min(3000,wait) : Timeout.Infinite)) return null;
        try {
            string path = ChimePath("chime-owners",device,id,uuid);
            var clock = Stopwatch.StartNew();
            long budgetMs=Math.Min(ChimeQueryBudgetMs,expires-DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
            var declined = new HashSet<string>();
            while (clock.ElapsedMilliseconds<budgetMs) {
                string owner, pin;
                bool recovered = File.Exists(path);
                if (recovered) {
                    var record = ReadChimeRecord(path);
                    owner = record["owner"]; pin = record["pin"];
                    CheckChimeOwner(owner,pin);
                    if (allowed!=null && !allowed.Contains(owner)) return null;
                    // A preboard commit may already have reached this owner. Only poll on retry.
                    // Older assignments also lack evidence of negotiated sound support.
                    if (displayed || record.ContainsKey("sound") || sound!="fart") {
                        string status=ReadBoardChimeStatus(device,uuid,expires);
                        return status=="UNKNOWN" ? null : owner;
                    }
                } else {
                    if (RecordCount(path)>=MaxChimeRecords) return null;
                    string local;
                    lock (gate) local = declined.Contains(id) || (allowed!=null && !allowed.Contains(id)) ? "INELIGIBLE" : CheckOrQueueChime(device,id,uuid,false,true);
                    Row row = local=="INELIGIBLE" ? null : new Row {id=id,pin=Pin};
                    if (local!="ACTIVE") row = FindChimePeer(device,uuid,declined,allowed,clock,row,budgetMs,(preSend || displayed) && declined.Count==0,sound,displayed);
                    if (row==null || DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()>=expires) return null;
                    owner=row.id; pin=row.pin;
                    if (preSend || displayed) CreateRecord(path,new {owner=owner,pin=pin,sound=sound});
                    else CreateRecord(path,new {owner=owner,pin=pin});
                }
                long remaining=expires-DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                if (remaining<=0) return null;
                string result;
                if (owner==id) {
                    lock (gate) {
                        Require(!stopped && pin==Pin,"Local chime identity changed");
                        if (DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()>=expires) return null;
                        result=CheckOrQueueChime(device,id,uuid,true,false,volume,sound);
                    }
                } else {
                    // Exceptions (including a lost ACK) leave this exact owner and pin on disk.
                    IPAddress target;
                    // Probe without queuing. Never retry a gain commit as a legacy commit on a lost ACK.
                    string op="CHIME";
                    string payload=volume.ToString(CultureInfo.InvariantCulture);
                    if (displayed || sound!="fart") {
                        op="CHIME_SOUND";
                        payload+=":"+sound;
                    } else if (volume!=200) {
                        try {
                            // Exchange validates the exact SUPPORTED reply and the pinned identities.
                            Exchange(owner,uuid,null,out target,"CHIME_GAIN_INFO",device,pin,(int)Math.Min(remaining,600));
                            op="CHIME_GAIN";
                        } catch (Exception) {
                            // Legacy gain is 200. A quieter request must fail silently.
                            if (volume<200) return null;
                        }
                        remaining=expires-DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                        if (remaining<=0) return null;
                    }
                    result=Exchange(owner,uuid,payload,out target,op,device,pin,(int)Math.Min(remaining,900));
                }
                if (result=="QUEUED") return owner;
                // A recovered assignment may still have an earlier commit in flight.
                // A negative answer to this retry cannot cancel that earlier request.
                if (recovered) return null;
                File.Delete(path);
                declined.Add(owner);
            }
            return null;
        } finally { Monitor.Exit(chimeGate); }
    }
    const long LegacyFileLimit = 100L * 1024 * 1024;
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
        CheckLeaf(offer.name);
        Require(offer.size>=0 && offer.sha256!=null &&
            Regex.IsMatch(offer.sha256,@"\A[0-9a-f]{64}\z"),"Invalid attachment metadata");
    }
    static void CheckLeaf(string leaf) {
        Require(!String.IsNullOrWhiteSpace(leaf) && leaf.Length<=120 && leaf==leaf.Trim() &&
            !leaf.EndsWith(".",StringComparison.Ordinal) && leaf.IndexOfAny(Path.GetInvalidFileNameChars())<0 &&
            !leaf.Any(c=>Char.IsControl(c) || Char.GetUnicodeCategory(c)==UnicodeCategory.Format) &&
            !Regex.IsMatch(leaf,@"\A(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[0-9\u00b9\u00b2\u00b3]) *(?:\.|\z)",
                RegexOptions.IgnoreCase|RegexOptions.CultureInvariant),"Invalid attachment name");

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
            case "remote-dnd": case "remote-space": case "remote-save-io": case "remote-busy": case "remote-inbox-full":
            case "remote-integrity": case "remote-conflict": case "remote-rejected": return true;
            default: return false;
        }
    }
    static string SaveFailure(Exception ex) {
        int code=ex.HResult & 0xffff;
        return ex is IOException && (code==39 || code==112) ? "remote-space" : "remote-save-io";
    }
    string CopyFileBytes(Stream input,Stream output,long length,bool verify,Action<long> progress=null,Timer idle=null) {
        var buffer = new byte[65536];
        long total=length;
        var clock=Stopwatch.StartNew();
        bool receiving=input is SslStream;
        string saveFailure=null;
        using (var hash = verify ? SHA256.Create() : null) {
            while (length>0) {
                int read;
                try { read=input.Read(buffer,0,(int)Math.Min(length,buffer.Length)); }
                catch (IOException) {
                    throw new FileFailure(receiving ? "connection-lost" : verify ? "remote-save-io" : "local-source-io");
                }
                if (read==0) throw new FileFailure(receiving ? "connection-lost" : verify ? "remote-save-io" : "local-source-io");
                if (hash!=null) hash.TransformBlock(buffer,0,read,buffer,0);
                if (saveFailure==null) {
                    if(output is SslStream) Pace(read,null);
                    try { output.Write(buffer,0,read); }
                    catch (IOException ex) {
                        if (!receiving) throw;
                        // Drain the bounded upload so the sender can read the rejection.
                        saveFailure=SaveFailure(ex);
                    }
                }
                length-=read;
                if (idle!=null) Idle(idle);
                if (progress!=null && (length==0 || clock.ElapsedMilliseconds>=250 || total-length==read)) {
                    progress(total-length);
                    clock.Restart();
                }
            }
            if (saveFailure!=null) throw new FileFailure(saveFailure);
            if (hash==null) return null;
            hash.TransformFinalBlock(buffer,0,0);
            return BitConverter.ToString(hash.Hash).Replace("-","").ToLowerInvariant();
        }
    }
    bool FileReply(Stream tls,string peer,string uuid,bool allowReady,long size,Timer timer,bool preDiagnostics) {
        string[] ack;
        bool awaitingOffer=allowReady;
        do {
            int first=tls.ReadByte();
            if (first<0 && awaitingOffer && size>LegacyFileLimit && preDiagnostics)
                throw new FileFailure("peer-update-required");
            if (first<0) throw new FileFailure("connection-lost");
            awaitingOffer=false;
            ack=ReadFrameBody(tls,first);
            Idle(timer);
        } while (allowReady && size>LegacyFileLimit && ack.Length==5 && ack[0]==Version &&
                 ack[1]=="FILE1_VERIFYING" && ack[2]==peer && ack[3]==id && ack[4]==uuid);
        if (ack.Length<5 || ack[0]!=Version || ack[2]!=peer || ack[3]!=id || ack[4]!=uuid)
            throw new FileFailure("invalid-receipt");
        if (ack.Length==6 && ack[1]=="FILE1_ERROR" && RemoteFileReason(ack[5]))
            throw new FileFailure(allowReady && size>LegacyFileLimit && ack[5]=="remote-rejected"
                ? "peer-update-required" : ack[5]);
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
                string selectedPin=null;
                bool preDiagnostics=false;
                if (size>LegacyFileLimit) {
                    lock (gate) {
                        Require(trust.ContainsKey(recipient),"Untrusted recipient");
                        selectedPin=trust[recipient].Pin;
                    }
                    preDiagnostics=FileProtocol(recipient,uuid,selectedPin,null)==FileSupport.PreDiagnostics;
                }
                string ack=ExchangeCore(recipient,uuid,caption,out target,"FILE1",null,selectedPin,DeadlineMs,source,offer,progress,null,preDiagnostics);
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
    static T ReadFileRecord<T>(string path,int limit=8192) where T:class {
        try {
            using (var f=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read|FileShare.Delete)) {
                Require(f.Length>0 && f.Length<=limit && (File.GetAttributes(path)&FileAttributes.ReparsePoint)==0,
                    "Invalid attachment record");
                return new JavaScriptSerializer {MaxJsonLength=limit,RecursionLimit=6}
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
    bool RecoverFile(FileReceipt receipt,string downloads,ref string folder,Action<long> progress) {
        string journal=FileJournal(receipt.id);
        var pending = ReadFileRecord<PendingFile>(journal);
        FileInboxSpace();
        if (pending==null) return false;
        MatchFile(pending.receipt,receipt);
        // FILE1 journals from before the Office Chat subfolder store physical
        // Downloads paths. Finish those transactions in their original folder.
        if (String.Equals(Path.GetDirectoryName(pending.temp),downloads,StringComparison.OrdinalIgnoreCase)) folder=downloads;
        Ordinary(folder);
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
                CopyFileBytes(saved,Stream.Null,saved.Length,true,progress)!=receipt.attachment.sha256)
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
            try { CheckOffer(receipt.attachment,receipt.id,receipt.text); }
            catch (InvalidDataException) { throw new FileFailure("remote-rejected"); }
            lock (gate) {
                if (File.Exists(Path.Combine(root,"airdrop-dnd"))) throw new FileFailure("remote-busy");
                if (receivingFiles.Count>=2 || !receivingFiles.Add(receipt.id)) throw new FileFailure("remote-busy");
            }
            try { StoreFile(tls,receipt,deadline); }
            finally {
                lock (reserveGate) reservations.Remove(receipt);
                lock (gate) receivingFiles.Remove(receipt.id);
            }
        } catch (Exception ex) {
            var failure=ex as FileFailure;
            string reason=failure!=null ? failure.Reason : SaveFailure(ex);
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
        Idle(deadline);
        string downloads=DownloadsDirectory(downloadsOverride);
        string folder=OfficeFolder(downloads);
        var heartbeat=Stopwatch.StartNew();
        if (RecoverFile(receipt,downloads,ref folder,bytes=>{
            Idle(deadline);
            if (receipt.attachment.size>LegacyFileLimit && heartbeat.ElapsedMilliseconds>=IdleMs/3) {
                Frame(tls,Version,"FILE1_VERIFYING",id,receipt.sender_id,receipt.id);
                heartbeat.Restart();
            }
        })) return;
        EnsureFolder(folder);
        ReserveSpace(receipt,folder,receipt.attachment.size);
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
                if (CopyFileBytes(tls,f,receipt.attachment.size,true,bytes=>{
                    lock (reserveGate) reservations[receipt]=receipt.attachment.size-bytes;
                },deadline)!=receipt.attachment.sha256)
                    throw new FileFailure("remote-integrity");
                f.Flush(true);
            }
            CacheReceivedMedia(root,staging,receipt.attachment.name,receipt.attachment.size,receipt.attachment.sha256);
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
            if (p[1]=="NETVIEW1") {
                Require(p.Length==7,"Invalid view frame");
                CheckUuid(p[4]);
                string senderPin=Fingerprint(tls.RemoteCertificate);
                SaveView(sender,senderPin,Decode(p[5]),p[6]);
                Frame(tls,Version,"NETVIEW1_ACK",id,sender,p[4],VisiblePeers());
                return;
            }
            if (p[1]=="GIPHY_CONFIG1" || p[1]=="GIPHY_CONFIG2") {
                bool status=p[1]=="GIPHY_CONFIG2";
                Require(p.Length==(status ? 8 : 6),"Invalid GIF configuration request");
                CheckUuid(p[4]);
                string senderPin=Fingerprint(tls.RemoteCertificate);
                SharedGiphy config;
                lock (gate) {
                    config=sharedGiphy;
                    Require(AssertBinding(sender,senderPin)==Decode(p[5]) && config!=null &&
                        config.Recipients.Contains(sender+"/"+senderPin),"GIF configuration unavailable");
                    if (status && p[6]==config.Revision && ValidGiphyStatus(p[7]))
                        giphyReceipts[sender+"/"+senderPin]=new GiphyReceipt {id=sender,status=p[7],checked_utc=DateTime.UtcNow.ToString("o")};
                }
                string key=config.Key.Length==0 ? "-" : config.Key;
                if (status) Frame(tls,Version,"GIPHY_CONFIG2_ACK",id,sender,p[4],key,config.Revision);
                else Frame(tls,Version,"GIPHY_CONFIG1_ACK",id,sender,p[4],key);
                return;
            }
            if (p[1]=="AI_STATS1" || p[1]=="AI_STATS2" || p[1]=="AI_STATS3" || p[1]=="AI_STATS4") {
                bool extended=p[1]!="AI_STATS1";
                Require(p.Length==(extended ? 7 : 6) && ValidStats(p[5]) && (!extended || ValidWireQuota(p[6],p[1])),"Invalid AI statistics");
                CheckUuid(p[4]);
                lock (gate) {
                    AssertBinding(sender,Fingerprint(tls.RemoteCertificate));
                    if(StatsKey(trust[sender].AiStats)!=StatsKey(p[5])) StatsReady.Set();
                    trust[sender].AiStats=p[5];
                    if(extended) ReceiveQuota(trust[sender],p[6]);
                }
                string response=extended ? WireQuota(p[1]) : null;
                if(response!=null) Frame(tls,Version,p[1]+"_ACK",id,sender,p[4],response);
                else Frame(tls,Version,p[1]+"_ACK",id,sender,p[4]);
                return;
            }
            if (p[1]=="INFO1" || p[1]=="INFO2" || (EnableFile3 && p[1]=="INFO3")) {
                Guid request;
                Require(p.Length==6 && Guid.TryParseExact(p[4],"D",out request),"Invalid diagnostic query");
                lock (gate) Require(AssertBinding(sender,Fingerprint(tls.RemoteCertificate))==Decode(p[5]),"Sender name mismatch");
                Frame(tls,Version,p[1]+"_ACK",id,sender,p[4],Release,p[1]=="INFO3" ? "FILE3" : p[1]=="INFO2" ? "FILE2" : "FILE1");
                return;
            }
            if (p[1]=="READ1" || p[1]=="TYPING1" || p[1]=="SIGNAL_INFO1") {
                Require(p.Length==6,"Invalid signal");
                CheckUuid(p[4]);
                string pin=Fingerprint(tls.RemoteCertificate);
                lock (signalGate) {
                    lock (gate) Require(AssertBinding(sender,pin)==Decode(p[5]),"Sender name mismatch");
                    if (p[1]=="READ1") StoreRead(sender,pin,p[4]);
                    else if (p[1]=="TYPING1") StoreTyping(sender,pin,p[4]);
                }
                Frame(tls,Version,p[1]+"_ACK",id,sender,p[4]);
                return;
            }
            if (p[1]=="FILE2" || (EnableFile3 && p[1]=="FILE3")) { ReceiveBatch(client,tls,p,deadline); return; }
            if (p[1]=="FILE1") { ReceiveFile(tls,p,deadline); return; }
            if (p[1]=="CHIME_SOUND_QUERY" || p[1]=="CHIME_SOUND" || p[1]=="CHIME_GAIN_INFO" || p[1]=="CHIME_GAIN" || p[1]=="CHIME_STATUS" || p[1]=="CHIME_QUERY_V2" || p[1]=="CHIME_QUERY" || p[1]=="CHIME") {
                bool gain=p[1]=="CHIME_GAIN";
                bool selected=p[1]=="CHIME_SOUND", soundQuery=p[1]=="CHIME_SOUND_QUERY";
                Require(p.Length==(gain || selected || soundQuery ? 8 : 7),"Invalid chime frame");
                string sound=soundQuery ? p[7] : "fart";
                string gainText=gain ? p[7] : null;
                if (selected) {
                    var fields=p[7].Split(':');
                    Require(fields.Length==2,"Invalid chime selection");
                    gainText=fields[0]; sound=fields[1];
                }
                CheckSound(sound);
                int volume=200;
                if (gain || selected) Require(Int32.TryParse(gainText,NumberStyles.None,CultureInfo.InvariantCulture,out volume) &&
                    volume>=0 && volume<=400,"Invalid chime volume");
                CheckChime(p[6],p[4]);
                string result;
                lock (gate) {
                    Require(AssertBinding(sender,Fingerprint(tls.RemoteCertificate))==Decode(p[5]),"Sender name mismatch");
                    if (p[1]=="CHIME_GAIN_INFO") result="SUPPORTED";
                    else if (p[1]=="CHIME_STATUS") result=PlaybackStatus(p[6],sender,p[4]);
                    else if (volume==0 || sound=="mute") result="INELIGIBLE";
                    else result=CheckOrQueueChime(p[6],sender,p[4],selected || gain || p[1]=="CHIME",soundQuery || p[1]=="CHIME_QUERY_V2",volume,sound);
                }
                Frame(tls,Version,p[1]+"_ACK",id,sender,p[4],p[6],result);
                return;
            }
            // Older processes reject the extra field, including a rollback between
            // the pinned INFO1 query and SEND. The inbox still stores ordinary text.
            bool boardNotice=p.Length==8 && p[7]=="BOARD_NOTICE1" &&
                String.CompareOrdinal(Release,"20261208161501")>=0;
            Require((p.Length==7 || boardNotice) && p[1]=="SEND","Invalid message frame");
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
    readonly object signalGate=new object();
    readonly Thread typingWorker, readWorker;
    string lastTypingToken;
    sealed class Signal {
        public string id { get; set; }
        public string fingerprint { get; set; }
        public string token { get; set; }
        public string messageId { get; set; }
        public string senderId { get; set; }
        public string senderPin { get; set; }
        public string readerId { get; set; }
        public string readerPin { get; set; }
        public long issued_ms { get; set; }
        public long expires_ms { get; set; }
        public int attempts { get; set; }
    }
    sealed class DeliveryTargets {
        public string id { get; set; }
        public Target[] targets { get; set; }
        public sealed class Target {
            public string id { get; set; }
            public string pin { get; set; }
        }
    }
    void StoreTyping(string sender,string pin,string token) {
        string folder=Path.Combine(root,"typing");
        WithDirectory(folder,()=>{
            string path=Path.Combine(folder,sender+".json");
            var old=ReadFileRecord<Signal>(path);
            long now=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            if (old!=null && old.fingerprint==pin && (old.token==token || old.expires_ms>now+3000)) return;
            if (old==null) {
                var expired=Directory.EnumerateFiles(folder,"*.json").Take(MaxPeers).ToArray();
                if (expired.Length==MaxPeers) {
                    string victim=expired.OrderBy(File.GetLastWriteTimeUtc).First();
                    Require(File.GetLastWriteTimeUtc(victim)<DateTime.UtcNow.AddSeconds(-4),"Typing table full");
                    File.Delete(victim);
                }
            }
            lock (gate) {
                AssertBinding(sender,pin);
                CreateRecord(path,new {id=sender,fingerprint=pin,token=token,expires_ms=now+4000},old!=null);
            }
        });
    }
    void StoreRead(string reader,string pin,string uuid) {
        string journals=Path.Combine(root,"deliveries");
        WithDirectory(journals,()=>{
            var journal=ReadFileRecord<DeliveryTargets>(Path.Combine(journals,uuid+".json"),2*1024*1024);
            Require(journal!=null && journal.id==uuid && journal.targets!=null &&
                journal.targets.Any(t=>t!=null && t.id==reader && t.pin==pin),"Unknown delivery target");
        });
        string parent=Path.Combine(root,"peer-read");
        WithDirectory(parent,()=>{
            string folder=Path.Combine(parent,uuid);
            if (!Directory.Exists(folder)) {
                var dirs=Directory.EnumerateDirectories(parent).Take(512).ToArray();
                if (dirs.Length==512) {
                    string oldest=dirs.OrderBy(Directory.GetLastWriteTimeUtc).First();
                    WithDirectory(oldest,()=>{
                        foreach (string f in Directory.EnumerateFiles(oldest,"*.json")) File.Delete(f);
                    });
                    Directory.Delete(oldest);
                }
                Directory.CreateDirectory(folder);
            }
            WithDirectory(folder,()=>{
                string path=Path.Combine(folder,reader+".json");
                var existing=ReadFileRecord<Signal>(path);
                if (existing!=null && existing.messageId==uuid && existing.readerId==reader && existing.readerPin==pin) return;
                lock (gate) {
                    AssertBinding(reader,pin);
                    CreateRecord(path,new {messageId=uuid,readerId=reader,readerPin=pin,readAtUtc=DateTime.UtcNow.ToString("o")},existing!=null);
                }
            });
        });
    }
    // Older peers close an unknown operation. Probe once per pinned binding and
    // cool down on failure, including when several intents share that peer.
    bool SignalReady(string peer,string pin) {
        lock (gate) {
            Binding b;
            if (!trust.TryGetValue(peer,out b) || b.Pin!=pin || ReachableEndpoint(peer,b)==null) return false;
            if (b.SignalsSupported) return true;
            if (b.NextSignalProbe>DateTime.UtcNow) return false;
            b.NextSignalProbe=DateTime.UtcNow.AddMinutes(10);
        }
        IPAddress target;
        Exchange(peer,Guid.NewGuid().ToString(),null,out target,"SIGNAL_INFO1",null,pin,1500);
        lock (gate) {
            AssertBinding(peer,pin);
            trust[peer].SignalsSupported=true;
        }
        return true;
    }
    void SendPulse() {
        var pulse=ReadFileRecord<Signal>(Path.Combine(root,"typing-outgoing.json"));
        long now=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        if (pulse==null || pulse.token==lastTypingToken || pulse.issued_ms<now-2000 || pulse.issued_ms>now) return;
        CheckUuid(pulse.token);
        lastTypingToken=pulse.token;
        if (!ValidId(pulse.id) || !SignalReady(pulse.id,pulse.fingerprint) ||
            DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()-pulse.issued_ms>2000) return;
        IPAddress target;
        Exchange(pulse.id,pulse.token,null,out target,"TYPING1",null,pulse.fingerprint,1500);
    }
    void SendPendingRead() {
        string folder=Path.Combine(root,"read-outgoing");
        WithDirectory(folder,()=>{
            DateTime now=DateTime.UtcNow;
            string path=Directory.EnumerateFiles(folder,"*.json").Take(256)
                .FirstOrDefault(f=>File.GetLastWriteTimeUtc(f)<=now);
            if (path==null) return;
            if (File.GetCreationTimeUtc(path)<now.AddDays(-7)) { File.Delete(path); return; }
            bool scheduled=false;
            try {
                var r=ReadFileRecord<Signal>(path);
                string uuid=Path.GetFileNameWithoutExtension(path);
                CheckUuid(uuid);
                Require(r!=null && r.messageId==uuid && ValidId(r.senderId) && r.senderPin!=null,"Invalid read intent");
                if (r.attempts>=8) { File.Delete(path); return; }
                if (!SignalReady(r.senderId,r.senderPin)) {
                    File.SetLastWriteTimeUtc(path,now.AddSeconds(30));
                    return;
                }
                // Reserve the attempt durably before I/O, even if we lose power after sending.
                r.attempts++;
                CreateRecord(path,new {r.messageId,r.senderId,r.senderPin,r.attempts},true,
                    now.AddSeconds(30*(1 << (r.attempts-1))));
                scheduled=true;
                IPAddress target;
                Exchange(r.senderId,uuid,null,out target,"READ1",null,r.senderPin,1800);
                File.Delete(path);
            } catch (Exception) {
                // The timestamp persists retry pacing across process restarts and skips unavailable peers.
                if (!scheduled && File.Exists(path) && File.GetLastWriteTimeUtc(path)<=now)
                    File.SetLastWriteTimeUtc(path,now.AddSeconds(30));
            }
        });
    }
    void SignalLoop(Action poll) {
        while (!stopped) {
            try { poll(); } catch (Exception) { }
            Thread.Sleep(250);
        }
    }
    static void Close(object obj) {
        try { ((TcpClient)obj).Close(); } catch (ObjectDisposedException) { }
    }
    void Serve() {
        while (!stopped) {
            try {
                using (var client = listener.AcceptTcpClient()) {
                    client.NoDelay=true;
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
    public string AuthenticatedRelease(string recipient,string pin) {
        IPAddress target;
        return Exchange(recipient,Guid.NewGuid().ToString(),null,out target,"INFO1",null,pin,1500);
    }
    static bool ValidGiphyKey(string key) {
        return key!=null && Regex.IsMatch(key,@"\A[A-Za-z0-9_-]{12,128}\z");
    }
    static bool ValidGiphyStatus(string value) {
        return value=="ready" || value=="api-error" || value=="no-preview" || value=="saved" || value=="off";
    }
    static bool ValidGiphyRevision(string value) {
        return value!=null && Regex.IsMatch(value,@"\A[0-9a-f]{32}\z");
    }
    public void SetSharedGiphy(string key,string[] recipients,string revision) {
        lock (gate) {
            if (key==null) { sharedGiphy=null; giphyReceipts.Clear(); return; }
            Require(ValidGiphyRevision(revision) && (key.Length==0 || ValidGiphyKey(key)),"Invalid GIF configuration");
            if (sharedGiphy==null || sharedGiphy.Revision!=revision) giphyReceipts.Clear();
            sharedGiphy=new SharedGiphy {Key=key,Revision=revision,Recipients=new HashSet<string>(recipients,StringComparer.Ordinal)};
        }
    }
    public GiphyReceipt[] SharedGiphyStatus() {
        lock (gate) return sharedGiphy==null ? new GiphyReceipt[0] :
            giphyReceipts.Where(x=>sharedGiphy.Recipients.Contains(x.Key)).Select(x=>x.Value).OrderBy(x=>x.id).ToArray();
    }
    public Task<string> RequestSharedGiphy(string recipient,string pin) {
        return Task.Run(() => {
            IPAddress target;
            return Exchange(recipient,Guid.NewGuid().ToString(),null,out target,"GIPHY_CONFIG1",null,pin,2000);
        });
    }
    public Task<string> RequestSharedGiphyStatus(string recipient,string pin,string revision,string status) {
        string feedback=ValidGiphyRevision(revision) && ValidGiphyStatus(status) ? revision+"|"+status : "-|-";
        return Task.Run(() => {
            IPAddress target;
            return Exchange(recipient,Guid.NewGuid().ToString(),feedback,out target,"GIPHY_CONFIG2",null,pin,2500);
        });
    }
    public static Task<string> CheckSharedGiphy(string key) {
        return Task.Run(() => {
            if (!ValidGiphyKey(key)) return "api-error";
            try {
                ServicePointManager.SecurityProtocol|=SecurityProtocolType.Tls12;
                var request=(HttpWebRequest)WebRequest.Create("https://api.giphy.com/v1/gifs/search?api_key="+
                    Uri.EscapeDataString(key)+"&q=cat&limit=1&rating=pg-13&lang=uk&bundle=messaging_non_clips");
                request.AllowAutoRedirect=false;
                request.Timeout=6000; request.ReadWriteTimeout=5000;
                using (var response=request.GetResponse())
                using (var reader=new StreamReader(response.GetResponseStream(),Utf8)) {
                    var payload=new JavaScriptSerializer().DeserializeObject(reader.ReadToEnd()) as Dictionary<string,object>;
                    object records, images, rendition, raw;
                    if (payload==null || !payload.TryGetValue("data",out records)) return "no-preview";
                    var gifs=records as object[];
                    var gif=gifs==null ? null : gifs.FirstOrDefault() as Dictionary<string,object>;
                    if (gif==null || !gif.TryGetValue("images",out images)) return "no-preview";
                    var variants=images as Dictionary<string,object>;
                    foreach (var name in new[]{"fixed_width_small","fixed_width","downsized","original"}) {
                        if (variants==null || !variants.TryGetValue(name,out rendition)) continue;
                        var fields=rendition as Dictionary<string,object>;
                        Uri media;
                        if (fields!=null && fields.TryGetValue("url",out raw) && Uri.TryCreate(raw as string,UriKind.Absolute,out media) &&
                            media.Scheme=="https" && media.Host.EndsWith(".giphy.com",StringComparison.OrdinalIgnoreCase)) return "ready";
                    }
                    return "no-preview";
                }
            } catch (Exception) { return "api-error"; }
        });
    }
    public string SendBoardNotice(string recipient,string pin,string uuid,string body) {
        IPAddress target;
        return Exchange(recipient,uuid,body,out target,"SEND_BOARD_NOTICE",null,pin);
    }
    public Task<string> Probe(string recipient,string pin) {
        Require(pin != null && Regex.IsMatch(pin,@"\A[0-9A-F]{64}\z"),"Invalid diagnostic peer pin");
        return Task.Run(() => {
            IPAddress target;
            try {
                Exchange(recipient,Guid.NewGuid().ToString(),null,out target,"INFO1",null,pin);
                return "ok";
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
                        int timeoutMs,FileStream source,FileOffer offer,Action<string,long> progress=null,BatchTransfer transfer=null,
                        bool preDiagnostics=false,IPEndPoint reconnectEndpoint=null,Binding reconnectBinding=null) {
        target = null;
        if (op=="SEND" || op=="SEND_BOARD_NOTICE") CheckMessage(uuid,body);
        Binding b;
        IPEndPoint endpoint;
        using (var client = new TcpClient(new IPEndPoint(bind,0))) {
            // Coalesce TLS segments on bulk uploads, not latency-sensitive controls.
            client.NoDelay=true;
            lock (gate) {
                Require(!stopped && recipient != id && trust.ContainsKey(recipient), "Untrusted recipient");
                b = trust[recipient];
                Require(selectedPin==null || selectedPin==b.Pin,"Selected peer binding changed");
                if (reconnectEndpoint != null)
                    Require(b == reconnectBinding && reconnectEndpoint.Address.Equals(b.Route) && reconnectEndpoint.Port == b.RoutePort &&
                        LocalPeer(reconnectEndpoint.Address),"Saved peer route changed");
                endpoint = reconnectEndpoint ?? ReachableEndpoint(recipient,b);
                Require(endpoint != null,"Peer offline");
                target = endpoint.Address;
                if (transfer!=null) { transfer.Check(); transfer.Client=client; }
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
                        lock(gate) {
                            AssertBinding(recipient,pin);
                            if (ReachableEndpoint(recipient,trust[recipient])!=null &&
                                endpoint.Equals(ReachableEndpoint(recipient,trust[recipient])))
                                trust[recipient].TlsOk=aiClock.ElapsedMilliseconds;
                        }
                        if (op=="NETVIEW1") {
                            Require(selectedPin!=null,"Peer view requires a pinned recipient");
                            Frame(tls,Version,op,id,recipient,uuid,B64(name),VisiblePeers());
                            var response=ReadFrame(tls);
                            Require(response.Length==6 && response.Take(5).SequenceEqual(new[]{Version,"NETVIEW1_ACK",recipient,id,uuid}),"Invalid peer view receipt");
                            SaveView(recipient,pin,null,response[5]);
                            return uuid;
                        }
                        if (op=="AI_STATS1" || op=="AI_STATS2" || op=="AI_STATS3" || op=="AI_STATS4") {
                            Require(selectedPin!=null && ValidStats(body),"Invalid AI statistics");
                            if(op!="AI_STATS1") {
                                string q=WireQuota(op);
                                if(q==null) return null;
                                Frame(tls,Version,op,id,recipient,uuid,body,q);
                            } else Frame(tls,Version,op,id,recipient,uuid,body);
                            var reply=ReadFrame(tls);
                            Require((reply.Length==5 || (op!="AI_STATS1" && reply.Length==6 && ValidWireQuota(reply[5],op))) &&
                                reply.Take(5).SequenceEqual(new[]{Version,op+"_ACK",recipient,id,uuid}),"Invalid AI statistics receipt");
                            if(reply.Length==6) lock(gate) {
                                AssertBinding(recipient,pin);
                                ReceiveQuota(trust[recipient],reply[5]);
                            }
                            return uuid;
                        }
                        if (op=="GIPHY_CONFIG1" || op=="GIPHY_CONFIG2") {
                            Require(selectedPin!=null,"GIF configuration requires a pinned source");
                            bool status=op=="GIPHY_CONFIG2";
                            if (status) {
                                var feedback=body.Split('|');
                                Frame(tls,Version,op,id,recipient,uuid,B64(name),feedback[0],feedback[1]);
                            } else Frame(tls,Version,op,id,recipient,uuid,B64(name));
                            var reply=ReadFrame(tls);
                            Require(reply.Length==(status ? 7 : 6) && reply[0]==Version && reply[1]==op+"_ACK" &&
                                reply[2]==recipient && reply[3]==id && reply[4]==uuid &&
                                (reply[5]=="-" || ValidGiphyKey(reply[5])) && (!status || ValidGiphyRevision(reply[6])),"Invalid GIF configuration reply");
                            lock (gate) AssertBinding(recipient,pin);
                            if (status) return reply[6]+"|"+(reply[5]=="-" ? "" : reply[5]);
                            return reply[5]=="-" ? "" : reply[5];
                        }
                        if (op=="READ1" || op=="TYPING1" || op=="SIGNAL_INFO1") {
                            Frame(tls,Version,op,id,recipient,uuid,B64(name));
                            var reply=ReadFrame(tls);
                            Require(reply.SequenceEqual(new[]{Version,op+"_ACK",recipient,id,uuid}),"Invalid signal receipt");
                            lock (gate) AssertBinding(recipient,pin);
                            return uuid;
                        }
                        if (op=="FILE2") return SendBatch(tls,deadline,transfer,pin);
                        if (op=="INFO1" || op=="INFO2" || op=="INFO3") {
                            Frame(tls,Version,op,id,recipient,uuid,B64(name));
                            var info = ReadFrame(tls);
                            Require(info.Length==7 && info[0]==Version && info[1]==op+"_ACK" && info[2]==recipient &&
                                info[3]==id && info[4]==uuid && ValidRelease(info[5]) &&
                                (op=="INFO3" ? info[6]=="FILE3" : op=="INFO2" ? info[6]=="FILE2" : (info[6]=="FILE1" || info[6]=="NONE")),"Invalid diagnostic receipt");
                            lock (gate) {
                                AssertBinding(recipient,pin);
                                b = trust[recipient];
                                b.Release = info[5]=="-" ? null : info[5];
                                b.Files = info[6]!="NONE";
                                if (op=="INFO2" || op=="INFO3") b.Files2=true;
                                if (op=="INFO3") b.DropAt=aiClock.ElapsedMilliseconds;
                                b.Contact = DateTime.UtcNow.ToString("o");
                                if (reconnectEndpoint != null && b == reconnectBinding && endpoint.Address.Equals(b.Route) &&
                                    endpoint.Port == b.RoutePort && LocalPeer(endpoint.Address))
                                    b.ReconnectedUntil = aiClock.ElapsedMilliseconds + 40000;
                            }
                            return info[5];
                        }
                        if (op=="FILE1") {
                            Require(pin==b.Pin,"Attachment recipient binding changed");
                            Frame(tls,Version,op,id,recipient,uuid,B64(name),B64(body),B64(offer.name),
                                  offer.size.ToString(CultureInfo.InvariantCulture),offer.sha256);
                            Idle(deadline);
                            if (!FileReply(tls,recipient,uuid,true,offer.size,deadline,preDiagnostics)) {
                                lock (gate) AssertBinding(recipient,pin);
                                CopyFileBytes(source,tls,offer.size,false,bytes=>{ if (progress!=null) progress("sending",bytes); },deadline);
                                tls.Flush();
                                if (progress!=null) progress("saving",offer.size);
                                FileReply(tls,recipient,uuid,false,offer.size,deadline,preDiagnostics);
                            }
                            if (progress!=null) progress("receipt",offer.size);
                            return uuid;
                        }
                        if (op!="SEND" && op!="SEND_BOARD_NOTICE") {
                            if (op=="CHIME_GAIN" || op=="CHIME_SOUND_QUERY" || op=="CHIME_SOUND") Frame(tls,Version,op,id,recipient,uuid,B64(name),device,body);
                            else Frame(tls,Version,op,id,recipient,uuid,B64(name),device);
                            var reply = ReadFrame(tls);
                            Require(reply.Length==7 && reply[0]==Version && reply[1]==op+"_ACK" && reply[2]==recipient &&
                                reply[3]==id && reply[4]==uuid && reply[5]==device && ValidChimeReply(op,reply[6]),"Invalid chime receipt");
                            lock (gate) AssertBinding(recipient,pin);
                            return reply[6];
                        }
                        if (op=="SEND_BOARD_NOTICE")
                            Frame(tls,Version,"SEND",id,recipient,uuid,B64(name),B64(body),"BOARD_NOTICE1");
                        else Frame(tls,Version,"SEND",id,recipient,uuid,B64(name),B64(body));
                        var ack = ReadFrame(tls);
                        Require(ack.Length==5 && ack[0]==Version && ack[1]=="ACK" &&
                            ack[2]==recipient && ack[3]==id && ack[4]==uuid, "Invalid peer receipt");
                        return uuid;
                    }
                }
            } finally { lock (gate) active.Remove(client); }
        }
    }
    const int LegacyBatchLimit=4096, LegacyManifestLimit=2*1024*1024;
    const int BatchLimit=32768, ManifestLimit=16*1024*1024, IdleMs=30000;
    public sealed class BatchEntry {
        public string path, name;
        public long size, mtime;
        public bool directory;
    }
    public sealed class BatchProgress {
        public string id,recipient_id,sender_id,direction,phase,filename;
        public long completed,total;
        public double bytes_per_second;
        public bool anonymous;
    }
    sealed class BatchTransfer {
        public string Id, Sender, Recipient, Caption, Direction, Phase="waiting";
        public BatchEntry[] Entries;
        public long Total, Completed, SampleBytes;
        public double Rate;
        public readonly Stopwatch Sample=Stopwatch.StartNew();
        public volatile bool Cancelled;
        public bool Committing, Modern, Replay;
        public string CancelMarker;
        long nextCancelCheck;
        public TcpClient Client;
        public void Check(bool final=false) {
            if (!Committing && CancelMarker!=null && (final || Stopwatch.GetTimestamp()>=nextCancelCheck)) {
                nextCancelCheck=Stopwatch.GetTimestamp()+Stopwatch.Frequency/16;
                if (File.Exists(CancelMarker)) Cancelled=true;
            }
            if (Cancelled) throw new FileFailure("cancelled");
        }

        public void Update(string phase,long bytes) {
            Check();
            lock (this) {
                if (Sample.ElapsedMilliseconds>=250 || phase!=Phase) {
                    Rate=Sample.ElapsedMilliseconds==0 ? 0 : Math.Max(0,bytes-SampleBytes)/Sample.Elapsed.TotalSeconds;
                    SampleBytes=bytes;
                    Sample.Restart();
                }
                Completed=bytes; Phase=phase;
            }
        }
        public BatchProgress Snapshot() {
            lock (this) return new BatchProgress {id=Id,sender_id=Sender,recipient_id=Recipient,direction=Direction,
                phase=Phase,completed=Completed,total=Total,bytes_per_second=Rate,
                filename=Entries!=null && Entries.Length==1 && Entries[0]!=null ? Entries[0].name : null,
                // The desktop flag mark (U+2063 [a] U+2063) keeps an anonymous transfer out of its sender's chat.
                anonymous=Regex.IsMatch(Caption ?? "",@"\A(?:⁣⟦[au]⟧⁣)*⁣⟦a⟧⁣")};
        }
    }
    readonly List<BatchTransfer> batches=new List<BatchTransfer>();
    public BatchProgress[] File2Progress() { lock (gate) return batches.Select(x=>x.Snapshot()).ToArray(); }
    public void CancelFile2(string uuid) { CancelFile2(uuid,null); }
    public void CancelFile2(string uuid,string recipient) {
        lock (gate) foreach (var x in batches.Where(x=>x.Id==uuid && (recipient==null || recipient==x.Recipient))) {
            // After the final SHA the receiver can already have committed the file.
            // Keep the socket alive to collect its receipt instead of claiming cancellation.
            if (x.Committing) continue;
            x.Cancelled=true;
            if (x.Client!=null) Close(x.Client);
        }
    }
    static void Ordinary(string path) {
        for (string current=Path.GetFullPath(path);current!=null;current=Path.GetDirectoryName(current))
            Require((File.GetAttributes(current)&FileAttributes.ReparsePoint)==0,"Reparse point in transfer path");
    }
    // Source files are user-selected, not private mailbox or destination paths.
    // Only hydrated Cloud Files tags are allowed; links never participate.
    [StructLayout(LayoutKind.Sequential)]
    struct AttributeTag { public uint Attributes, Tag; }
    [DllImport("kernel32.dll",SetLastError=true)]
    static extern bool GetFileInformationByHandleEx(Microsoft.Win32.SafeHandles.SafeFileHandle handle,
        int kind,out AttributeTag info,uint length);
    static uint ReparseTag(Microsoft.Win32.SafeHandles.SafeFileHandle handle) {
        AttributeTag data;
        if (handle.IsInvalid || !GetFileInformationByHandleEx(handle,9,out data,8) ||
            (data.Attributes & (uint)FileAttributes.ReparsePoint)==0) return 0;
        return data.Tag;
    }
    static bool LocalCloud(uint tag,uint attributes) {
        // IO_REPARSE_TAG_CLOUD through CLOUD_F. No name-surrogate tags.
        // A directory can advertise recall because one child is online only;
        // inspect each selected file individually before starting the batch.
        const uint recallOnOpen=0x00040000u,offlineOrRecallData=0x00401000u;
        return (tag & 0xffff0fffu)==0x9000001au && (attributes & recallOnOpen)==0 &&
            ((attributes & (uint)FileAttributes.Directory)!=0 || (attributes & offlineOrRecallData)==0);
    }
    static void CheckCloud(Microsoft.Win32.SafeHandles.SafeFileHandle handle,uint attributes) {
        uint tag=ReparseTag(handle);
        if (LocalCloud(tag,attributes)) return;
        if ((tag & 0xffff0fffu)==0x9000001au) throw new FileFailure("cloud-offline");
        throw new FileFailure("unsafe-path");
    }
    public static void CheckSourcePath(string path) {
        string parent=Path.GetDirectoryName(path);
        if (parent!=null) CheckSourcePath(parent);
        var attrs=File.GetAttributes(path);
        if ((attrs&FileAttributes.ReparsePoint)!=0) {
            using (var h=CreateFile(path,0,7,IntPtr.Zero,3,0x02200000,IntPtr.Zero))
                CheckCloud(h,(uint)attrs);
        }
    }

    // Only the OS-configured desktop may be a local junction. Pin its target
    // in the queue, never follow a selected link or a link inside the tree.
    public static string ResolveDesktopSource(string path,string desktop) {
        if (String.IsNullOrEmpty(desktop)) return path;
        string baseDir=Path.GetFullPath(desktop).TrimEnd('\\');
        if (!path.StartsWith(baseDir+"\\",StringComparison.OrdinalIgnoreCase) ||
            !Regex.IsMatch(baseDir,@"\A[A-Za-z]:\\") ||
            (File.GetAttributes(baseDir)&FileAttributes.ReparsePoint)==0) return path;
        string parent=Path.GetDirectoryName(baseDir);
        if (parent!=null) CheckSourcePath(parent);
        using (var link=CreateFile(baseDir,0,3,IntPtr.Zero,3,0x02200000,IntPtr.Zero)) {
            if (ReparseTag(link)!=0xa0000003u) return path;
            using (var target=CreateFile(baseDir,0,3,IntPtr.Zero,3,0x02000000,IntPtr.Zero)) {
                var buffer=new StringBuilder(32768);
                uint len=target.IsInvalid ? 0u : GetFinalPathNameByHandle(target,buffer,(uint)buffer.Capacity,0);
                if (len==0 || len>=buffer.Capacity) throw new IOException("Reparse path rejected");
                string physical=NormalizeDownloads(buffer.ToString());
                Require(Regex.IsMatch(physical,@"\A[A-Za-z]:\\") &&
                    new DriveInfo(Path.GetPathRoot(physical)).DriveType==DriveType.Fixed,"Reparse path rejected");
                return Path.Combine(physical,path.Substring(baseDir.Length+1));
            }
        }
    }
    static string Hex(byte[] bytes) { return BitConverter.ToString(bytes).Replace("-","").ToLowerInvariant(); }
    static string Digest(byte[] data) { using (var h=SHA256.Create()) return Hex(h.ComputeHash(data)); }
    static string ManifestDigest(BatchEntry[] entries) {
        using (var hash=SHA256.Create())
        using (var sink=new CryptoStream(Stream.Null,hash,CryptoStreamMode.Write))
        using (var writer=new BinaryWriter(sink,Utf8,true)) {
            foreach (var entry in entries) {
                writer.Write(entry.name); writer.Write(entry.size);
                writer.Write(entry.mtime); writer.Write(entry.directory);
            }
            writer.Flush(); sink.FlushFinalBlock();
            return Hex(hash.Hash);
        }
    }
    static JavaScriptSerializer BatchJson() { return new JavaScriptSerializer {MaxJsonLength=ManifestLimit,RecursionLimit=8}; }
    // Only content-addressed images are selectable inside the mailbox. Recheck
    // the exact parent, digest and single-link handle on queueing AND replay.
    static string ClipboardDigest(string mailbox,string path,bool directory) {
        string prefix=Path.GetFullPath(mailbox).TrimEnd(Path.DirectorySeparatorChar)+Path.DirectorySeparatorChar;
        Require(!prefix.StartsWith(path.TrimEnd(Path.DirectorySeparatorChar)+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase),
            "Invalid attachment source");
        if (!path.StartsWith(prefix,StringComparison.OrdinalIgnoreCase)) return null;
        if (!directory && String.Equals(Path.GetDirectoryName(path),Path.Combine(prefix,"received-media"),StringComparison.OrdinalIgnoreCase)) {
            string leaf=Path.GetFileName(path);
            Require(Regex.IsMatch(leaf,@"\A[0-9a-f]{64}\.(gif|png|jpe?g|bmp|tiff?)\z"),"Invalid received image source");
            return leaf.Substring(0,64).ToUpperInvariant();
        }
        var match=Regex.Match(Path.GetFileName(path),@"\A(?:Зображення-(?<sha>[0-9A-F]{64})\.png|GIF-(?<sha>[0-9A-F]{64})\.gif)\z");
        Require(!directory && match.Success && String.Equals(Path.GetDirectoryName(path),
            Path.Combine(prefix,"clipboard-images"),StringComparison.OrdinalIgnoreCase),"Invalid clipboard image source");
        return match.Groups["sha"].Value;
    }
    static void CheckGif(Stream stream) {
        Require(stream.Length>=27 && stream.Length<=16*1024*1024,"Invalid GIF size");
        var signature=Encoding.ASCII.GetString(Exact(stream,6));
        Require(signature=="GIF89a" || signature=="GIF87a","Invalid GIF header");
        stream.Position=stream.Length-1;
        Require(stream.ReadByte()==0x3b,"Incomplete GIF");
        stream.Position=0;
    }
    // Picker IDs are not content hashes. Pin bytes once per distinct GIF, including
    // drafts saved by older versions. Keep provider names in the user-facing message.
    public static string PinPickerGif(string mailbox,string path) {
        string folder=Path.Combine(Path.GetFullPath(mailbox),"clipboard-images");
        Require(Path.GetFullPath(path)==path && String.Equals(Path.GetDirectoryName(path),folder,StringComparison.OrdinalIgnoreCase) &&
            Regex.IsMatch(Path.GetFileName(path),@"\A(?:giphy-[a-zA-Z0-9]{1,64}|Noto-[a-z0-9-]{1,64}|Commons-[0-9]{1,20})\.gif\z"),
            "Invalid GIF source");
        using (var input=OpenPlain(path,false,false,false,true))
        using (var sha=SHA256.Create()) {
            CheckGif(input);
            string digest=BitConverter.ToString(sha.ComputeHash(input)).Replace("-","");
            string target=Path.Combine(folder,"GIF-"+digest+".gif");
            WithDirectory(folder,()=>{
                if (File.Exists(target)) return;
                string temp=Path.Combine(folder,Guid.NewGuid().ToString("N")+".tmp");
                var output=new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None);
                try {
                    using (output) {
                        input.Position=0;
                        input.CopyTo(output);
                    }
                    try { File.Move(temp,target); }
                    catch (IOException) { if (!File.Exists(target)) throw; }
                } finally { File.Delete(temp); }
            });
            return target;
        }
    }
    static FileStream OpenVerifiedClipboard(string path,string digest) {
        var stream=OpenPlain(path,false,false,false,true);
        try {
            if (path.EndsWith(".gif",StringComparison.Ordinal)) CheckGif(stream);
            else if (path.EndsWith(".png",StringComparison.Ordinal)) {
                byte[] header={137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82};
                byte[] end={0,0,0,0,73,69,78,68,174,66,96,130};
                Require(stream.Length>=57 && Exact(stream,header.Length).SequenceEqual(header),"Invalid clipboard PNG");
                stream.Position=stream.Length-end.Length;
                Require(Exact(stream,end.Length).SequenceEqual(end),"Invalid clipboard PNG");
            } else {
                Require(stream.Length>=4 && stream.Length<=16L*1024*1024,"Invalid received image size");
                var header=Exact(stream,4);
                string ext=Path.GetExtension(path);
                Require((ext==".jpg" || ext==".jpeg") ? header[0]==255 && header[1]==216 && header[2]==255 :
                    ext==".bmp" ? header[0]==66 && header[1]==77 :
                    (ext==".tif" || ext==".tiff") && (header.SequenceEqual(new byte[]{73,73,42,0}) ||
                    header.SequenceEqual(new byte[]{77,77,0,42})),"Invalid received image header");
            }
            stream.Position=0;
            using (var hash=SHA256.Create())
                Require(BitConverter.ToString(hash.ComputeHash(stream)).Replace("-","")==digest,"Clipboard image digest mismatch");
            stream.Position=0;
            return stream;
        } catch { stream.Dispose(); throw; }
    }
    public static void CheckClipboardSource(string mailbox,string path,bool directory) {
        Require(path!=null && Path.GetFullPath(path)==path,"Invalid clipboard image path");
        string digest=ClipboardDigest(mailbox,path,directory);
        Require(digest!=null,"Invalid clipboard image source");
        using (OpenVerifiedClipboard(path,digest)) { }
    }
    long ValidateEntries(BatchEntry[] entries,bool local) {
        Require(entries!=null && entries.Length>0 && entries.Length<=BatchLimit,"Invalid entry count");
        var kinds=new Dictionary<string,bool>(StringComparer.OrdinalIgnoreCase);
        var spellings=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
        var explicitNames=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long total=0;
        foreach (var e in entries) {
            Require(e!=null && e.name!=null && e.name.Length<=1024 && e.size>=0 && (!e.directory || e.size==0)
                && explicitNames.Add(e.name),"Invalid or duplicate entry");
            var parts=e.name.Split('/');
            Require(parts.Length<=32,"Tree too deep");
            string name=null;
            for (int i=0;i<parts.Length;i++) {
                CheckLeaf(parts[i]);
                Require(!Regex.IsMatch(parts[i],@"\A[^.]{1,6}~[0-9]+(?:\.|\z)") && !Regex.IsMatch(parts[i],@"\A\.lf-[a-fA-F0-9-]{36}\z",RegexOptions.IgnoreCase),"Reserved transfer name");
                name=name==null ? parts[i] : name+"/"+parts[i];
                bool directory=i<parts.Length-1 || e.directory, kind;
                if (kinds.TryGetValue(name,out kind))
                    Require(kind==directory && spellings[name]==name,"Conflicting tree paths");
                else { kinds.Add(name,directory); spellings.Add(name,name); }
            }
            total=checked(total+e.size);
            if (local) {
                Require(e.path!=null && Path.IsPathRooted(e.path) && Path.GetFullPath(e.path)==e.path,"Invalid source path");
                if (ClipboardDigest(root,e.path,e.directory)==null) CheckSourcePath(e.path);
                else Ordinary(e.path);
                Require(Directory.Exists(e.path)==e.directory,"Source type changed");
                if (!e.directory) {
                    var info=new FileInfo(e.path);
                    if (info.Length!=e.size || (e.mtime!=0 && info.LastWriteTimeUtc.Ticks!=e.mtime)) throw new FileFailure("source-changed");
                    e.mtime=info.LastWriteTimeUtc.Ticks;
                }
            } else Require(e.path==null,"Unexpected source path");
        }
        return total;
    }
    enum FileSupport { None, PreDiagnostics, File1, File2 }
    FileSupport FileProtocol(string recipient,string uuid,string pin,BatchTransfer transfer) {
        lock (gate) {
            AssertBinding(recipient,pin);
            var binding=trust[recipient];
            if (binding.Files2.HasValue)
                return binding.Files2.Value ? FileSupport.File2 : binding.Files==true ? FileSupport.File1 : FileSupport.None;
        }
        IPAddress target;
        try {
            ExchangeCore(recipient,uuid,null,out target,"INFO2",null,pin,DeadlineMs,null,null,null,transfer);
            return FileSupport.File2;
        } catch (EmptyFrame) {
            // Legacy receivers close an unknown command without a reply. A timeout
            // or broken TLS stream is not evidence of a legacy file protocol.
            if (transfer!=null) transfer.Check();
            try { ExchangeCore(recipient,uuid,null,out target,"INFO1",null,pin,DeadlineMs,null,null,null,transfer); }
            catch (EmptyFrame) {
                lock (gate) {
                    AssertBinding(recipient,pin);
                    if (!trust[recipient].Files.HasValue) return FileSupport.PreDiagnostics;
                }
                throw;
            }
        }
        lock (gate) {
            AssertBinding(recipient,pin);
            if (trust[recipient].Files2==true) return FileSupport.File2;
            return trust[recipient].Files==true ? FileSupport.File1 : FileSupport.None;
        }
    }
    public int File2SendLimit { get { return 12; } }
    public Task<string> StartFile2(string recipient,string uuid,string manifestJson,string caption) {
        return StartFile2(recipient,uuid,manifestJson,caption,-1);
    }
    public Task<string> StartFile2(string recipient,string uuid,string manifestJson,string caption,long generation) {
        CheckUuid(uuid);
        if (caption!="") CheckMessage(uuid,caption);
        Require(manifestJson!=null && manifestJson.Length<=ManifestLimit && Utf8.GetByteCount(manifestJson)<=ManifestLimit,"Oversized transfer manifest");
        var x=new BatchTransfer {Sender=id,Recipient=recipient,Id=uuid,Caption=caption,Direction="outgoing"};
        string pin;
        lock (gate) {
            Binding b;
            Require(!stopped && trust.TryGetValue(recipient,out b),"Untrusted recipient");
            pin=trust[recipient].Pin;
            if (generation>=0) x.CancelMarker=Path.Combine(root,"attempts",uuid+"."+recipient+"."+generation.ToString(CultureInfo.InvariantCulture)+".cancel");
            if (batches.Count(y=>y.Direction=="outgoing")>=File2SendLimit || batches.Any(y=>y.Recipient==recipient && y.Id==uuid))
                throw new FileFailure("local-busy");
            batches.Add(x);
        }
        return Task.Run(()=>{
            IPAddress target=null;
            try {
                x.Entries=BatchJson().Deserialize<BatchEntry[]>(manifestJson);
                try { x.Total=ValidateEntries(x.Entries,true); }
                catch (FileFailure) { throw; }
                catch (InvalidDataException) { throw; }
                catch (IOException) { throw new FileFailure("local-source-io"); }
                catch (UnauthorizedAccessException) { throw new FileFailure("local-source-io"); }
                var protocol=FileProtocol(recipient,uuid,pin,x);
                x.Check();
                lock(gate) {
                    AssertBinding(recipient,pin);
                    x.Modern=SupportsDrop(trust[recipient]);
                }
                // An authenticated, TCP-only reconnect can precede the first signed DROP3 beacon.
                // Probe only when legacy limits might matter, never resend after a failed upload.
                if (EnableFile3 && protocol==FileSupport.File2 && !x.Modern &&
                    (x.Entries.Length>LegacyBatchLimit || Utf8.GetByteCount(manifestJson)>LegacyManifestLimit)) {
                    try {
                        ExchangeCore(recipient,uuid,null,out target,"INFO3",null,pin,DeadlineMs,null,null,null,x);
                        x.Modern=true;
                    } catch (EmptyFrame) { x.Check(); }
                }
                if (protocol==FileSupport.File2) return ExchangeCore(recipient,uuid,caption,out target,"FILE2",null,pin,DeadlineMs,null,null,null,x);
                if (protocol==FileSupport.None) throw new FileFailure("legacy-unsupported");
                var e=x.Entries[0];
                if (x.Entries.Length!=1 || e.directory || e.name.Contains("/"))
                    throw new FileFailure("legacy-unsupported");
                using (var f=OpenSource(e)) {
                    x.Update("verifying",0);
                    string sha=CopyFileBytes(f,Stream.Null,e.size,true,bytes=>x.Check());
                    f.Position=0;
                    var offer=new FileOffer {name=e.name,size=e.size,sha256=sha};
                    return ExchangeCore(recipient,uuid,caption,out target,"FILE1",null,pin,DeadlineMs,f,offer,x.Update,x,protocol==FileSupport.PreDiagnostics);
                }
            } catch (Exception ex) {
                string reason=x.Cancelled ? "cancelled" : ex is FileFailure ? ((FileFailure)ex).Reason :
                    ex is AuthenticationException ? "tls-rejected" : ex.Message=="Peer offline" ? "connect-failed" :
                    ex.Message=="Invalid transfer receipt" || ex.Message=="Invalid transfer response" ||
                    ex.Message=="Invalid transfer reply" || ex.Message=="Invalid diagnostic receipt" ||
                    ex.Message=="Invalid resume offset" || ex.Message=="Invalid peer frame length" ? "invalid-receipt" :
                    ex.Message=="Clipboard image digest mismatch" ? "source-changed" :
                    ex is ArgumentException || ex is FormatException || ex is OverflowException || ex is InvalidDataException ? "invalid-attachment" :
                    ex is SocketException ? "connect-failed" : "connection-lost";
                if (x.Committing && (reason=="connection-lost" || reason=="connect-failed" || reason=="invalid-receipt"))
                    reason="receipt-lost";
                if(reason=="connection-lost" || reason=="connect-failed" || reason=="tls-rejected" || reason=="receipt-lost") {
                    lock(gate) {
                        Binding failed;
                        if(trust.TryGetValue(recipient,out failed) && failed.Pin==pin) {
                            failed.TlsFailed=aiClock.ElapsedMilliseconds;
                            failed.TlsOk=-1;
                            failed.NextView=failed.TlsFailed+2000;
                        }
                    }
                }
                Note(sendErrors,recipient,recipient,null,target,reason,reason,0);
                throw new FileFailure(reason);
            } finally { lock (gate) batches.Remove(x); }
        });
    }
    FileStream OpenSource(BatchEntry e,ParentLock parent=null) {
        FileStream f;
        string digest=ClipboardDigest(root,e.path,false);
        try { f=digest==null ? OpenPlain(e.path,false,false,false,false,parent,true) : OpenVerifiedClipboard(e.path,digest); }
        catch (FileFailure) { throw; }
        catch (IOException) { throw new FileFailure("local-source-io"); }
        catch (UnauthorizedAccessException) { throw new FileFailure("local-source-io"); }
        try {
            if (f.Length!=e.size || File.GetLastWriteTimeUtc(e.path).Ticks!=e.mtime) throw new FileFailure("source-changed");
            return f;
        } catch { f.Dispose(); throw; }
    }
    static void Fill(Stream input,byte[] buffer,int count,Timer timer) {
        for (int used=0;used<count;) {
            int n=input.Read(buffer,used,count-used);
            if (n==0) throw new EndOfStreamException();
            used+=n;
            Idle(timer);
        }
    }
    static void Idle(Timer timer) { timer.Change(IdleMs,Timeout.Infinite); }
    static string[] BatchReply(Stream tls,string op,int count) {
        var p=ReadFrame(tls);
        if (p.Length==2 && p[0]=="ERROR" && (RemoteFileReason(p[1]) || p[1]=="remote-space" || p[1]=="cancelled"))
            throw new FileFailure(p[1]);
        Require(p.Length==count && p[0]==op,"Invalid transfer reply");
        return p;
    }
    // Re-read both prefixes through the original-file SHA. Exchange small block digests
    // while verifying so even a long resume keeps both peers' idle timers alive.
    string StreamEntry(Stream tls,FileStream file,BatchEntry e,long offset,bool sending,BatchTransfer x,long prior,Timer timer) {
        var buffer=new byte[65536];
        using (var hash=SHA256.Create())
        using (var block=SHA256.Create()) {
            long pos=0;
            while (pos<e.size) {
                x.Check();
                bool prefix=pos<offset;
                int n=(int)Math.Min(buffer.Length,(prefix ? offset : e.size)-pos);
                try { Fill(sending || prefix ? (Stream)file : tls,buffer,n,timer); }
                catch (IOException) { throw new FileFailure(sending ? "local-source-io" : prefix ? "remote-save-io" : "connection-lost"); }
                hash.TransformBlock(buffer,0,n,buffer,0);
                if (prefix) {
                    block.TransformBlock(buffer,0,n,buffer,0);
                    if (pos+n==offset || (pos+n)%(4*1024*1024)==0) {
                        block.TransformFinalBlock(buffer,0,0);
                        string digest=Hex(block.Hash);
                        if (sending) { Frame(tls,"PREFIX",digest); BatchReply(tls,"MATCH",1); }
                        else {
                            if (BatchReply(tls,"PREFIX",2)[1]!=digest) {
                                if (file.CanWrite) file.SetLength(0);
                                throw new FileFailure("remote-integrity");
                            }
                            Frame(tls,"MATCH");
                        }
                        block.Initialize();
                    }
                } else if (sending) { Pace(n,x); tls.Write(buffer,0,n); }
                else {
                    file.Write(buffer,0,n);
                    lock (reserveGate) reservations[x]-=n;
                }
                pos+=n;
                Idle(timer);
                x.Update(prefix ? "verifying" : sending ? "sending" : "receiving",prior+pos);
            }
            hash.TransformFinalBlock(buffer,0,0);
            return Hex(hash.Hash);
        }
    }
    // FILE3 retains the FILE2 publication journal, IDs and final whole-file SHA-256.
    // Keep the transport window bounded even for arbitrarily large sources.
    const int WindowBytes=4*1024*1024, PackBytes=1024*1024, PackEntries=128, SmallBytes=128*1024;
    readonly object paceGate=new object();
    long nextWrite, readRateAt;
    int rateLimit;
    void Pace(int count,BatchTransfer x) {
        long until;
        lock(paceGate) {
            long now=Stopwatch.GetTimestamp();
            if (now>=readRateAt) {
                readRateAt=now+Stopwatch.Frequency/2;
                try {
                    var settings=new FileInfo(Path.Combine(root,"airdrop-speed.txt"));
                    int rate=0;
                    if (settings.Exists && settings.Length<=16 && (settings.Attributes&FileAttributes.ReparsePoint)==0)
                        Int32.TryParse(File.ReadAllText(settings.FullName).Trim(),NumberStyles.None,CultureInfo.InvariantCulture,out rate);
                    rateLimit=Math.Min(1024,Math.Max(0,rate));
                } catch (IOException) {} catch (UnauthorizedAccessException) {}
            }
            if(rateLimit==0) return;
            until=nextWrite=Math.Max(now,nextWrite)+(long)count*Stopwatch.Frequency/(rateLimit*1048576L);
        }
        for(;;) {
            if(x!=null) x.Check();
            long delay=(until-Stopwatch.GetTimestamp())*1000/Stopwatch.Frequency;
            if(delay<=0) return;
            Thread.Sleep((int)Math.Min(25,delay));
        }
    }
    static string Number(long value) { return value.ToString(CultureInfo.InvariantCulture); }
    static int ParseLength(string s,int max) {
        int n;
        Require(Int32.TryParse(s,NumberStyles.None,CultureInfo.InvariantCulture,out n) && n>=0 && n<=max,"Invalid transfer block");
        return n;
    }
    static bool TextFile(string path) {
        return Regex.IsMatch(path,@"\.(?:txt|csv|log|jsonl?|xml|svg|html?|css|js|ts|sql|ini|md|ya?ml|cs|cpp|c|h|ps1|py)$",RegexOptions.IgnoreCase|RegexOptions.CultureInvariant);
    }
    static byte[] TryDeflate(byte[] src,int size,bool text) {
        if(!text || size<1024) return null;
        using(var compact=new MemoryStream()) {
            using(var deflate=new System.IO.Compression.DeflateStream(compact,System.IO.Compression.CompressionLevel.Fastest,true)) {
                deflate.Write(src,0,size);
            }
            if(compact.Length>size-size/8) return null;
            return compact.ToArray();
        }
    }
    void WritePayload(Stream tls,byte[] data,int size,bool text,BatchTransfer x,Timer timer,long prior) {
        var zipped=TryDeflate(data,size,text);
        var buffer=zipped ?? data;
        int length=zipped==null ? size : zipped.Length;
        Frame(tls,zipped==null ? "RAW" : "DEFLATE",Number(length));
        for(int pos=0;pos<length;) {
            x.Check();
            int n=Math.Min(65536,length-pos);
            Pace(n,x);
            tls.Write(buffer,pos,n);
            pos+=n;
            Idle(timer);
            x.Update("sending",prior+((long)pos*size)/length);
        }
    }
    void ReadPayload(Stream tls,byte[] buffer,int size,BatchTransfer x,Timer timer,long prior) {
        var p=ReadFrame(tls);
        Require(p.Length==2 && (p[0]=="RAW" || p[0]=="DEFLATE"),"Invalid payload");
        int length=ParseLength(p[1],size);
        bool zipped=p[0]=="DEFLATE";
        Require(zipped ? length>0 && length<size : length==size,"Wrong transfer size");
        var target=zipped ? new byte[length] : buffer;
        for(int pos=0;pos<length;) {
            x.Check();
            int n=tls.Read(target,pos,Math.Min(65536,length-pos));
            if(n<=0) throw new FileFailure("connection-lost");
            pos+=n;
            Idle(timer);
            x.Update("receiving",prior+((long)pos*size)/length);
        }
        if(zipped) using(var bytes=new MemoryStream(target,false))
        using(var inflate=new System.IO.Compression.DeflateStream(bytes,System.IO.Compression.CompressionMode.Decompress)) {
            Fill(inflate,buffer,size,timer);
            Require(inflate.ReadByte()==-1,"Expansion exceeds manifest");
        }
    }
    // Group consecutive small files without a ZIP or an intermediate file.
    // A read-only replay after a rename must match both the file and its journal.
    int PackEnd(BatchEntry[] entries,int start,out int bytes,out bool text) {
        int end=start;
        bytes=0;
        text=true;
        while(end<entries.Length && end-start<PackEntries) {
            var e=entries[end];
            if(e.size>SmallBytes || bytes+e.size>PackBytes) break;
            if(!e.directory && e.size>0) text &= TextFile(e.name);
            bytes+=(int)e.size;
            end++;
        }
        return end;
    }
    static bool ReadSavedPack(BatchTransfer x,int start,int end,string[] paths,byte[] buffer,Timer timer) {
        int pos=0;
        using(var locked=new ParentLock())
        for(int i=start;i<end;i++) {
            var entry=x.Entries[i];
            if(entry.directory) continue;
            x.Check();
            if(!File.Exists(paths[i])) return false;
            using(var file=OpenPlain(paths[i],false,false,true,true,locked)) {
                if(file.Length!=entry.size) return false;
                for(int left=(int)entry.size;left>0;) {
                    int n=file.Read(buffer,pos,left);
                    if(n==0) return false;
                    pos+=n;
                    left-=n;
                }
                Idle(timer);
            }
        }
        return true;
    }
    void PackedFiles(Stream tls,Timer timer,BatchTransfer x,int start,int end,int size,bool text,
                     long prior,byte[] buffer,string[] paths,string[] hashes,string[] published,bool last) {
        bool sending=paths==null;
        int cursor=0;
        if(sending) {
            using(var locked=new ParentLock())
            for(int i=start;i<end;i++) {
                var e=x.Entries[i];
                if(e.directory) continue;
                x.Check();
                using(var file=OpenSource(e,locked)) {
                    int n=(int)e.size;
                    for(int read=0;read<n;) {
                        int got=file.Read(buffer,cursor+read,n-read);
                        if(got==0) throw new FileFailure("source-changed");
                        read+=got;
                    }
                    cursor+=n;
                }
            }
            string digest;
            using(var sha=SHA256.Create()) digest=Hex(sha.ComputeHash(buffer,0,size));
            bool skip=false;
            if(x.Replay) {
                Frame(tls,"CHECK",digest);
                var reply=BatchReply(tls,"SAVED",2);
                Require(reply[1]=="0" || reply[1]=="1","Invalid pack receipt");
                skip=reply[1]=="1";
            }
            if(!skip) WritePayload(tls,buffer,size,text,x,timer,prior);
            if(last) lock(gate) { x.Check(true); x.Committing=true; }
            Frame(tls,"PACK",Number(end),digest);
            BatchReply(tls,"STORED",1);
        } else {
            bool skip=false;
            if(x.Replay) {
                string expected=BatchReply(tls,"CHECK",2)[1];
                using(var sha=SHA256.Create()) skip=ReadSavedPack(x,start,end,paths,buffer,timer) && Hex(sha.ComputeHash(buffer,0,size))==expected;
                if(published!=null && !skip) throw new FileFailure("remote-integrity");
                Frame(tls,"SAVED",skip ? "1" : "0");
            }
            if(!skip) ReadPayload(tls,buffer,size,x,timer,prior);
            var p=BatchReply(tls,"PACK",3);
            using(var sha=SHA256.Create()) {
                if(p[1]!=Number(end) || p[2]!=Hex(sha.ComputeHash(buffer,0,size))) throw new FileFailure("remote-integrity");
                using(var locked=new ParentLock())
                for(int i=start;i<end;i++) {
                    var e=x.Entries[i];
                    if(e.directory) continue;
                    x.Check();
                    int n=(int)e.size;
                    string digest=Hex(sha.ComputeHash(buffer,cursor,n));
                    if(published!=null && (!skip || published[i]!=digest)) throw new FileFailure("remote-integrity");
                    if(!skip) using(var file=OpenPlain(paths[i],true,true,true,false,locked)) {
                        if(file.Length>n) throw new FileFailure("remote-integrity");
                        long delta=n-file.Length;
                        file.Write(buffer,cursor,n);
                        lock(reserveGate) reservations[x]-=delta;
                    }
                    hashes[i]=digest;
                    cursor+=n;
                    Idle(timer);
                }
            }
            Frame(tls,"STORED");
        }
        Idle(timer);
        x.Update(sending ? "sending" : "receiving",prior+size);
    }
    // A bounded hot checkpoint stores only hash state, never user bytes or paths.
    // On restart, identity change or eviction both sides rebuild from disk.
    sealed class HotPrefix : IDisposable {
        internal readonly SHA256 Rolling=SHA256.Create();
        internal readonly List<string> Blocks=new List<string>();
        public void Dispose() { Rolling.Dispose(); }
    }
    readonly Dictionary<string,HotPrefix> hot=new Dictionary<string,HotPrefix>();
    HotPrefix TakePrefix(string key,long retained) {
        lock(gate) {
            HotPrefix value;
            if(key!=null && hot.TryGetValue(key,out value)) {
                hot.Remove(key);
                if((long)value.Blocks.Count*WindowBytes<=retained) return value;
                value.Dispose();
            }
            return new HotPrefix();
        }
    }
    void SavePrefix(string key,HotPrefix value) {
        lock(gate) {
            if(key==null || stopped || value.Blocks.Count==0 || hot.ContainsKey(key)) { value.Dispose(); return; }
            if(hot.Count>=8) {
                string first=hot.Keys.First();
                hot[first].Dispose();
                hot.Remove(first);
            }
            hot.Add(key,value);
        }
    }
    string StreamWindows(Stream tls,Timer timer,BatchTransfer x,BatchEntry entry,long prior,long retained,
                         FileStream file,bool sending,byte[] window) {
        // Small standalone binaries need no checkpoint, second hash or extra round trip.
        if(entry.size<=WindowBytes && retained==0 && !TextFile(entry.name))
            return StreamEntry(tls,file,entry,0,sending,x,prior,timer);
        string key=null;
        FileIdentity info;
        if(sending && GetFileInformationByHandle(file.SafeFileHandle,out info))
            key=String.Join("|",x.Id,x.Recipient,Number(info.Volume),Number(info.IndexHigh),Number(info.IndexLow),
                            Number(entry.size),Number(entry.mtime),B64(entry.name));
        var state=TakePrefix(key,retained);
        bool cacheable=key!=null;
        try {
            using(var sha=SHA256.Create()) {
                int cached=state.Blocks.Count;
                bool text=TextFile(entry.name);
                for(long pos=0;pos<entry.size;) {
                    x.Check();
                    int n=(int)Math.Min(WindowBytes,entry.size-pos);
                    int local=(int)Math.Min(n,Math.Max(0L,retained-pos));
                    bool reused=pos<(long)cached*WindowBytes;
                    string digest=null;
                    if(sending) {
                        if(reused) digest=state.Blocks[(int)(pos/WindowBytes)];
                        else {
                            file.Position=pos;
                            Fill(file,window,n,timer);
                            digest=Hex(sha.ComputeHash(window,0,n));
                        }
                        int skip=0;
                        if(local>0) {
                            x.Update("verifying",prior+pos);
                            Frame(tls,"PREFIX",local==n ? digest : Hex(sha.ComputeHash(window,0,local)));
                            var decision=BatchReply(tls,"HAVE",2);
                            Require(decision[1]=="0" || decision[1]==Number(local),"Invalid checkpoint");
                            if(decision[1]!="0") skip=local;
                        }
                        if(skip<n) {
                            if(reused) {
                                file.Position=pos;
                                Fill(file,window,n,timer);
                                if(digest!=Hex(sha.ComputeHash(window,0,n))) {
                                    cacheable=false;
                                    throw new FileFailure("source-changed");
                                }
                            }
                            // A partly retained block must keep its prefix for the whole-file SHA.
                            if(skip==0) WritePayload(tls,window,n,text,x,timer,prior+pos);
                            else {
                                var tail=new byte[n-skip];
                                Buffer.BlockCopy(window,skip,tail,0,tail.Length);
                                WritePayload(tls,tail,tail.Length,text,x,timer,prior+pos+skip);
                            }
                        }
                        if(BatchReply(tls,"BLOCK",2)[1]!=digest) throw new FileFailure("remote-integrity");
                    } else {
                        int skip=0;
                        if(local>0) {
                            x.Update("verifying",prior+pos);
                            file.Position=pos;
                            Fill(file,window,local,timer);
                            if(BatchReply(tls,"PREFIX",2)[1]==Hex(sha.ComputeHash(window,0,local))) skip=local;
                            if(!file.CanWrite && skip!=n) throw new FileFailure("remote-integrity");
                            Frame(tls,"HAVE",Number(skip));
                        }
                        if(skip<n) {
                            if(!file.CanWrite) throw new FileFailure("remote-integrity");
                            if(skip==0) ReadPayload(tls,window,n,x,timer,prior+pos);
                            else {
                                var tail=new byte[n-skip];
                                ReadPayload(tls,tail,tail.Length,x,timer,prior+pos+skip);
                                Buffer.BlockCopy(tail,0,window,skip,tail.Length);
                            }
                            file.Position=pos+skip;
                            file.Write(window,skip,n-skip);
                            lock(reserveGate) reservations[x]-=n-local;
                        }
                        digest=Hex(sha.ComputeHash(window,0,n));
                        Frame(tls,"BLOCK",digest);
                    }
                    if(!reused) {
                        if(n!=WindowBytes || state.Blocks.Count>=32768) cacheable=false;
                        state.Rolling.TransformBlock(window,0,n,window,0);
                        if(cacheable) state.Blocks.Add(digest);
                    }
                    Idle(timer);
                    pos+=n;
                    x.Update(sending ? "sending" : "receiving",prior+pos);
                }
                cacheable=false;
                state.Rolling.TransformFinalBlock(window,0,0);
                return Hex(state.Rolling.Hash);
            }
        } finally {
            if(cacheable) SavePrefix(key,state);
            else state.Dispose();
        }
    }
    void ModernEntries(Stream tls,Timer timer,BatchTransfer x,string[] paths,string[] hashes,string[] published) {
        bool sender=paths==null;
        int last=Array.FindLastIndex(x.Entries,e=>!e.directory);
        int cap=(int)Math.Min(WindowBytes,x.Total);
        byte[] window=null;
        long prior=0;
        for(int i=0;i<=last;) {
            var entry=x.Entries[i];
            if(entry.directory) { i++; continue; }
            if(entry.size<=SmallBytes) {
                int size;
                bool text;
                int end=PackEnd(x.Entries,i,out size,out text);
                if(window==null) window=new byte[Math.Min(PackBytes,cap)];
                PackedFiles(tls,timer,x,i,end,size,text,prior,window,paths,hashes,published,end>last);
                prior+=size;
                i=end;
                continue;
            }
            if(sender) {
                long offset;
                var reply=BatchReply(tls,"OFFSET",2);
                Require(long.TryParse(reply[1],NumberStyles.None,CultureInfo.InvariantCulture,out offset) && offset<=entry.size,"Invalid offset");
                using(var file=OpenSource(entry)) {
                    if((window==null || window.Length<cap) && (offset>0 || entry.size>WindowBytes || TextFile(entry.name)))
                        window=new byte[cap];
                    string sum=StreamWindows(tls,timer,x,entry,prior,offset,file,true,window);
                    if(i==last) lock(gate) { x.Check(true); x.Committing=true; }
                    Frame(tls,"SHA",sum);
                }
                BatchReply(tls,"STORED",1);
            } else {
                using(var file=OpenPlain(paths[i],published==null,published==null,true)) {
                    if(file.Length>entry.size) throw new FileFailure("remote-integrity");
                    Frame(tls,"OFFSET",Number(file.Length));
                    if((window==null || window.Length<cap) && (file.Length>0 || entry.size>WindowBytes || TextFile(entry.name)))
                        window=new byte[cap];
                    string sum=StreamWindows(tls,timer,x,entry,prior,file.Length,file,false,window);
                    if(BatchReply(tls,"SHA",2)[1]!=sum || (published!=null && sum!=published[i]))
                        throw new FileFailure("remote-integrity");
                    if(published==null) file.Flush(true);
                    hashes[i]=sum;
                }
                Frame(tls,"STORED");
            }
            Idle(timer);
            prior+=entry.size;
            i++;
        }
    }
    const int PageEntries=512, PageLimit=2*1024*1024;
    static void WriteManifest(Stream tls,Timer timer,byte[] data) {
        for(int offset=0;offset<data.Length;offset+=65536) {
            tls.Write(data,offset,Math.Min(65536,data.Length-offset));
            Idle(timer);
        }
    }
    static BatchEntry[] ReadManifest(Stream tls,Timer timer,int length) {
        Require(length>0,"Invalid manifest length");
        var data=new byte[length];
        Fill(tls,data,length,timer);
        return BatchJson().Deserialize<BatchEntry[]>(Utf8.GetString(data));
    }
    static string[] PublicationReply(Stream tls,Timer timer,BatchTransfer x) {
        int seen=0;
        for(;;) {
            var reply=ReadFrame(tls);
            if(!x.Modern || reply.Length!=2 || reply[0]!="PREPARING") return reply;
            int count=ParseLength(reply[1],x.Entries.Length);
            Require(count>seen,"Stalled preparation");
            seen=count;
            Idle(timer);
            x.Update("preparing",0);
        }
    }
    string SendBatch(SslStream tls,Timer timer,BatchTransfer x,string pin) {
        var wire=x.Entries.Select(e=>new BatchEntry {name=e.name,directory=e.directory,size=e.size,mtime=e.mtime}).ToArray();
        var lastFile=x.Entries.LastOrDefault(e=>!e.directory);
        if (lastFile==null) lock (gate) { x.Check(true); x.Committing=true; }
        Idle(timer);
        if(x.Modern) {
            Frame(tls,Version,"FILE3",id,x.Recipient,x.Id,B64(name),B64(x.Caption),Number(wire.Length));
            BatchReply(tls,"PAGES",1);
            int left=ManifestLimit;
            for(int start=0;start<wire.Length;start+=PageEntries) {
                x.Check();
                var page=new ArraySegment<BatchEntry>(wire,start,Math.Min(PageEntries,wire.Length-start));
                var data=Utf8.GetBytes(BatchJson().Serialize(page.ToArray()));
                Require(data.Length<=left && data.Length<=PageLimit,"Oversized manifest");
                left-=data.Length;
                Frame(tls,"PAGE",Number(data.Length));
                WriteManifest(tls,timer,data);
            }
        } else {
            var data=Utf8.GetBytes(BatchJson().Serialize(wire));
            if(data.Length>LegacyManifestLimit || wire.Length>LegacyBatchLimit) throw new FileFailure("legacy-manifest");
            Frame(tls,Version,"FILE2",id,x.Recipient,x.Id,B64(name),B64(x.Caption),Number(data.Length));
            WriteManifest(tls,timer,data);
        }
        var first=PublicationReply(tls,timer,x);
        if (first.Length==2 && first[0]=="ERROR") throw new FileFailure(AllowedReason(first[1]));
        if (!(first.Length==2 && first[0]=="ACK" && first[1]==x.Id)) {
            x.Replay=x.Modern && first.Length==1 && first[0]=="RESUME";
            Require(x.Replay || (first.Length==1 && first[0]=="READY"),"Invalid transfer response");
            long prior=0;
            if (x.Modern) ModernEntries(tls,timer,x,null,null,null);
            else foreach (var e in x.Entries.Where(e=>!e.directory)) {
                var reply=BatchReply(tls,"OFFSET",2);
                long offset;
                Require(long.TryParse(reply[1],NumberStyles.None,CultureInfo.InvariantCulture,out offset) && offset<=e.size,"Invalid resume offset");
                using (var f=OpenSource(e)) {
                    string digest=StreamEntry(tls,f,e,offset,true,x,prior,timer);
                    if (e==lastFile) lock (gate) { x.Check(true); x.Committing=true; }
                    Frame(tls,"SHA",digest);
                }
                BatchReply(tls,"STORED",1);
                Idle(timer);
                prior+=e.size;
            }
            x.Update("saving",x.Total);
            Require(BatchReply(tls,"ACK",2)[1]==x.Id,"Invalid transfer receipt");
        }
        lock (gate) AssertBinding(x.Recipient,pin);
        x.Update("receipt",x.Total);
        return x.Id;
    }
    static string AllowedReason(string reason) {
        return RemoteFileReason(reason) || reason=="remote-space" || reason=="cancelled" ? reason : "remote-rejected";
    }
    public sealed class BatchRoot {
        public string name,path,sha256;
        public bool directory;
        public long size;
    }
    public sealed class BatchReceipt {
        public string id,sender_id,sender_name,sender_fingerprint,text,manifest_sha256;
        public BatchRoot attachment;
        public BatchRoot[] attachments;
    }
    public sealed class BatchJournal {
        public string manifest,destination;
        public string[] hashes;
    }
    static T ReadBatchRecord<T>(string path) where T:class {
        try {
            Ordinary(path);
            using (var f=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read|FileShare.Delete)) {
                Require(f.Length>0 && f.Length<=ManifestLimit,"Invalid batch record");
                return BatchJson().Deserialize<T>(Utf8.GetString(Exact(f,(int)f.Length)).TrimStart('\uFEFF'));
            }
        } catch (FileNotFoundException) { return null; }
    }
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern bool GetDiskFreeSpaceEx(string folder,out ulong available,out ulong total,out ulong free);
    readonly object stageGate=new object();
    readonly object reserveGate=new object();
    readonly Dictionary<object,long> reservations=new Dictionary<object,long>();
    const ulong SpaceHeadroom=64UL*1024*1024;
    void ReserveSpace(object transfer,string folder,long remaining) {
        lock (reserveGate) {
            ulong available,capacity,free;
            if (!GetDiskFreeSpaceEx(folder,out available,out capacity,out free)) throw new IOException("Cannot check free space");
            foreach (long held in reservations.Values) available-=(ulong)Math.Min((decimal)available,(decimal)held);
            if (available<SpaceHeadroom || (ulong)remaining>available-SpaceHeadroom) throw new FileFailure("remote-space");
            reservations.Add(transfer,remaining);
        }
    }
    static string EntryPath(string folder,string name) { return Path.Combine(folder,name.Replace('/','\\')); }
    static string OfficeFolder(string downloads) {
        return Path.Combine(downloads,"\u041e\u0444\u0456\u0441\u043d\u0438\u0439 \u0447\u0430\u0442");
    }
    static void EnsureFolder(string path) {
        if (!Directory.Exists(path)) {
            EnsureFolder(Path.GetDirectoryName(path));
            Directory.CreateDirectory(path);
        }
        Ordinary(path);
    }
    static string[] RootNames(BatchEntry[] entries) {
        return entries.Select(e=>e.name.Split('/')[0]).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
    }
    static string Candidate(string leaf,int suffix,bool directory) {
        if (suffix==0) return leaf;
        string ending=" ("+suffix.ToString(CultureInfo.InvariantCulture)+")";
        return directory ? leaf+ending : Path.GetFileNameWithoutExtension(leaf)+ending+Path.GetExtension(leaf);
    }
    // Downloads is user-owned. Keep a bounded, independently verified local
    // copy for the history, without ever failing a transfer on a cache miss.
    static readonly object mediaGate=new object();
    const long MediaBudget=256L*1024*1024;
    // Never wait for mediaGate on the receive path. Keep only descriptors in
    // memory. History can still verify the published file and backfill on demand.
    const int MediaQueueLimit=64;
    static readonly Queue<Tuple<string,BatchRoot>> mediaQueue=new Queue<Tuple<string,BatchRoot>>();
    static bool mediaWorker;
    static bool IsCacheableMedia(string name,long size) {
        return size>0 && size<=16L*1024*1024 &&
            Regex.IsMatch(Path.GetExtension(name).ToLowerInvariant(),@"\A\.(gif|png|jpe?g|bmp|tiff?)\z");
    }
    static void QueueReceivedMedia(string mailbox,BatchRoot[] items) {
        try {
            foreach (var item in items) {
                if (item.directory || !IsCacheableMedia(item.name,item.size)) continue;
                lock (mediaQueue) {
                    if (mediaQueue.Count>=MediaQueueLimit) return;
                    if (!mediaWorker) {
                        if (!ThreadPool.QueueUserWorkItem(DrainReceivedMedia)) return;
                        mediaWorker=true;
                    }
                    mediaQueue.Enqueue(Tuple.Create(mailbox,item));
                }
            }
        } catch (Exception) { } // Scheduling cannot change a durable receipt.
    }
    static void DrainReceivedMedia(object unused) {
        while (true) {
            Tuple<string,BatchRoot> work;
            lock (mediaQueue) {
                if (mediaQueue.Count==0) { mediaWorker=false; return; }
                work=mediaQueue.Dequeue();
            }
            var item=work.Item2;
            try { CacheReceivedMedia(work.Item1,item.path,item.name,item.size,item.sha256); }
            catch (Exception) { } // A failed preview must not stop later jobs.
        }
    }
    public static void CacheReceivedMedia(string mailbox,string path,string name,long size,string digest) {
        if(String.IsNullOrEmpty(name) || String.IsNullOrEmpty(digest) ||
            !Regex.IsMatch(digest,@"\A[0-9a-f]{64}\z")) return;
        try {
            if(!IsCacheableMedia(name,size)) return;
            string ext=Path.GetExtension(name).ToLowerInvariant();
            string dir=Path.Combine(mailbox,"received-media");
            string target=Path.Combine(dir,digest+ext);
            lock(mediaGate) {
                EnsureFolder(dir);
                WithDirectory(dir,()=>{
                    if(File.Exists(target)) {
                        using(var existing=OpenPlain(target,false,false,false,true))
                        using(var sha=SHA256.Create())
                            if(existing.Length==size && Hex(sha.ComputeHash(existing))==digest) return;
                    }
                    ulong available,total,free;
                    if(!GetDiskFreeSpaceEx(dir,out available,out total,out free) || available<(ulong)size+SpaceHeadroom) return;
                    string tmp=Path.Combine(dir,Guid.NewGuid().ToString("N")+".tmp");
                    using(var src=OpenPlain(path,false,false,false,true)) {
                        if(src.Length!=size) return;
                        var dest=new FileStream(tmp,FileMode.CreateNew,FileAccess.ReadWrite,FileShare.None);
                        try {
                            using(dest)
                            using(var sha=SHA256.Create()) {
                                src.CopyTo(dest);
                                dest.Position=0;
                                if(dest.Length!=size || Hex(sha.ComputeHash(dest))!=digest) return;
                            }
                            if(File.Exists(target)) File.Replace(tmp,target,null);
                            else File.Move(tmp,target);
                        } finally { File.Delete(tmp); }
                    }
                    long bytes=0;
                    int count=0;
                    foreach(var file in new DirectoryInfo(dir).EnumerateFiles().OrderByDescending(f=>f.LastWriteTimeUtc)) {
                        if(!Regex.IsMatch(file.Name,@"\A[0-9a-f]{64}\.(gif|png|jpe?g|bmp|tiff?)\z")) continue;
                        bytes+=file.Length;
                        if(++count>1024 || bytes>MediaBudget) {
                            try { file.Delete(); } catch(IOException) {} catch(UnauthorizedAccessException) {}
                        }
                    }
                });
            }
        } catch(IOException) {} catch(UnauthorizedAccessException) {} catch(InvalidDataException) {}
          catch(ArgumentException) {} catch(NotSupportedException) {} catch(System.Security.SecurityException) {}
    }
    static BatchReceipt MakeReceipt(BatchTransfer x,string senderName,string pin,string manifest,string destination,
                                   string[] roots,string[] hashes) {
        var descriptors=new Dictionary<string,BatchRoot>(StringComparer.OrdinalIgnoreCase);
        foreach (string n in roots) descriptors.Add(n,new BatchRoot {name=n,directory=true,
            path=roots.Length==1 ? destination : Path.Combine(destination,n)});
        for (int i=0;i<x.Entries.Length;i++) {
            var e=x.Entries[i];
            var r=descriptors[e.name.Split('/')[0]];
            r.size+=e.size;
            if (r.name==e.name) { r.directory=e.directory; r.sha256=hashes[i]; }
        }
        var items=roots.Select(n=>descriptors[n]).ToArray();
        return new BatchReceipt {id=x.Id,sender_id=x.Sender,sender_name=senderName,sender_fingerprint=pin,
            text=x.Caption,manifest_sha256=manifest,attachment=items[0],attachments=items};
    }
    void ReceiveBatch(TcpClient client,SslStream tls,string[] p,Timer timer) {
        Require(p.Length==8,"Invalid batch offer");
        CheckUuid(p[4]);
        var x=new BatchTransfer {Sender=p[2],Recipient=id,Id=p[4],Caption=Decode(p[6]),Direction="incoming",Client=client};
        x.Modern=p[1]=="FILE3";
        if (x.Caption!="") CheckMessage(x.Id,x.Caption);
        string pin=Fingerprint(tls.RemoteCertificate),senderName=Decode(p[5]);
        lock (gate) Require(AssertBinding(x.Sender,pin)==senderName,"Sender name mismatch");
        bool acquired=false;
        try {
            lock (gate) {
                if (reclaiming.Contains(x.Id) || receivingFiles.Count>=2 || !receivingFiles.Add(x.Id)) throw new FileFailure("remote-busy");
                batches.Add(x); acquired=true;
            }
            Idle(timer);
            if(x.Modern) {
                if(File.Exists(Path.Combine(root,"airdrop-dnd"))) throw new FileFailure("remote-dnd");
                int count=ParseLength(p[7],BatchLimit);
                Require(count>0,"Empty manifest");
                x.Entries=new BatchEntry[count];
                Frame(tls,"PAGES");
                int left=ManifestLimit;
                for(int start=0;start<count;start+=PageEntries) {
                    int length=ParseLength(BatchReply(tls,"PAGE",2)[1],Math.Min(left,PageLimit));
                    var items=ReadManifest(tls,timer,length);
                    Require(items!=null && items.Length==Math.Min(PageEntries,count-start),"Wrong manifest page");
                    Array.Copy(items,0,x.Entries,start,items.Length);
                    left-=length;
                }
            } else {
                x.Entries=ReadManifest(tls,timer,ParseLength(p[7],LegacyManifestLimit));
                if(File.Exists(Path.Combine(root,"airdrop-dnd"))) throw new FileFailure("remote-busy");
                Require(x.Entries!=null && x.Entries.Length<=LegacyBatchLimit,"Oversized legacy batch");
            }
            x.Total=ValidateEntries(x.Entries,false);
            string identity=Digest(Utf8.GetBytes(String.Join("|",pin,x.Sender,x.Id,B64(x.Caption),ManifestDigest(x.Entries))));
            StoreBatch(tls,timer,x,senderName,pin,identity);
        } catch (Exception ex) {
            string reason=x.Cancelled ? "cancelled" : ex is FileFailure ? ((FileFailure)ex).Reason :
                ex is InvalidDataException || ex is ArgumentException || ex is OverflowException ? "remote-rejected" : SaveFailure(ex);
            LastReceiveError=reason;
            Frame(tls,"ERROR",AllowedReason(reason));
        } finally {
            if (acquired) lock (gate) { receivingFiles.Remove(x.Id); batches.Remove(x); lock (reserveGate) reservations.Remove(x); }
        }
    }
    static void ValidatePublication(BatchJournal journal,string folder,string leaf,bool directory,int count) {
        Require(journal.destination!=null &&
            String.Equals(Path.GetDirectoryName(journal.destination),folder,StringComparison.OrdinalIgnoreCase) &&
            Enumerable.Range(0,1000).Any(i=>Path.GetFileName(journal.destination)==Candidate(leaf,i,directory)) &&
            journal.hashes!=null && journal.hashes.Length==count,"Invalid publication journal");
        Ordinary(journal.destination);
    }
    void StoreBatch(SslStream tls,Timer timer,BatchTransfer x,string senderName,string pin,string identity) {
        string folder=OfficeFolder(DownloadsDirectory(downloadsOverride));
        EnsureFolder(folder);
        string stage=Path.Combine(folder,".lf-"+x.Id);
        string journalPath=Path.Combine(stage,"state.json"), data=Path.Combine(stage,"data");
        var delivered=ReadBatchRecord<BatchReceipt>(FileInbox(x.Id)) ??
            ReadBatchRecord<BatchReceipt>(Path.Combine(root,"seen",x.Id+".json"));
        if (delivered!=null) {
            if (delivered.manifest_sha256!=identity) throw new FileFailure("remote-conflict");
            Frame(tls,"ACK",x.Id);
            return;
        }
        FileInboxSpace();
        var roots=RootNames(x.Entries);
        string staged=roots.Length==1 ? Path.Combine(data,roots[0]) : data;
        bool directory=roots.Length>1 || !x.Entries.Any(e=>e.name==roots[0] && !e.directory);
        string leaf=roots.Length==1 ? roots[0] : "Transfer "+x.Id;
        string leasePath=LeasePath(x.Id), published=Path.Combine(root,"file2-"+x.Id+".published");
        Func<BatchJournal> readPublication=()=>{
            var saved=ReadBatchRecord<BatchJournal>(published);
            if (saved==null) return null;
            if (saved.manifest!=identity) throw new FileFailure("remote-conflict");
            ValidatePublication(saved,folder,leaf,directory,x.Entries.Length);
            return saved;
        };
        BatchJournal journal=null;
        string stageId=null;
        bool reserved=false;
        lock (stageGate) WithDirectory(folder,()=>{
            bool fresh=!Directory.Exists(stage);
            var lease=ReadBatchRecord<StageLease>(leasePath);
            if (fresh) {
                if (lease!=null) throw new FileFailure("remote-conflict");
                if (Directory.EnumerateFiles(root,"file2-*.lease").Take(32).Count()>=32) throw new FileFailure("remote-busy");
                journal=readPublication();
                // Reject before consuming a lease or creating a stage. A published
                // transfer needs only metadata space, a resume only its missing bytes.
                ReserveSpace(x,folder,journal==null ? x.Total : 0L);
                reserved=true;
                lease=new StageLease {folder=folder,names=x.Entries.Select(e=>e.name).ToArray(),manifest=identity};
                if (!CreateDirectory(stage,IntPtr.Zero)) {
                    int error=Marshal.GetLastWin32Error();
                    throw new FileFailure(error==39 || error==112 ? "remote-space" : "remote-conflict");
                }
            }
            bool leased=false;
            try {
                using (HoldDirectory(stage)) {
                    stageId=StageId(stage);
                    if (String.IsNullOrEmpty(stageId)) throw new FileFailure("remote-conflict");
                    if (fresh) {
                        lease.stageId=stageId;
                        CreateRecord(leasePath,lease);
                        leased=true;
                    } else {
                        if (lease==null || lease.folder!=folder || lease.names==null ||
                            !lease.names.SequenceEqual(x.Entries.Select(e=>e.name)) ||
                            (lease.stageId!=null && lease.stageId!=stageId) ||
                            (lease.manifest!=null && (lease.manifest!=identity || lease.stageId==null)))
                            throw new FileFailure("remote-conflict");
                        journal=ReadBatchRecord<BatchJournal>(journalPath);
                        if (journal!=null) {
                            if (journal.manifest!=identity) throw new FileFailure("remote-conflict");
                            return;
                        }
                        // An interrupted initialization may only adopt its own
                        // empty directory, never an unbound legacy lease.
                        if (lease.manifest!=identity || lease.stageId!=stageId) throw new FileFailure("remote-conflict");
                        journal=readPublication();
                    }
                    if (Directory.EnumerateFileSystemEntries(stage).Any()) throw new FileFailure("remote-conflict");
                    if (journal==null) journal=new BatchJournal {manifest=identity};
                    lock (gate) Require(AssertBinding(x.Sender,pin)==senderName,"Sender binding changed");
                    File.SetAttributes(stage,File.GetAttributes(stage)|FileAttributes.Hidden);
                    CreateRecord(journalPath,journal);
                }
            } catch {
                // A full disk can also interrupt the metadata writes. Never
                // discard a retry, a different directory or any existing bytes.
                if (fresh && stageId!=null) {
                    try {
                        if (DeleteEmptyStage(stage,stageId) && leased) File.Delete(leasePath);
                    } catch (IOException) { } catch (UnauthorizedAccessException) { } catch (InvalidDataException) { }
                }
                throw;
            }
        });
        File.SetLastWriteTimeUtc(leasePath,DateTime.UtcNow);
        bool renamed=journal.destination!=null && !Directory.Exists(staged) && !File.Exists(staged);
        if (renamed) {
            ValidatePublication(journal,folder,leaf,directory,x.Entries.Length);
        } else EnsureFolder(data);
        var paths=new string[x.Entries.Length];
        var prepared=new HashSet<string>(StringComparer.Ordinal);
        var heartbeat=Stopwatch.StartNew();
        long remaining=x.Total;
        for (int i=0;i<x.Entries.Length;i++) {
            var e=x.Entries[i];
            if(x.Modern && heartbeat.ElapsedMilliseconds>=3000) {
                Frame(tls,"PREPARING",Number(i+1));
                Idle(timer);
                heartbeat.Restart();
            }
            string path=EntryPath(data,e.name);
            if (renamed) path=journal.destination+path.Substring(staged.Length);
            paths[i]=path;
            if (renamed) Ordinary(path);
            else {
                string parent=e.directory ? path : Path.GetDirectoryName(path);
                if(prepared.Add(parent)) EnsureFolder(parent);
            }
            if (!e.directory && File.Exists(path)) {
                Ordinary(path);
                long length=new FileInfo(path).Length;
                if (length>e.size || (renamed && length!=e.size)) throw new FileFailure("remote-integrity");
                remaining-=length;
            }
        }
        if (!reserved) ReserveSpace(x,folder,remaining);
        var hashes=new string[x.Entries.Length];
        x.Replay=x.Modern && (!reserved || renamed);
        Frame(tls,x.Replay ? "RESUME" : "READY");
        long prior=0;
        if (x.Modern) ModernEntries(tls,timer,x,paths,hashes,renamed ? journal.hashes : null);
        else for (int i=0;i<x.Entries.Length;i++) {
            var e=x.Entries[i];
            if (e.directory) continue;
            using (var f=OpenPlain(paths[i],!renamed,!renamed,true)) {
                Ordinary(paths[i]);
                long offset=f.Length;
                Frame(tls,"OFFSET",offset.ToString(CultureInfo.InvariantCulture));
                string digest=StreamEntry(tls,f,e,offset,false,x,prior,timer);
                if (BatchReply(tls,"SHA",2)[1]!=digest || (renamed && digest!=journal.hashes[i])) {
                    if (!renamed) f.SetLength(0);
                    throw new FileFailure("remote-integrity");
                }
                if (!renamed) f.Flush(true);
                hashes[i]=digest;
            }
            Frame(tls,"STORED");
            Idle(timer);
            prior+=e.size;
        }
        x.Update("saving",x.Total);
        if (!renamed) CheckStagedTree(data,x.Entries);
        if (!renamed) {
            bool moved=false;
            for (int i=0;i<1000;i++) {
                string dest=Path.Combine(folder,Candidate(leaf,i,directory));
                if (File.Exists(dest) || Directory.Exists(dest)) continue;
                journal.destination=dest;
                journal.hashes=hashes;
                CreateRecord(journalPath,journal,true);
                try {
                    lock (gate) {
                        x.Check();
                        Require(AssertBinding(x.Sender,pin)==senderName,"Sender binding changed");
                        FileInboxSpace();
                        if (directory) Directory.Move(staged,dest); else File.Move(staged,dest);
                    }
                    moved=true; break;
                } catch (IOException) { if (!File.Exists(dest) && !Directory.Exists(dest)) throw; }
            }
            if (!moved) throw new FileFailure("remote-save-io");
        }
        var receipt=MakeReceipt(x,senderName,pin,identity,journal.destination,roots,hashes);
        lock (gate) {
            Require(AssertBinding(x.Sender,pin)==senderName,"Sender binding changed");
            FileInboxSpace();
            CreateRecord(FileInbox(x.Id),receipt);
        }
        // The inbox record is durable. Cleanup failure cannot undo delivery.
        // Keep the lease until last so SweepStages can finish after a file lock.
        try {
            WithDirectory(folder,()=>{
                using (HoldDirectory(stage)) {
                    if (stageId!=StageId(stage)) return;
                    File.Delete(journalPath);
                    if (Directory.Exists(data)) DeleteIfEmpty(data);
                }
                if (!DeleteEmptyStage(stage,stageId)) return;
                File.Delete(published);
                File.Delete(leasePath);
            });
        } catch (IOException) { }
          catch (UnauthorizedAccessException) { }
          catch (InvalidDataException) { }
        try { Frame(tls,"ACK",x.Id); }
        finally { QueueReceivedMedia(root,receipt.attachments); }
    }
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern bool CreateDirectory(string path,IntPtr security);
    const int ResumeHours=24;
    readonly HashSet<string> reclaiming=new HashSet<string>();
    Timer stageMaintenance;
    int sweeping;
    public sealed class StageLease { public string folder,manifest,stageId; public string[] names; }
    static string StageId(string path) {
        using (var handle=HoldDirectory(path)) return DirectoryIdentity(handle);
    }
    static string DirectoryIdentity(Microsoft.Win32.SafeHandles.SafeFileHandle handle) {
        FileIdentity info;
        if (!GetFileInformationByHandle(handle,out info) || (info.IndexHigh==0 && info.IndexLow==0)) return null;
        return String.Format(CultureInfo.InvariantCulture,"{0:X8}:{1:X8}{2:X8}",info.Volume,info.IndexHigh,info.IndexLow);
    }
    [DllImport("kernel32.dll",SetLastError=true)]
    static extern bool SetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle handle,
        int infoClass,ref byte value,uint size);
    static bool DeleteEmptyStage(string path,string expected) {
        // Delete by the same handle we verified, without a close/rename window.
        // FileDispositionInfo refuses nonempty directories.
        using (var handle=CreateFile(path,0x10000,3,IntPtr.Zero,3,0x02200000,IntPtr.Zero)) {
            if (handle.IsInvalid || String.IsNullOrEmpty(expected) || DirectoryIdentity(handle)!=expected) return false;
            byte remove=1;
            return SetFileInformationByHandle(handle,4,ref remove,1);
        }
    }
    string LeasePath(string uuid) { return Path.Combine(root,"file2-"+uuid+".lease"); }
    // Pin each ancestor without FILE_SHARE_DELETE before touching its children.
    // OPEN_REPARSE_POINT opens a junction itself, allowing rejection before descent.
    static Microsoft.Win32.SafeHandles.SafeFileHandle HoldDirectory(string path,bool source=false) {
        var handle=CreateFile(path,0,3,IntPtr.Zero,3,0x02200000,IntPtr.Zero);
        if (handle.IsInvalid) { handle.Dispose(); throw new IOException("Cannot lock transfer directory"); }
        try {
            FileIdentity info;
            Require(GetFileInformationByHandle(handle,out info) &&
                (info.Attributes&(uint)FileAttributes.Directory)!=0,"Unsafe transfer directory");
            if ((info.Attributes&(uint)FileAttributes.ReparsePoint)!=0) {
                Require(source,"Unsafe transfer directory");
                CheckCloud(handle,info.Attributes);
            }
            return handle;
        } catch { handle.Dispose(); throw; }
    }
    static void WithDirectory(string path,Action action,bool source=false) {
        string parent=Path.GetDirectoryName(path);
        Action run=()=>{ using (HoldDirectory(path,source)) action(); };
        if (parent==null) run(); else WithDirectory(parent,run,source);
    }
    static void CleanStageTree(string parent,ILookup<string,string> children,string key) {
        foreach (string leaf in children[key]) {
            string path=Path.Combine(parent,leaf);
            FileAttributes attrs;
            try { attrs=File.GetAttributes(path); } catch (FileNotFoundException) { continue; }
            if ((attrs&FileAttributes.ReparsePoint)!=0) continue;
            if ((attrs&FileAttributes.Directory)==0) {
                if (!children.Contains(key+"/"+leaf)) File.Delete(path);
                continue;
            }
            using (HoldDirectory(path)) CleanStageTree(path,children,key+"/"+leaf);
            DeleteIfEmpty(path);
        }
    }
    static void DeleteIfEmpty(string path) {
        bool empty;
        using (HoldDirectory(path)) empty=!Directory.EnumerateFileSystemEntries(path).Any();
        if (empty) Directory.Delete(path,false);
    }
    void SweepStages(object unused) {
        if (Interlocked.Exchange(ref sweeping,1)!=0) return;
        try {
            DateTime cutoff=DateTime.UtcNow.AddHours(-ResumeHours);
            foreach (string leasePath in Directory.EnumerateFiles(root,"file2-*.lease").Take(64)) {
                if (stopped) break;
                string stem=Path.GetFileNameWithoutExtension(leasePath);
                string uuid=stem.Substring(6);
                Guid parsed;
                if (!Guid.TryParseExact(uuid,"D",out parsed) || parsed.ToString()!=uuid) continue;
                lock (gate) {
                    if (receivingFiles.Contains(uuid) || !reclaiming.Add(uuid)) continue;
                }
                try {
                    if (File.GetLastWriteTimeUtc(leasePath)>cutoff) continue;
                    var lease=ReadBatchRecord<StageLease>(leasePath);
                    if (lease==null || lease.names==null || lease.names.Length==0 || lease.names.Length>BatchLimit ||
                        Path.GetFileName(lease.folder)!="\u041e\u0444\u0456\u0441\u043d\u0438\u0439 \u0447\u0430\u0442") continue;
                    string stage=Path.Combine(lease.folder,".lf-"+uuid);
                    var paths=new HashSet<string>(StringComparer.OrdinalIgnoreCase) {"data"};
                    foreach (string entry in lease.names) {
                        string key="data";
                        foreach (string leaf in entry.Split('/')) {
                            CheckLeaf(leaf);
                            key+="/"+leaf; paths.Add(key);
                        }
                    }
                    var children=paths.ToLookup(n=>n.Contains("/") ? "/"+n.Substring(0,n.LastIndexOf('/')) : "",
                        n=>n.Substring(n.LastIndexOf('/')+1),StringComparer.OrdinalIgnoreCase);
                    WithDirectory(lease.folder,()=>{
                        if (Directory.Exists(stage)) {
                            string stageId;
                            using (HoldDirectory(stage)) {
                                stageId=StageId(stage);
                                // Check before reading, preserving or deleting anything
                                // under Downloads. Legacy leases predate both fields.
                                if (String.IsNullOrEmpty(stageId) ||
                                    ((lease.stageId!=null || lease.manifest!=null) && lease.stageId!=stageId)) return;
                                string state=Path.Combine(stage,"state.json");
                                var pending=ReadBatchRecord<BatchJournal>(state);
                                if (lease.manifest!=null && pending!=null && pending.manifest!=lease.manifest) return;
                                if (pending!=null && pending.destination!=null) {
                                    // A committed rename may still need its receipt on replay.
                                    // Keep the small journal, and never touch published files.
                                    string single=lease.names[0].Split('/')[0];
                                    bool multi=lease.names.Any(n=>n.Split('/')[0]!=single);
                                    string staged=multi ? Path.Combine(stage,"data") : Path.Combine(stage,"data",single);
                                    if (!File.Exists(FileInbox(uuid)) && !File.Exists(Path.Combine(root,"seen",uuid+".json")) &&
                                        !File.Exists(staged) && !Directory.Exists(staged)) {
                                        string recovery=Path.Combine(root,"file2-"+uuid+".published");
                                        if (!File.Exists(recovery)) CreateRecord(recovery,pending);
                                    }
                                }
                                CleanStageTree(stage,children,"");
                                File.Delete(state);
                            }
                            // Unexpected children stay in Downloads. Release the stale
                            // slot just as for a skipped junction in a legacy stage.
                            DeleteEmptyStage(stage,stageId);
                        }
                        File.Delete(leasePath);
                    });
                } catch (InvalidDataException) { } catch (IOException) { } catch (UnauthorizedAccessException) { } catch (ArgumentException) { }
                finally { lock (gate) reclaiming.Remove(uuid); }
            }
        } catch (Exception) { } finally { Interlocked.Exchange(ref sweeping,0); }
    }
    [StructLayout(LayoutKind.Sequential)]
    struct FileIdentity {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Creation,Access,Write;
        public uint Volume,SizeHigh,SizeLow,Links,IndexHigh,IndexLow;
    }
    [DllImport("kernel32.dll",SetLastError=true)]
    static extern bool GetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle handle,out FileIdentity information);
    // Pin the same verified ancestry for a run of siblings. Release it before
    // switching directories and never cache a path beyond the open handles.
    sealed class ParentLock : IDisposable {
        readonly Stack<Microsoft.Win32.SafeHandles.SafeFileHandle> active=new Stack<Microsoft.Win32.SafeHandles.SafeFileHandle>();
        string current;
        bool source;
        void Acquire(string folder) {
            string parent=Path.GetDirectoryName(folder);
            if(parent!=null) Acquire(parent);
            active.Push(HoldDirectory(folder,source));
        }
        public void Enter(string folder,bool readSource) {
            if(current==folder && source==readSource) return;
            Dispose();
            source=readSource;
            Acquire(folder);
            current=folder;
        }
        public void Dispose() {
            current=null;
            while(active.Count!=0) active.Pop().Dispose();
        }
    }
    static FileStream OpenPlain(string path,bool create,bool writable,bool exclusive,bool singleLink=false,ParentLock parent=null,bool source=false) {
        Require(!source || !(create || writable || exclusive || singleLink),"Invalid source mode");
        FileStream file=null;
        Action open=()=>{
            // Opening the link itself is essential when a dangling link occupies
            // the name. File.Exists alone cannot distinguish it from an unused name.
            var h=CreateFile(path,writable ? 0xc0000000u : 0x80000000u,exclusive ? 0u : 1u,IntPtr.Zero,
                create ? 4u : 3u,0x00200000,IntPtr.Zero);
            try {
                if (h.IsInvalid) throw new IOException("Cannot open transfer file");
                FileIdentity info;
                Require(GetFileInformationByHandle(h,out info) && (info.Attributes&(uint)FileAttributes.Directory)==0 &&
                    (!(writable || singleLink) || info.Links==1),"Unsafe transfer file");
                if ((info.Attributes&(uint)FileAttributes.ReparsePoint)!=0) {
                    Require(source,"Unsafe transfer file");
                    CheckCloud(h,info.Attributes);
                    // Read through the sync provider only after pinning the original
                    // file. The data handle must still identify exactly that file.
                    var data=CreateFile(path,0x80000000u,1,IntPtr.Zero,3,0,IntPtr.Zero);
                    try {
                        FileIdentity actual;
                        Require(!data.IsInvalid && GetFileInformationByHandle(data,out actual) &&
                            (info.IndexHigh!=0 || info.IndexLow!=0) && actual.Volume==info.Volume &&
                            actual.IndexHigh==info.IndexHigh && actual.IndexLow==info.IndexLow,"Source identity changed");
                    } catch {data.Dispose();throw;}
                    h.Dispose(); h=data;
                }
                file=new FileStream(h,writable ? FileAccess.ReadWrite : FileAccess.Read,65536,false);
            } catch { h.Dispose(); throw; }
        };
        if(parent==null) WithDirectory(Path.GetDirectoryName(path),open,source);
        else { parent.Enter(Path.GetDirectoryName(path),source); open(); }
        return file;
    }
    static void CheckTree(string folder,string relative,Dictionary<string,bool> expected,ref int found) {
        using (HoldDirectory(folder)) {
            foreach (var item in new DirectoryInfo(folder).EnumerateFileSystemInfos()) {
                string key=relative=="" ? item.Name : relative+"/"+item.Name;
                bool directory;
                Require(expected.TryGetValue(key,out directory) && (item.Attributes&FileAttributes.ReparsePoint)==0 &&
                    directory==((item.Attributes&FileAttributes.Directory)!=0),"Unexpected staged content");
                found++;
                if (directory) CheckTree(item.FullName,key,expected,ref found);
            }
        }
    }
    static void CheckStagedTree(string data,BatchEntry[] entries) {
        var expected=new Dictionary<string,bool>(StringComparer.Ordinal);
        foreach (var e in entries) {
            expected[e.name]=e.directory;
            for (int i=e.name.IndexOf('/');i>=0;i=e.name.IndexOf('/',i+1)) expected[e.name.Substring(0,i)]=true;
        }
        int found=0;
        WithDirectory(Path.GetDirectoryName(data),()=>CheckTree(data,"",expected,ref found));
        Require(found==expected.Count,"Missing staged content");
    }
    public void Dispose() {
        lock (gate) {
            if (stopped) return;
            stopped = true;
            foreach(var item in hot.Values) item.Dispose();
            hot.Clear();
            if (stageMaintenance!=null) stageMaintenance.Dispose();
            foreach (var transfer in batches) transfer.Cancelled=true;
            foreach (var client in active) Close(client);
        }
        listener.Stop();
        udp.Close();
        foreach (Thread receiver in receivers) if (receiver != null && receiver.IsAlive) receiver.Join();
        if (typingWorker!=null && typingWorker.IsAlive) typingWorker.Join();
        if (readWorker!=null && readWorker.IsAlive) readWorker.Join();
        if (discovery != null && discovery.IsAlive) discovery.Join();
        foreach(var pending in statsSends) pending.GetAwaiter().GetResult();
        if (outboxWatcher!=null) outboxWatcher.Dispose();
        OutboxReady.Dispose();
        StatsReady.Dispose();
        if (reconnect != null) reconnect.GetAwaiter().GetResult();
        if (viewTask != null) viewTask.GetAwaiter().GetResult();
    }
}
}
'@ -ErrorAction Stop
}

function Test-ChatCertificateKey($Certificate) {
    if (!$Certificate.HasPrivateKey) { return $false }
    $key = $null
    try {
        $key = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
        if (!$key) { return $false }
        [void]$key.SignData([byte[]]@(0),[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        return $true
    } catch {
        $errorCode = $_.Exception.GetBaseException().HResult.ToString('X8')
        if ($errorCode -in '8009000D','80090014','80090016','8009200B') { return $false }
        throw
    } finally { if ($key) { $key.Dispose() } }
}

function Get-ChatPeerCertificate([string]$Client,[switch]$PreserveIdentity,[switch]$RecoveryIdentity,[switch]$AllowPrimaryRecovery) {
    if ($Client -cnotmatch '\A[0-9A-F]{8}\z') { throw 'Invalid peer client ID' }
    Import-Module (Join-Path $PSHOME 'Modules/Microsoft.PowerShell.Security/Microsoft.PowerShell.Security.psd1') -ErrorAction Stop
    $role = if ($RecoveryIdentity) { 'Recovery' } else { 'Peer' }
    $subject = "CN=Codex-LAN-$role-v1-$Client"
    $mutex = [Threading.Mutex]::new($false,"Local\CodexLanPeerCertificate-$Client")
    $held = $false
    $reserved = $null
    try {
        try { $held = $mutex.WaitOne(10000) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'Peer certificate initialization busy' }
        $found = @(Get-ChildItem Cert:\CurrentUser\My -ErrorAction Stop | Where-Object { $_.Subject -ceq $subject })
        if ($found.Count -gt 1) { throw 'Ambiguous local peer certificate' }
        if ($PreserveIdentity -or $RecoveryIdentity) {
            # Keep a second reference to the same Windows-managed, non-exportable key.
            $reserved = [Security.Cryptography.X509Certificates.X509Store]::new("CodexLan$role", 'CurrentUser')
            $reserved.Open('ReadWrite')
            $saved = @($reserved.Certificates | Where-Object Subject -CEQ $subject)
            if ($saved.Count -gt 1) { throw 'Ambiguous saved peer certificate' }
            if ($saved.Count) {
                if (Test-ChatCertificateKey $saved[0]) { return $saved[0] }
                if (!$AllowPrimaryRecovery -or $RecoveryIdentity) { throw 'Saved peer certificate has no private key' }
                $reserved.Remove($saved[0])
            }
        }
        if ($found.Count -and $AllowPrimaryRecovery -and !$RecoveryIdentity -and !(Test-ChatCertificateKey $found[0])) {
            $personal = [Security.Cryptography.X509Certificates.X509Store]::new('My','CurrentUser')
            try { $personal.Open('ReadWrite'); $personal.Remove($found[0]) } finally { $personal.Close() }
            $found = @()
        }
        if ($found.Count) { $certificate = $found[0] }
        else {
            Import-Module (Join-Path $PSHOME 'Modules/PKI/PKI.psd1') -ErrorAction Stop
            $certificate = New-SelfSignedCertificate -Subject $subject -CertStoreLocation Cert:\CurrentUser\My -Type Custom -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy NonExportable -KeyUsage DigitalSignature,KeyEncipherment -TextExtension '2.5.29.37={text}1.3.6.1.5.5.7.3.1,1.3.6.1.5.5.7.3.2' -NotAfter ([datetime]::Now.AddYears(3)) -ErrorAction Stop
        }
        if ($reserved) { $reserved.Add($certificate) }
        if ($RecoveryIdentity) {
            # Remove only the temporary store reference. The CNG private key is kept.
            $personal = [Security.Cryptography.X509Certificates.X509Store]::new('My','CurrentUser')
            try { $personal.Open('ReadWrite'); $personal.Remove($certificate) } finally { $personal.Close() }
        }
        return $certificate
    } finally {
        if ($reserved) { $reserved.Close() }
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Start-ChatPeerRuntime {
    param([string]$Root,[string]$Client,[string]$Name,[ipaddress]$BindAddress='0.0.0.0',
          [ipaddress]$DiscoveryAddress,[ValidateRange(1,65535)][int]$DiscoveryPort=4214,
          [ValidateRange(0,65535)][int]$TcpPort=4215,[string]$DownloadsDirectory,[switch]$DisableRecovery)
    Initialize-ChatPeerWire
    $recoveryCertificate = $null
    if (!$DisableRecovery) {
        try { $recoveryCertificate = Get-ChatPeerCertificate $Client -RecoveryIdentity }
        catch { Write-Warning "Chat recovery key unavailable: $($_.Exception.Message)" }
    }
    $certificate = Get-ChatPeerCertificate $Client -PreserveIdentity -AllowPrimaryRecovery:($null -ne $recoveryCertificate)
    $adapterIds = @()
    if (-not $DiscoveryAddress) {
        Import-Module (Join-Path $PSHOME 'Modules/NetAdapter/NetAdapter.psd1') -ErrorAction Stop
        $adapterIds = @(Get-NetAdapter -Physical -ErrorAction Stop | ForEach-Object { [string]$_.InterfaceGuid })
    }
    try {
        [CodexLan.PeerWireV1]::new($Root,$Client,$Name,$certificate,$BindAddress,$DiscoveryAddress,$DiscoveryPort,$TcpPort,[string[]]$adapterIds,$DownloadsDirectory,$recoveryCertificate)
    } finally { if ($recoveryCertificate) { $recoveryCertificate.Dispose() } }
}
function Stop-ChatPeerRuntime($Runtime) { if ($Runtime) { $Runtime.Dispose() } }
function Set-ChatPeerTrust($Runtime,$PeerId,$Name,$Pin) { $Runtime.Trust($PeerId,$Name,$Pin) }
function Remove-ChatPeerTrust($Runtime,$PeerId) { $Runtime.Remove($PeerId) }
function Get-ChatPeerRoster($Runtime) { $Runtime.Roster() }
function Get-ChatPeerCandidates($Runtime) { $Runtime.Candidates() }
function Send-ChatPeerMessage($Runtime,$RecipientId,$Id,$Text) { $Runtime.Send($RecipientId,$Id,$Text) }
function Set-ChatPeerChimeEligible($Runtime,[bool]$Eligible,[bool]$Active=$false) { $Runtime.SetChimeEligible($Eligible,$Active) }
function Send-ChatBoardChime($Runtime,$Device,$Id) { $Runtime.SendBoardChime($Device,$Id) }
function Send-ChatDisplayedBoardChime($Peer,$Device,$Id,[ValidateRange(0,400)][int]$Volume,[string]$SoundId,[long]$Deadline) { $Peer.SendDisplayedBoardChime($Device,$Id,$Volume,$SoundId,$Deadline) }
function Send-ChatPreBoardChime($Runtime,$Device,$Id,[ValidateRange(0,400)][int]$Volume=200,[string]$Sound="fart") { $Runtime.SendPreBoardChime($Device,$Id,$Volume,$Sound) }
function Get-ChatDownloadsDirectory([string]$DownloadsDirectory) {
    Initialize-ChatPeerWire
    [CodexLan.PeerWireV1]::DownloadsDirectory($DownloadsDirectory)
}
function Send-ChatPeerAttachment($Runtime,$RecipientId,$Id,$Path,$FileName,[long]$Size,$Sha256,[string]$Text,[Action[string,long]]$Progress) {
    if ($Progress) { return $Runtime.SendFile($RecipientId,$Id,$Path,$FileName,$Size,$Sha256,$Text,$Progress) }
    $Runtime.SendFile($RecipientId,$Id,$Path,$FileName,$Size,$Sha256,$Text)
}
