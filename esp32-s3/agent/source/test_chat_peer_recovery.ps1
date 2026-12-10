#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_peer.ps1')
Initialize-ChatPeerWire

$root = Join-Path ([IO.Path]::GetTempPath()) ('chat-recovery-' + [guid]::NewGuid())
$fixture = [guid]::NewGuid().ToString('N')
$certificates = [Collections.Generic.List[object]]::new()
$sender = $null
$receiver = $null
$probe = [Net.Sockets.UdpClient]::new(0)
try { $port = $probe.Client.LocalEndPoint.Port } finally { $probe.Close() }
$senderRoot = Join-Path $root 'sender'
$receiverRoot = Join-Path $root 'receiver'
$senderId = '00000001'
$receiverId = '00000002'
$bindingPath = Join-Path $receiverRoot "trusted/$senderId.json"
$windowsId = $fixture.Substring(0,8).ToUpperInvariant()

function New-FixtureCertificate($label,$years) {
    $certificate = New-SelfSignedCertificate -Subject "CN=$fixture-$label" -CertStoreLocation Cert:\CurrentUser\My -Type Custom -KeyAlgorithm RSA -KeyLength 2048 -KeyExportPolicy NonExportable -KeyUsage DigitalSignature,KeyEncipherment -NotAfter ([DateTime]::Now.AddYears($years))
    $certificates.Add($certificate)
    return $certificate
}

function Start-Fixture($mailbox,$id,$name,$certificate,$recovery,$address,$target) {
    [CodexLan.PeerWireV1]::new($mailbox,$id,$name,$certificate,[ipaddress]$address,[ipaddress]$target,$port,0,[string[]]@(),$null,$recovery)
}

function Wait-Fixture([scriptblock]$condition,$message) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt 15) {
        if (& $condition) { return }
        Start-Sleep -Milliseconds 200
    }
    throw $message
}

