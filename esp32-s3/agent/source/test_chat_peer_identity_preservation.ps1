#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_chat_peer.ps1')

$client = [guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant()
$certificate = Get-ChatPeerCertificate $client -PreserveIdentity
$personal = [Security.Cryptography.X509Certificates.X509Store]::new('My','CurrentUser')
$reserved = [Security.Cryptography.X509Certificates.X509Store]::new('CodexLanPeer','CurrentUser')
$personal.Open('ReadWrite')
$reserved.Open('ReadWrite')
try {
    $personal.Remove($certificate)
    $restored = Get-ChatPeerCertificate $client -PreserveIdentity
    if ($restored.Thumbprint -cne $certificate.Thumbprint) { throw 'Peer identity changed' }
    $key = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($restored)
    try {
        $signature = $key.SignData([byte[]]@(1,2,3),'SHA256',[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        if ($signature.Length -ne 256) { throw 'Saved private key could not sign' }
    } finally { $key.Dispose() }
    'PASS peer certificate and signing key survive removal from the Personal store'
} finally {
    $personal.Add($certificate)
    $reserved.Remove($certificate)
    $personal.Close()
    $reserved.Close()
    Remove-Item -LiteralPath ('Cert:\CurrentUser\My\' + $certificate.Thumbprint) -DeleteKey
}
