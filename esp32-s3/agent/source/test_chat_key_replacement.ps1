#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$MailboxRoot = Join-Path ([IO.Path]::GetTempPath()) ('chat-key-test-' + [guid]::NewGuid())
. (Join-Path $PSScriptRoot 'agent_chat_ui.ps1') -MailboxRoot $MailboxRoot
. (Join-Path $PSScriptRoot 'wpf/Bridge.ps1')
try {
    [void][IO.Directory]::CreateDirectory((Join-Path $MailboxRoot 'trusted'))
    $replacement = @{id='12345678';name='Replacement fixture';fingerprint='A7'*32;old_fingerprint='A8'*32}
    $oldPeer = @{id=$replacement.id;name=$replacement.name;fingerprint=$replacement.old_fingerprint;online=$false;trusted=$true}
    $other = @{id='12345679';name='Unchanged fixture';fingerprint='A9'*32;online=$true;trusted=$true}
    $snapshot = @{self_id='00000001';self_fingerprint='C3'*32;agents=@($oldPeer,$other);replacements=@($replacement)}
    $path = Join-Path $MailboxRoot 'roster.json'
    [IO.File]::WriteAllText((Get-TrustBindingPath $replacement.id),($oldPeer | ConvertTo-Json))
    [IO.File]::WriteAllText((Get-TrustBindingPath $other.id),($other | ConvertTo-Json))
    [IO.File]::WriteAllText($path,($snapshot | ConvertTo-Json -Depth 5))
    $rows = (Get-WpfPeers | ConvertTo-Json -Depth 5 | ConvertFrom-Json).candidates
    $result = @($rows | Where-Object id -CEQ $replacement.id)
    if ($result.Count -ne 1 -or $result[0].fingerprint -cne $replacement.fingerprint -or
        !$result[0].can_approve -or $result[0].trusted) { throw 'Changed key was not offered exactly once for manual verification' }
    $unchanged = $rows | Where-Object id -CEQ $other.id
    if (!$unchanged.trusted -or $unchanged.PSObject.Properties['old_fingerprint']) { throw 'Unchanged peer was marked as a replacement' }
    if (!(Test-BindingMatches $oldPeer)) { throw 'Reading an offer silently changed trust' }
    $oldPeer.online = $true
    [IO.File]::WriteAllText($path,($snapshot | ConvertTo-Json -Depth 5))
    if (Test-CanReplacePeer (Get-TrustRoster) $replacement) { throw 'Replacement accepted while old key was online' }
    $oldPeer.online = $false
    [IO.File]::WriteAllText($path,($snapshot | ConvertTo-Json -Depth 5))
    Save-VerifiedPeer $replacement $snapshot
    if (!(Test-BindingMatches $replacement) -or (Test-CanReplacePeer (Get-TrustRoster) $replacement)) { throw 'Replacement did not commit exactly once' }
    'PASS changed pin requires verification and can be replaced once'
} finally {
    if ([IO.Directory]::Exists($MailboxRoot)) { [IO.Directory]::Delete($MailboxRoot,$true) }
}