try {
    $windowsRecovery = Get-ChatPeerCertificate $windowsId -RecoveryIdentity
    $windowsPrimary = Get-ChatPeerCertificate $windowsId -PreserveIdentity
    Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $windowsPrimary.Thumbprint) -DeleteKey
    $windowsReplacement = Get-ChatPeerCertificate $windowsId -PreserveIdentity -AllowPrimaryRecovery
    $windowsRecoveryAgain = Get-ChatPeerCertificate $windowsId -RecoveryIdentity
    if ($windowsReplacement.Thumbprint -ceq $windowsPrimary.Thumbprint -or
        $windowsRecoveryAgain.Thumbprint -cne $windowsRecovery.Thumbprint) { throw 'Windows primary loss changed the recovery key' }
    Initialize-ChatMailbox $senderRoot
    Initialize-ChatMailbox $receiverRoot
    $startup = Start-ChatPeerRuntime -Root $senderRoot -Client $windowsId -Name 'Startup fixture' -BindAddress 127.0.0.2 -DiscoveryAddress 127.0.0.4 -DiscoveryPort $port -TcpPort 0
    try {
        $startupFlags = [Reflection.BindingFlags]'NonPublic,Instance'
        if (!([CodexLan.PeerWireV1].GetField('recoveryAnnouncement',$startupFlags).GetValue($startup))) { throw 'Normal startup omitted the recovery announcement' }
    } finally { Stop-ChatPeerRuntime $startup }
    $primary = New-FixtureCertificate 'primary' 2
    $newPrimary = New-FixtureCertificate 'new-primary' 3
    $recovery = New-FixtureCertificate 'recovery' 3
    $otherRecovery = New-FixtureCertificate 'other-recovery' 3
    $receiverCertificate = New-FixtureCertificate 'receiver' 3
    $sender = Start-Fixture $senderRoot $senderId 'Sender' $primary $recovery '127.0.0.2' '127.0.0.3'
    $receiver = Start-Fixture $receiverRoot $receiverId 'Receiver' $receiverCertificate $null '127.0.0.3' '127.0.0.2'
    $originalPin = $sender.Pin
    Write-ChatObject $bindingPath @{id=$senderId;name='Sender';fingerprint=$originalPin}
    $context = @{Client=$receiverId;Peer=$receiver}
    Wait-Fixture {
        Sync-ChatTrust $receiverRoot $context
        Update-ChatCertificateContinuity $receiverRoot $context
        (Read-ChatObject $bindingPath).recovery_key -cmatch '^[0-9a-f]{64}$'
    } 'Trusted connection did not enroll the recovery key'
    $enrolledKey = (Read-ChatObject $bindingPath).recovery_key
    Stop-ChatPeerRuntime $sender
    Stop-ChatPeerRuntime $receiver
    $receiver = Start-Fixture $receiverRoot $receiverId 'Receiver' $receiverCertificate $null '127.0.0.3' '127.0.0.2'
    $context = @{Client=$receiverId;Peer=$receiver}
    Sync-ChatTrust $receiverRoot $context
    $flags = [Reflection.BindingFlags]'NonPublic,Instance'
    $wire = [CodexLan.PeerWireV1]
    $unsignedSender = Start-Fixture $senderRoot $senderId 'Sender' $newPrimary $recovery '127.0.0.2' '127.0.0.4'
    try {
        $suffix = $wire.GetField('recoveryAnnouncement',$flags).GetValue($unsignedSender)
        $bytes = $wire.GetMethod('SignedBeacon',$flags).Invoke($unsignedSender,@($false,$suffix))
        $fields = [Text.Encoding]::UTF8.GetString($bytes).Split('|')
        $fields[9] = [Convert]::ToBase64String([byte[]]::new(256))
        $bad = [Text.Encoding]::UTF8.GetBytes(($fields -join '|'))
        $wire.GetMethod('AcceptBeacon',$flags).Invoke($receiver,@($bad,$bad.Length,[Net.IPEndPoint]::new([ipaddress]'127.0.0.2',$port)))
        if (@($receiver.RecoveryProofs()).Count) { throw 'Recovery proof was accepted without an active-certificate signature' }
    } finally { Stop-ChatPeerRuntime $unsignedSender }
    $sender = Start-Fixture $senderRoot $senderId 'Sender' $newPrimary $otherRecovery '127.0.0.2' '127.0.0.3'
    Wait-Fixture { @($receiver.RecoveryProofs() | Where-Object replacement_pin -CEQ $sender.Pin).Count -eq 1 } 'No independently signed replacement appeared'
    Update-ChatCertificateContinuity $receiverRoot $context
    if ((Read-ChatObject $bindingPath).fingerprint -cne $originalPin) { throw 'Unenrolled recovery key changed trust' }
    Stop-ChatPeerRuntime $sender
    $sender = Start-Fixture $senderRoot $senderId 'Sender' $newPrimary $recovery '127.0.0.2' '127.0.0.3'
    Set-ChatPeerTrust $sender $receiverId 'Receiver' $receiver.Pin
    Wait-Fixture {
        Sync-ChatTrust $receiverRoot $context
        Update-ChatCertificateContinuity $receiverRoot $context
        (Read-ChatObject $bindingPath).fingerprint -ceq $sender.Pin
    } 'Enrolled recovery key did not authorize the new primary key'
    if ((Read-ChatObject $bindingPath).recovery_key -cne $enrolledKey) { throw 'Recovery identity changed' }
    Wait-Fixture {
        Sync-ChatTrust $receiverRoot $context
        (Get-ChatPeerRoster $receiver).online
    } 'Recovered certificate did not restore peer discovery'
    $message = [guid]::NewGuid().ToString()
    if ((Send-ChatPeerMessage $receiver $senderId $message 'recovered') -cne $message) { throw 'Recovered peer could not receive a message' }
    'PASS two agents enrolled a recovery key, rejected an unrelated key, and resumed direct delivery after primary key replacement'

    $script:ChatGiphyOwnerId = $receiverId
    $script:ChatGiphyOwnerPin = $receiver.Pin
    $testKey = [guid]::NewGuid().ToString('N')
    Write-ChatGiphyConfig $receiverRoot $testKey
    Update-ChatSharedGiphy $receiverRoot $context
    $denied = $false
    try { [void]$sender.RequestSharedGiphy($receiverId,$receiver.Pin).GetAwaiter().GetResult() }
    catch { $denied = $true }
    if (!$denied) { throw 'A mutually trusted peer received a GIF key without being on the recipient list' }

    Write-ChatGiphyConfig $receiverRoot $testKey @("$senderId/$($sender.Pin)")
    $context.GiphyClock = $null
    Update-ChatSharedGiphy $receiverRoot $context
    $receiverBinding = @{id=$receiverId;name='Receiver';fingerprint=$receiver.Pin}
    $clientContext = @{Client=$senderId;Peer=$sender;Bindings=@{$receiverId=$receiverBinding};Online=@{$receiverId=$true}}
    Wait-Fixture { (Get-ChatPeerRoster $sender).online } 'GIF configuration owner was not reachable'
    Update-ChatSharedGiphy $senderRoot $clientContext -SkipSearchValidation
    Wait-Fixture { Update-ChatSharedGiphy $senderRoot $clientContext -SkipSearchValidation; (Read-ChatGiphyConfig $senderRoot).key -ceq $testKey } 'Approved peer did not receive the GIF key'
    Update-ChatSharedGiphy $senderRoot $clientContext -SkipSearchValidation
    Wait-Fixture { @($receiver.SharedGiphyStatus() | Where-Object { $_.id -ceq $senderId -and $_.status -ceq 'saved' }).Count -eq 1 } 'The owner did not receive the durable-storage acknowledgement'
    $protected = [IO.File]::ReadAllBytes((Join-Path $senderRoot 'giphy-managed.bin'))
    if ([Text.Encoding]::UTF8.GetString($protected).Contains($testKey)) { throw 'GIF key was stored in clear text' }
    $denied = $false
    try { [void]$sender.RequestSharedGiphy($receiverId,('AB'*32)).GetAwaiter().GetResult() }
    catch { $denied = $true }
    if (!$denied) { throw 'A GIF key was accepted from the wrong owner fingerprint' }

    Write-ChatGiphyConfig $receiverRoot '' @("$senderId/$($sender.Pin)")
    $context.GiphyClock = $null
    $clientContext.GiphyClock = $null
    Update-ChatSharedGiphy $receiverRoot $context
    Wait-Fixture {
        Update-ChatSharedGiphy $senderRoot $clientContext -SkipSearchValidation
        if (!$clientContext.GiphyTask) { $clientContext.GiphyClock = $null }
        (Read-ChatGiphyConfig $senderRoot).key -ceq ''
    } 'Approved peer did not clear the shared GIF key'
    'PASS authorized GIPHY distribution, pinned source, encrypted cache and removal through direct mutual TLS'
} finally {
    Stop-ChatPeerRuntime $sender
    Stop-ChatPeerRuntime $receiver
    foreach ($certificate in $certificates) {
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $certificate.Thumbprint) -DeleteKey
        $certificate.Dispose()
    }
    $personal = [Security.Cryptography.X509Certificates.X509Store]::new('My','CurrentUser')
    try {
        $personal.Open('ReadWrite')
        foreach ($role in 'Peer','Recovery') {
            $store = [Security.Cryptography.X509Certificates.X509Store]::new("CodexLan$role",'CurrentUser')
            try {
                $store.Open('ReadWrite')
                foreach ($cert in @($store.Certificates | Where-Object Subject -CEQ "CN=Codex-LAN-$role-v1-$windowsId")) {
                    if (Test-ChatCertificateKey $cert) {
                        $personal.Add($cert)
                        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $cert.Thumbprint) -DeleteKey
                    }
                    $store.Remove($cert)
                }
            } finally { $store.Close() }
        }
    } finally { $personal.Close() }
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) }
}
