#requires -Version 5.1
param([string]$LegacyPeerScript)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
function Await($label,[scriptblock]$condition) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (!(& $condition)) {
        if ($clock.Elapsed.TotalSeconds -gt 15) { throw "Timed out: $label ($($a.LastReceiveError), $($b.LastReceiveError))" }
        Start-Sleep -Milliseconds 100
    }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('lf-signals-'+[guid]::NewGuid().ToString('N'))
$ids = @()
foreach ($i in 0,1) {
    do { $id = [guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant() }
    while ($ids -contains $id -or (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id"))
    $ids += $id
}
$ad = Join-Path $root $ids[0]
$bd = Join-Path $root $ids[1]
$udp = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]'127.0.0.2',0))
$port = $udp.Client.LocalEndPoint.Port
$udp.Close()
try {
    Initialize-ChatMailbox $ad
    Initialize-ChatMailbox $bd
    $a = Start-ChatPeerRuntime $ad $ids[0] Alice 127.0.0.2 127.0.0.3 $port 0
    $b = Start-ChatPeerRuntime $bd $ids[1] Bob 127.0.0.3 127.0.0.2 $port 0
    $a.Trust($ids[1],'Bob',$b.Pin)
    $b.Trust($ids[0],'Alice',$a.Pin)
    $a.SetAvatar('cap','4')
    Await 'signed avatar and online peers' { $a.Roster()[0].online -and $b.Roster()[0].avatar_style -ceq 'cap' -and $b.Roster()[0].avatar_palette -ceq '4' }
    $uuid = [guid]::NewGuid().ToString()
    $journal = Join-Path $ad "deliveries/$uuid.json"
    $intent = Join-Path $bd "read-outgoing/$uuid.json"
    $marker = Join-Path $ad "peer-read/$uuid/$($ids[1]).json"
    $message = 'signal fixture'
    if ($a.Send($ids[1],$uuid,$message) -cne $uuid -or (Read-ChatObject "$bd/inbox/$uuid.json").text -cne $message) { throw 'Message delivery failed' }
    . (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $bd
    . (Join-Path $PSScriptRoot wpf/Bridge.ps1)
    $alice = @{id=$ids[0];name='Alice';trusted=$true;online=$true;fingerprint=$a.Pin}
    Write-ChatObject "$bd/roster.json" @{self_id=$ids[1];self_fingerprint=$b.Pin;agents=@($alice);candidates=@()}
    Write-ChatObject "$bd/trusted/$($ids[0]).json" $alice
    $action = Invoke-WpfChatAction TypingStart @($ids[0],$a.Pin) | ConvertFrom-Json
    if (!$action.ok) { throw $action.error }
    $token = (Read-ChatObject "$bd/typing-outgoing.json").token
    $typing = "$ad/typing/$($ids[1]).json"
    Await 'typing arrival' { Test-Path $typing }
    $pulse = Read-ChatObject $typing
    if ($pulse.token -cne $token -or $pulse.fingerprint -cne $b.Pin -or $pulse.id -cne $ids[1] -or $pulse.expires_ms -le [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) { throw 'Invalid typing pulse' }
    $data = @{messageId=$uuid;senderId=$ids[0];senderPin=$a.Pin}
    Write-ChatObject $journal @{id=$uuid;targets=@(@{id=$ids[1];pin='0'*64})}
    $action = Invoke-WpfChatAction MarkRead @($uuid) | ConvertFrom-Json
    if (!$action.ok) { throw $action.error }
    Await 'reject wrong journal pin and retain for retry' { $a.LastReceiveError -like '*Unknown delivery target*' -and [IO.File]::GetLastWriteTimeUtc($intent) -gt [datetime]::UtcNow.AddSeconds(2) }
    if (Test-Path $marker) { throw 'Wrong pin accepted' }
    Write-ChatObject $journal @{id=$uuid;targets=@(@{id=$ids[1];pin=$b.Pin})}
    [IO.File]::SetLastWriteTimeUtc($intent,[datetime]::UtcNow.AddSeconds(-1))
    Await 'authenticated retry ACK' { (Test-Path $marker) -and !(Test-Path $intent) }
    $receipt = Read-ChatObject $marker
    if ($receipt.readerId -cne $ids[1] -or $receipt.readerPin -cne $b.Pin -or $receipt.messageId -cne $uuid -or !$receipt.readAtUtc) { throw 'Wrong receipt binding' }
    Stop-ChatPeerRuntime $a
    Stop-ChatPeerRuntime $b
    Write-ChatObject $intent $data
    # Keep replay pending until both peers have reconnected.
    [IO.File]::SetLastWriteTimeUtc($intent,[datetime]::UtcNow.AddMinutes(1))
    $a = Start-ChatPeerRuntime $ad $ids[0] Alice 127.0.0.2 127.0.0.3 $port 0
    $b = Start-ChatPeerRuntime $bd $ids[1] Bob 127.0.0.3 127.0.0.2 $port 0
    $a.Trust($ids[1],'Bob',$b.Pin)
    $b.Trust($ids[0],'Alice',$a.Pin)
    Await 'reconnected sockets' { $a.Roster()[0].online -and $b.Roster()[0].online }
    [IO.File]::SetLastWriteTimeUtc($intent,[datetime]::UtcNow.AddSeconds(-1))
    Await 'duplicate ACK' { !(Test-Path $intent) }
    if ((Read-ChatObject $marker).readAtUtc -cne $receipt.readAtUtc) { throw 'Replay changed receipt' }
    Await 'typing expiry' { (Read-ChatObject $typing).expires_ms -lt [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
    $MailboxRoot = $ad
    $target = @{id=$ids[1];pin=$b.Pin;state='delivered'}
    if (!(Test-WpfPeerRead $uuid $target)) { throw 'WPF lost read correlation after restart' }
    $target.pin = '0'*64
    if (Test-WpfPeerRead $uuid $target) { throw 'WPF accepted mismatched pin after restart' }
    $invalid = [guid]::NewGuid().ToString()
    $exhausted = "$bd/read-outgoing/$invalid.json"
    Write-ChatObject $exhausted @{messageId=$invalid;senderId=$ids[0];senderPin=$a.Pin;attempts=7}
    Await 'eighth failed attempt recorded' {
        (Read-ChatObject $exhausted).attempts -eq 8 -and
            [IO.File]::GetLastWriteTimeUtc($exhausted) -gt [datetime]::UtcNow.AddMinutes(30)
    }
    [IO.File]::SetLastWriteTimeUtc($exhausted,[datetime]::UtcNow.AddSeconds(-1))
    Await 'exhausted receipt retired' { !(Test-Path $exhausted) }
    if (Test-Path "$ad/peer-read/$invalid") { throw 'Unknown message acknowledged' }
    if ($LegacyPeerScript) {
        Stop-ChatPeerRuntime $a
        Stop-ChatPeerRuntime $b
        $legacyPath = (Resolve-Path $LegacyPeerScript).Path
        if ([IO.File]::ReadAllText($legacyPath).Contains('"READ1"')) { throw 'Expected a pre-receipt agent' }
        $legacyJob = Start-Job -ArgumentList $legacyPath,$ad,$ids[0],$ids[1],$b.Pin,$port -ScriptBlock {
            param($source,$dir,$id,$reader,$readerPin,$port)
            $ErrorActionPreference = 'Stop'
            . $source
            $peer = Start-ChatPeerRuntime $dir $id Alice 127.0.0.2 127.0.0.3 $port 0
            try {
                $peer.Trust($reader,'Bob',$readerPin)
                while (!(Test-Path "$dir/finish")) {
                    if ($peer.LastReceiveError) { [IO.File]::WriteAllText("$dir/legacy-error",$peer.LastReceiveError) }
                    Start-Sleep -Milliseconds 100
                }
            } finally { Stop-ChatPeerRuntime $peer }
        }
        $b = Start-ChatPeerRuntime $bd $ids[1] Bob 127.0.0.3 127.0.0.2 $port 0
        $b.Trust($ids[0],'Alice',$a.Pin)
        Await 'legacy discovery' { $b.Roster()[0].online }
        Write-ChatObject $intent $data
        Await 'legacy declined capability probe' { (Test-Path "$ad/legacy-error") -and [IO.File]::GetLastWriteTimeUtc($intent) -gt [datetime]::UtcNow }
        if ((Read-ChatObject $intent).attempts) { throw 'READ1 attempted against a legacy peer' }
        $legacyMessage = [guid]::NewGuid().ToString()
        if ($b.Send($ids[0],$legacyMessage,'legacy chat') -cne $legacyMessage -or (Read-ChatObject "$ad/inbox/$legacyMessage.json").text -cne 'legacy chat') { throw 'Legacy chat failed' }
        'PASS: previous agent rejected the capability probe, received ordinary chat and incurred zero READ1 attempts.'
    }
    'PASS: two loopback peers delivered chat, avatar, typing and read ACK; pin mismatch retried, duplicate read preserved, typing expired.'
} finally {
    if ($legacyJob) {
        [IO.File]::WriteAllText("$ad/finish",'')
        $null = Wait-Job $legacyJob -Timeout 5
        Remove-Job $legacyJob -Force
    }
    Stop-ChatPeerRuntime $a
    Stop-ChatPeerRuntime $b
    foreach ($id in $ids) {
        Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id" | ForEach-Object { Remove-Item -LiteralPath ("Cert:\CurrentUser\My\"+$_.Thumbprint) -DeleteKey -Force }
    }
    $full = [IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($full) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($full) -match '^lf-signals-[a-f0-9]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
