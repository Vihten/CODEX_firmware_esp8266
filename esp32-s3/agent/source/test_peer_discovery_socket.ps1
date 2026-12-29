#requires -Version 5.1
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'agent_chat_peer.ps1')
Initialize-ChatPeerWire
# Two synthetic /30s entirely inside loopback. No discovery override: exercise
# the actual directed broadcast and reply branches without touching LAN adapters.
Add-Type -TypeDefinition @'
using System.Net;
using System.Net.NetworkInformation;
public sealed class FixtureLanLink : UnicastIPAddressInformation {
    readonly IPAddress ip;
    public FixtureLanLink(string address) { ip=IPAddress.Parse(address); }
    public override IPAddress Address { get { return ip; } }
    public override IPAddress IPv4Mask { get { return IPAddress.Parse("255.255.255.252"); } }
    public override bool IsDnsEligible { get { return false; } }
    public override bool IsTransient { get { return false; } }
    public override long AddressPreferredLifetime { get { return 0; } }
    public override long AddressValidLifetime { get { return 0; } }
    public override long DhcpLeaseLifetime { get { return 0; } }
    public override DuplicateAddressDetectionState DuplicateAddressDetectionState { get { return 0; } }
    public override PrefixOrigin PrefixOrigin { get { return 0; } }
    public override SuffixOrigin SuffixOrigin { get { return 0; } }
}
'@
function Check($ok,$label) { if (!$ok) { throw $label } }
function Capture-Presence($socket,$ip,$terminal) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 7) {
        if (!$socket.Client.Poll(100000,[Net.Sockets.SelectMode]::SelectRead)) { continue }
        $from=[Net.IPEndPoint]::new([ipaddress]::Any,0)
        $packet=$socket.Receive([ref]$from)
        $p=[Text.Encoding]::UTF8.GetString($packet).Split('|')
        if ($p.Length -ne 7 -or $p[4].StartsWith('+') -ne $terminal) { continue }
        Check ($from.Address.ToString() -eq $ip) "Wrong interface $from"
        Check ($p[0] -ceq 'LFPEER1' -and $p[1] -ceq 'AAAAAAAA') 'Unexpected discovery packet'
        $body=[Text.Encoding]::UTF8.GetBytes(($p[0..5] -join '|'))
        Check ($key.VerifyData($body,[Convert]::FromBase64String($p[6]),$hash,$padding)) 'Invalid signature'
        return $from.Port
    }
    throw "No presence from $ip (terminal=$terminal)"
}
$temp=[IO.Path]::GetTempPath()
$root=Join-Path $temp ('lf-discovery-'+[guid]::NewGuid().ToString('N'))
$peer=$null
$key=$cert=$null
$sockets=@()
$hash=[Security.Cryptography.HashAlgorithmName]::SHA256
$padding=[Security.Cryptography.RSASignaturePadding]::Pkcs1
try {
    foreach ($dir in 'inbox','seen') { [void][IO.Directory]::CreateDirectory((Join-Path $root $dir)) }
    $port=0
    foreach ($ip in '127.0.0.3','127.0.0.2','127.0.0.7','127.0.0.5') {
        $sockets+=[Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]$ip,$port))
        $port=$sockets[0].Client.LocalEndPoint.Port
    }
    $broadcast,$reply,$second,$outside=$sockets
    $key=[Security.Cryptography.RSA]::Create(2048)
    $req=[Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=Fixture',$key,$hash,$padding)
    $cert=$req.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1),[DateTimeOffset]::Now.AddDays(1))
    $local=[ipaddress]'127.0.0.1'
    $peer=[CodexLan.PeerWireV1]::new($root,'AAAAAAAA','Fixture',$cert,$local,$null,$port,0,[string[]]@())
    $type=[CodexLan.PeerWireV1]
    $flags=[Reflection.BindingFlags]'Instance,NonPublic'
    $links=$type.GetField('lanLinks',$flags)
    $first=[FixtureLanLink]::new('127.0.0.1')
    $other=[FixtureLanLink]::new('127.0.0.6')
    $links.SetValue($peer,[Net.NetworkInformation.UnicastIPAddressInformation[]]@($first))
    $route=$type.GetMethod('RoutesVia',[Reflection.BindingFlags]'Static,NonPublic')
    $udp=$type.GetField('udp',$flags).GetValue($peer)
    $target=$reply.Client.LocalEndPoint
    Check ($route.Invoke($null,@($udp.Client,$target,$local))) 'Loopback route not recognized'
    Check (!$route.Invoke($null,@($udp.Client,$target,$other.Address))) 'Wrong source route accepted'
    $announce=$type.GetMethod('Announce',$flags)
    $presence=$type.GetMethod('Beacon',$flags).Invoke($peer,@($false,$false,$false))
    $announce.Invoke($peer,@($presence,$null))
    Check ((Capture-Presence $broadcast $local $false) -eq $port) 'Unstable announcement port'
    # Configure multicast on loopback with an empty packet list. Never send to the group.
    $group=$type.GetField('discoveryGroup',[Reflection.BindingFlags]'Static,NonPublic').GetValue($null)
    $ttl=$udp.Ttl
    $type.GetMethod('SendLan',$flags).Invoke($peer,@($local,$group,$true,$false,[byte[][]]@()))
    Check ($udp.Ttl -eq $ttl -and $udp.Client.GetSocketOption('IP','MulticastTimeToLive') -eq 1) 'Incorrect TTL'
    $packet=$type.GetMethod('Beacon',$flags).Invoke($peer,@($true,$false,$false))
    $announce.Invoke($peer,@($packet,$target.Address))
    Check ((Capture-Presence $reply $local $true) -eq $port) 'Unstable reply port'
    $announce.Invoke($peer,@($packet,$outside.Client.LocalEndPoint.Address))
    Check (!$outside.Client.Poll(150000,[Net.Sockets.SelectMode]::SelectRead)) 'Off-subnet reply'
    $links.SetValue($peer,[Net.NetworkInformation.UnicastIPAddressInformation[]]@($first,$other))
    $announce.Invoke($peer,@($packet,$outside.Client.LocalEndPoint.Address))
    [void](Capture-Presence $outside $other.Address $true)
    $announce.Invoke($peer,@($presence,$null))
    [void](Capture-Presence $second $other.Address $false)
    'PASS signed stable discovery port, directed broadcast, replies, route and subnet selection, second interface'
} finally {
    if ($peer) { $peer.Dispose() }
    foreach ($socket in $sockets) { $socket.Dispose() }
    if ($cert) { $cert.Dispose() }
    if ($key) { $key.Dispose() }
    $full=[IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($full) -eq $temp.TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -cmatch '^lf-discovery-[a-f0-9]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
