#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_update.ps1)
. (Join-Path $PSScriptRoot agent_chat_ipc.ps1)
. (Join-Path $PSScriptRoot wpf/Bridge.ps1)
Initialize-ChatPeerWire
$MailboxRoot = Join-Path $env:TEMP ('avatar-test-' + [guid]::NewGuid())
function Check($condition,$label) { if (!$condition) { throw $label } }
function Get-TrustRoster { Read-ChatObject (Join-Path $MailboxRoot 'roster.json') }
function Test-PeerFingerprint($pin) { $pin -cmatch '^[0-9A-F]{64}$' }
function Test-CandidateConflict { $false }
function Test-WpfBoundPeer { $true }
$seats = @(@{Name='Sender';Aliases=@()})
$keys = @()
$certs = @()
try {
    foreach ($name in 'Sender','Receiver') {
        $key = [Security.Cryptography.RSA]::Create(2048)
        $keys += $key
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$name",$key,
            [Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $certs += $request.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1),[DateTimeOffset]::Now.AddDays(1))
    }
    foreach ($dir in 'inbox','seen') { [void][IO.Directory]::CreateDirectory((Join-Path $MailboxRoot $dir)) }
    $runtime = [CodexLan.PeerWireV1]::new($MailboxRoot,'BBBBBBBB','Receiver',$certs[1],
        [ipaddress]'127.0.0.1',[ipaddress]'127.0.0.2',0,0,[string[]]@())
    $hash = [Security.Cryptography.SHA256]::Create()
    try { $pin = [BitConverter]::ToString($hash.ComputeHash($certs[0].RawData)).Replace('-','') } finally { $hash.Dispose() }
    $script:stamp = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    function Receive-Avatar($style,$palette,[switch]$Tamper,[switch]$Replay) {
        if (!$Replay) { $script:stamp++ }
        $fields = 'LFPEER1','AAAAAAAA','U2VuZGVy','1234',$script:stamp,[Convert]::ToBase64String($certs[0].RawData),'AVATAR1',$style,$palette
        $payload = [Text.Encoding]::UTF8.GetBytes(($fields -join '|'))
        $sig = $keys[0].SignData($payload,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        if ($Tamper) { $sig[0] = $sig[0] -bxor 1 }
        $packet = [Text.Encoding]::UTF8.GetBytes((($fields + [Convert]::ToBase64String($sig)) -join '|'))
        [CodexLan.PeerWireV1].GetMethod('AcceptBeacon',[Reflection.BindingFlags]'Instance,NonPublic').Invoke($runtime,@($packet,$packet.Length,
            [Net.IPEndPoint]::new([ipaddress]'127.0.0.2',1234)))
    }
    Receive-Avatar cap 15
    $runtime.Trust('AAAAAAAA','Sender',$pin)
    Check ($null -eq $runtime.Roster()[0].avatar_style) 'Unbound announcement survived enrollment'
    Receive-Avatar cap 15
    Receive-Avatar bow 0 -Replay
    Receive-Avatar flower 1 -Tamper
    Receive-Avatar glasses 16
    Receive-Avatar unknown 1
    $ctx = @{Client='BBBBBBBB';Name='Receiver';Peer=$runtime;Applied=@{AAAAAAAA=@{name='Sender';fingerprint=$pin}}}
    Write-ChatObject (Join-Path $MailboxRoot 'profile.json') @{style='headset';palette='0'}
    Publish-ChatRoster $MailboxRoot $ctx ''
    $beacon = [CodexLan.PeerWireV1].GetMethod('Beacon',[Reflection.BindingFlags]'Instance,NonPublic')
    $packet = $beacon.Invoke($runtime,@($false,$false,$true))
    $fields = [Text.Encoding]::UTF8.GetString($packet).Split('|')
    Check ($fields.Count -eq 10 -and ($fields[6..8] -join '|') -ceq 'AVATAR1|headset|0') 'Local profile missing from announcement'
    $body = [Text.Encoding]::UTF8.GetBytes(($fields[0..8] -join '|'))
    Check ($keys[1].VerifyData($body,[Convert]::FromBase64String($fields[9]),
        [Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)) 'Avatar signature invalid'
    $view = Get-WpfSeatRoster
    foreach ($row in $view.seats[1],$view.map_seats[0]) {
        Check ($row.avatar_style -ceq 'cap' -and $row.avatar_palette -ceq '15') 'Authenticated look lost or overwritten'
    }
    # Accessories combine as head.face.beard; malformed combinations are ignored, keeping the last good look.
    Receive-Avatar 'tophat.monocle.beard' 3
    Check ($runtime.Roster()[0].avatar_style -ceq 'tophat.monocle.beard') 'Combined accessories lost'
    Publish-ChatRoster $MailboxRoot $ctx ''
    $view = Get-WpfSeatRoster
    Check ($view.seats[1].avatar_style -ceq 'tophat.monocle.beard') 'Combined accessories dropped by the bridge'
    Receive-Avatar 'cap.glasses.beard.tie' 3
    Receive-Avatar 'cap..beard' 3
    Receive-Avatar 'cap.bogus' 3
    Check ($runtime.Roster()[0].avatar_style -ceq 'tophat.monocle.beard') 'Malformed accessory list accepted'
    Write-ChatObject (Join-Path $MailboxRoot 'profile.json') @{style='party.square.goatee';palette='2'}
    Publish-ChatRoster $MailboxRoot $ctx ''
    $fields = [Text.Encoding]::UTF8.GetString($beacon.Invoke($runtime,@($false,$false,$true))).Split('|')
    Check (($fields[6..8] -join '|') -ceq 'AVATAR1|party.square.goatee|2') 'Combined local look missing from announcement'
    Receive-Avatar '' ''
    Check ($runtime.Roster()[0].avatar_style -ceq '' -and $runtime.Roster()[0].avatar_palette -ceq '') 'Reset lost'
    $runtime.Remove('AAAAAAAA')
    $runtime.Trust('AAAAAAAA','Sender',('0'*64))
    Receive-Avatar cap 15
    Check ($null -eq $runtime.Roster()[0].avatar_style) 'Wrong pin accepted'
    'Peer avatar tests passed'
} finally {
    if ($runtime) { $runtime.Dispose() }
    foreach ($cert in $certs) { $cert.Dispose() }
    foreach ($key in $keys) { $key.Dispose() }
    if ([IO.Directory]::Exists($MailboxRoot)) { [IO.Directory]::Delete($MailboxRoot,$true) }
}
