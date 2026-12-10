#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')

$root = Join-Path ([IO.Path]::GetTempPath()) ('chat-continuity-' + [guid]::NewGuid())
try {
    Initialize-ChatMailbox $root
    $id = 'ABCD0001'
    $old = '12'*32
    $new = '34'*32
    $key = '56'*32
    $expires = [DateTime]::UtcNow.AddYears(1).Ticks
    $path = Join-Path $root "trusted/$id.json"
    Write-ChatObject $path @{id=$id;name='Fixture';fingerprint=$old}
    $runtime = [pscustomobject]@{Pin='78'*32;rows=@();changes=@()}
    $runtime | Add-Member ScriptMethod Roster { $this.rows }
    $runtime | Add-Member ScriptMethod Observations { $this.changes }
    $context = @{Client='ABCD0002';Peer=$runtime;Bindings=@{$id=(Read-ChatObject $path)}}
    $row = [pscustomobject]@{id=$id;pin=$old;online=$true;certificate_key=$key;certificate_expires=$expires}
    $runtime.rows = @($row)
    Update-ChatCertificateContinuity $root $context
    $context.Bindings[$id] = Read-ChatObject $path
    if ($context.Bindings[$id].certificate_key -cne $key) { throw 'Previously pinned key was not remembered' }
    $offer = [pscustomobject]@{id=$id;name='Fixture';age_ms=3;reason='key-changed';replacement_pin=$new;
        certificate_key=('9A'*32);certificate_expires=($expires+1)}
    $runtime.changes = @($offer)
    $row.online = $false
    Update-ChatCertificateContinuity $root $context
    if ((Read-ChatObject $path).fingerprint -cne $old) { throw 'An unrelated key replaced the trusted certificate' }
    $offer.certificate_key = $key
    $offer.certificate_expires = $expires-1
    Update-ChatCertificateContinuity $root $context
    if ((Read-ChatObject $path).fingerprint -cne $old) { throw 'An older certificate replaced the trusted certificate' }
    $offer.certificate_expires = $expires+1
    Update-ChatCertificateContinuity $root $context
    $saved = Read-ChatObject $path
    if ($saved.fingerprint -cne $new -or $saved.certificate_key -cne $key -or $saved.certificate_expires -ne $offer.certificate_expires) {
        throw 'Verified certificate renewal did not advance the saved binding'
    }
    'PASS autonomous same-key renewal, unrelated key blocked, rollback blocked'
} finally {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) }
}
