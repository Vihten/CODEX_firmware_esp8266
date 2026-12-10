#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_chat_peer.ps1')
function Check($Condition,$Label) { if (-not $Condition) { throw $Label } }
function Reject([scriptblock]$Action,$Label) {
    try { $null = & $Action } catch { return }
    throw "Expected rejection: $Label"
}
function FixtureId {
    Import-Module (Join-Path $PSHOME 'Modules/Microsoft.PowerShell.Security/Microsoft.PowerShell.Security.psd1') -ErrorAction Stop
    do {
        $candidate = [guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant()
    } while (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$candidate")
    $candidate
}
# Receives at most one loopback connection on a withdrawn fixture peer's port.
function Test-ReceiptBoundary($Address,$Port,$Certificate,$ExpectedClientPin,[bool]$ExpectFrame) {
    $listener = [Net.Sockets.TcpListener]::new([ipaddress]$Address,$Port)
    $listener.Start(1)
    $worker = [powershell]::Create()
    try {
        [void]$worker.AddScript({
            param($listener,$cert,$pin)
            $ErrorActionPreference = 'Stop'
            $tcp = $listener.AcceptTcpClient()
            try {
                $tcp.ReceiveTimeout = 2500
                $tcp.SendTimeout = 2500
                $tls = [Net.Security.SslStream]::new($tcp.GetStream(),$false,{
                    param($sender,$remote,$chain,$errors)
                    if (-not $remote) { return $false }
                    $hash = [Security.Cryptography.SHA256]::Create()
                    try { [BitConverter]::ToString($hash.ComputeHash($remote.GetRawCertData())).Replace('-','') -ceq $pin }
                    finally { $hash.Dispose() }
                })
                try {
                    $tls.AuthenticateAsServer($cert,$true,[Security.Authentication.SslProtocols]::Tls12,$false)
                    $hi = $tls.ReadByte()
                    $lo = $tls.ReadByte()
                    if ($hi -lt 0 -or $lo -lt 0) { return 'no frame' }
                    $len = 256*$hi + $lo
                    if ($len -lt 1 -or $len -gt 2048) { throw 'Invalid fixture input' }
                    $r = [IO.BinaryReader]::new($tls)
                    $data = $r.ReadBytes($len)
                    if ($data.Length -ne $len) { throw 'Truncated fixture input' }
                    $request = [Text.Encoding]::UTF8.GetString($data).Split('|')
                    $ack = 'LFPEER1|ACK|{0}|{1}|{2}' -f $request[3],$request[2],[guid]::NewGuid()
                    $bytes = [Text.Encoding]::UTF8.GetBytes($ack)
                    $tls.WriteByte(0)
                    $tls.WriteByte($bytes.Length)
                    $tls.Write($bytes,0,$bytes.Length)
                    $tls.Flush()
                    'wrong receipt sent'
                } catch [Security.Authentication.AuthenticationException] { 'no frame' }
                  catch [IO.IOException] { 'no frame' }
                finally { $tls.Dispose() }
            } finally { $tcp.Close() }
        }).AddArgument($listener).AddArgument($Certificate).AddArgument($ExpectedClientPin)
        $job = $worker.BeginInvoke()
        Reject { Send-Fixture } 'invalid remote certificate or receipt'
        Check ($job.AsyncWaitHandle.WaitOne(6000)) 'Probe timed out'
        $result = $worker.EndInvoke($job)
        $expected = if ($ExpectFrame) { 'wrong receipt sent' } else { 'no frame' }
        Check ($result.Count -eq 1 -and $result[0] -ceq $expected) "Unexpected probe result ($result)"
    } finally {
        $listener.Stop()
        $worker.Dispose()
    }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('lf-peer-' + [guid]::NewGuid().ToString('N'))
$aId = FixtureId
$bId = FixtureId
$addresses = '127.0.0.2','127.0.0.3'
$reservation = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]$addresses[0],0))
$port = $reservation.Client.LocalEndPoint.Port
$reservation.Close()
# Reusable election fixtures include arbitrary test identities.
function Send-FixtureChime($Peer,$Device,$Id) { $Peer.SendBoardChime($Device,$Id,$null) }
function Start-Fixture($Index,$Id,$Name,$Target=$addresses[1-$Index],$DiscoveryPort=$port) {
    $dir = Join-Path $root $Id
    foreach ($sub in 'inbox','seen') { [void][IO.Directory]::CreateDirectory((Join-Path $dir $sub)) }
    Start-ChatPeerRuntime $dir $Id $Name -BindAddress $addresses[$Index] -DiscoveryAddress $Target -DiscoveryPort $DiscoveryPort -TcpPort 0
}
function Test-BeaconReplies($ReceiverPin,$SenderPort,$ReceiverPeerPin) {
    # The legacy announcer transmits from an ephemeral port and listens on the discovery port.
    $receive = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]$addresses[1],$port))
    $send = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]$addresses[1],0))
    $cert = Get-ChatPeerCertificate $bId
    $key = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
    try {
        function Send-Beacon($Marker, [int]$AgeSeconds=0, [switch]$InvalidSignature) {
            $stamp = $Marker + [DateTimeOffset]::UtcNow.AddSeconds(-$AgeSeconds).ToUnixTimeMilliseconds().ToString()
            $fields = 'LFPEER1',$bId,[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('Fixture B')),$SenderPort,$stamp,[Convert]::ToBase64String($cert.RawData)
            $data = [Text.Encoding]::UTF8.GetBytes(($fields -join '|'))
            $sig = $key.SignData($data,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
            if ($InvalidSignature) { $sig[0] = $sig[0] -bxor 1 }
            $bytes = [Text.Encoding]::UTF8.GetBytes((($fields + [Convert]::ToBase64String($sig)) -join '|'))
            [void]$send.Send($bytes,$bytes.Length,[Net.IPEndPoint]::new([ipaddress]$addresses[0],$port))
        }
        function Read-Reply {
            $wait = [Diagnostics.Stopwatch]::StartNew()
            while ($wait.ElapsedMilliseconds -lt 1100) {
                if (-not $receive.Client.Poll(50000,[Net.Sockets.SelectMode]::SelectRead)) { continue }
                $from = [Net.IPEndPoint]::new([ipaddress]::Any,0)
                $p = [Text.Encoding]::UTF8.GetString($receive.Receive([ref]$from)).Split('|')
                if ($p[4][0] -ne '+') { continue } # A's regular LFPEER1 advertisements.
                $t = 0L
                Check ($p.Count -eq 7 -and $p[0] -ceq 'LFPEER1' -and $p[1] -ceq $aId -and [long]::TryParse($p[4],[ref]$t) -and $t -gt 0) 'Legacy beacon shape'
                $sha = [Security.Cryptography.SHA256]::Create()
                try { Check ([BitConverter]::ToString($sha.ComputeHash([Convert]::FromBase64String($p[5]))).Replace('-','') -ceq $ReceiverPin) 'Reply certificate mismatch' }
                finally { $sha.Dispose() }
                return $true
            }
            return $false
        }
        function Last-Observation { @($a.Observations() | Where-Object id -ceq $bId | Sort-Object age_ms)[0] }
        Set-ChatPeerTrust $a $bId 'Fixture B' ('0'*64)
        Send-Beacon ''
        Check (-not (Read-Reply)) 'Conflicting certificate received a discovery reply'
        Check ((Get-ChatPeerRoster $a).pin -ceq ('0'*64) -and -not (Get-ChatPeerRoster $a).online) 'Discovery replaced a pin'
        Check ((Last-Observation).reason -ceq 'key-changed') 'Diagnostics did not report a changed key'
        Remove-ChatPeerTrust $a $bId
        Set-ChatPeerTrust $a $bId 'Renamed B' $ReceiverPeerPin
        Send-Beacon ''
        Check (-not (Read-Reply)) 'Renamed peer received a discovery reply'
        $renamed = Last-Observation
        Check ($renamed.reason -ceq 'name-changed' -and $renamed.detail -like "*Renamed B*" -and $renamed.name -ceq 'Fixture B') 'Diagnostics did not report a changed name'
        Remove-ChatPeerTrust $a $bId
        Send-Beacon '' -AgeSeconds 360
        Check (-not (Read-Reply)) 'Expired candidate beacon received a reply'
        $skewed = Last-Observation
        Check ($skewed.reason -ceq 'clock-skew' -and $skewed.skew_ms -lt -355000 -and $skewed.skew_ms -gt -365000) 'Diagnostics did not report clock skew'
        Send-Beacon '' -InvalidSignature
        Check (-not (Read-Reply)) 'Invalid candidate signature received a reply'
        Check ((Last-Observation).reason -ceq 'bad-signature') 'Diagnostics did not report an invalid signature'
        Send-Beacon '+'
        Check (-not (Read-Reply)) 'Terminal reply triggered another reply'
        Send-Beacon ''
        Check (Read-Reply) 'Legacy announcement received no compatible reply on the discovery port'
        Check ((Last-Observation).reason -ceq 'ok') 'Diagnostics did not report an accepted beacon'
        Send-Beacon ''
        Check (-not (Read-Reply)) 'Reply cooldown bypassed'
        # A peer whose clock runs 40 s ahead (well inside 5 min) is accepted, with the offset recorded.
        Send-Beacon '' -AgeSeconds -40
        Start-Sleep -Milliseconds 400
        $ahead = Last-Observation
        Check ($ahead.reason -ceq 'ok' -and $ahead.skew_ms -gt 35000 -and $ahead.skew_ms -lt 45000) "Skewed but tolerated peer rejected: $($ahead.reason) $($ahead.skew_ms)"
    } finally { $key.Dispose(); $send.Close(); $receive.Close() }
}
# Query succeeds, then commit either explicitly declines or loses its receipt.
function Test-ChimeCommitBoundary($PortNumber,$Cert,$PreferredId) {
    foreach ($mode in 'transient-drop','decline','drop','legacy-quiet','invalid-info','legacy-boost','legacy-sound','sound-drop') {
        $listener = [Net.Sockets.TcpListener]::new([ipaddress]'127.0.0.5',$PortNumber)
        $listener.Start()
        $worker = [powershell]::Create()
        try {
            [void]$worker.AddScript({
                param($listener,$cert,$mode,$pin)
                $ErrorActionPreference = 'Stop'
                $ops=@('CHIME_QUERY_V2','CHIME_QUERY','CHIME')
                if ($mode -eq 'transient-drop') {
                    $ops=@('CHIME_QUERY_V2','CHIME_QUERY','CHIME_QUERY_V2','CHIME','CHIME_STATUS')
                }
                $step=0
                if ($mode -eq 'drop') { $ops+='CHIME_STATUS' }
                if ($mode -in 'legacy-quiet','invalid-info','legacy-boost') {
                    $ops=@('CHIME_QUERY_V2','CHIME_QUERY','CHIME_GAIN_INFO')
                    if ($mode -eq 'legacy-boost') { $ops+='CHIME' }
                }
                if ($mode -eq 'legacy-sound') { $ops=@('CHIME_SOUND_QUERY','CHIME_SOUND_QUERY') }
                if ($mode -eq 'sound-drop') { $ops=@('CHIME_SOUND_QUERY','CHIME_SOUND','CHIME_STATUS') }
                foreach ($op in $ops) {
                    $tcp = $listener.AcceptTcpClient()
                    try {
                        $tls = [Net.Security.SslStream]::new($tcp.GetStream(),$false,{
                            param($s,$remote,$chain,$errors)
                            if (-not $remote) { return $false }
                            $sha = [Security.Cryptography.SHA256]::Create()
                            try { return [BitConverter]::ToString($sha.ComputeHash($remote.GetRawCertData())).Replace('-','') -ceq $pin }
                            finally { $sha.Dispose() }
                        })
                        $tls.AuthenticateAsServer($cert,$true,[Security.Authentication.SslProtocols]::Tls12,$false)
                        $reader = [IO.BinaryReader]::new($tls)
                        $length = 256*$reader.ReadByte()+$reader.ReadByte()
                        $frame = [Text.Encoding]::UTF8.GetString($reader.ReadBytes($length)).Split('|')
                        if ($frame[1] -cne $op) { throw "Unexpected fixture operation $($frame[1])" }
                        if ($op -ceq 'CHIME_SOUND_QUERY') {
                            if ($frame[7] -cne 'bell') { throw 'Wrong proposed sound' }
                            if ($mode -eq 'legacy-sound') { continue }
                        }
                        if ($op -ceq 'CHIME_SOUND') {
                            if ($frame[7] -cne '75:bell') { throw 'Wrong commit payload' }
                            continue # Drop the ACK after receiving exactly one commit.
                        }
                        $step++
                        if ($mode -eq 'transient-drop') {
                            if ($step -ne 3 -and $op -ne 'CHIME_STATUS') { continue } # Lose both initial probes and the sole commit receipt.
                        } elseif ($mode -ne 'sound-drop' -and $op -cin 'CHIME_QUERY_V2','CHIME_STATUS') { continue } # Legacy receiver closes unknown operations.
                        if ($op -ceq 'CHIME' -and $mode -ceq 'drop') { continue }
                        if ($op -ceq 'CHIME_GAIN_INFO' -and $mode -ne 'invalid-info') { continue }
                        $status = if ($op -ceq 'CHIME' -and $mode -eq 'legacy-boost') { 'QUEUED' }
                                  elseif ($op -ceq 'CHIME') { 'INELIGIBLE' } else { 'ELIGIBLE' }
                        if ($op -ceq 'CHIME_STATUS') { $status='PENDING' }
                        $answer = 'LFPEER1',($op+'_ACK'),$frame[3],$frame[2],$frame[4],$frame[6],$status
                        $data = [Text.Encoding]::UTF8.GetBytes(($answer -join '|'))
                        $tls.WriteByte(0)
                        $tls.WriteByte($data.Length)
                        $tls.Write($data,0,$data.Length)
                        $tls.Flush()
                    } finally { $tcp.Close() }
                }
            }).AddArgument($listener).AddArgument($Cert).AddArgument($mode).AddArgument($a.Pin)
            $job = $worker.BeginInvoke()
            $eventId = [guid]::NewGuid().ToString()
            Set-FixtureBoardReceipt $eventId 'delivered'
            $filename = "$device-$aId-$eventId.json"
            if ($mode -in 'legacy-quiet','invalid-info','legacy-boost') {
                Set-FixturePreJournal "$root/$aId" $eventId
                if ($mode -eq 'legacy-boost') {
                    Check ((Send-ChatPreBoardChime $a $device $eventId 320) -ceq $PreferredId) 'Legacy boost fallback'
                } else {
                    Check (-not (Send-ChatPreBoardChime $a $device $eventId 50)) 'Quiet legacy request acknowledged'
                    Check (-not $listener.Pending()) 'Quiet legacy request sent a commit'
                }
            } elseif ($mode -in 'legacy-sound','sound-drop') {
                Set-FixturePreJournal "$root/$aId" $eventId
                if ($mode -eq 'legacy-sound') {
                    Check (-not (Send-ChatPreBoardChime $a $device $eventId 75 bell)) 'Legacy peer selected for bell'
                    Check (![IO.File]::Exists("$root/$aId/chime-owners/$filename")) 'Unsupported peer assigned'
                } else {
                    Reject { Send-ChatPreBoardChime $a $device $eventId 75 bell } 'lost selected-sound ACK'
                    Check ((Send-ChatPreBoardChime $a $device $eventId 300 rise) -ceq $PreferredId) 'Lost sound ACK recovery'
                }
                Check (!$listener.Pending()) 'Unexpected fallback or duplicate commit'
            } elseif ($mode -eq 'transient-drop') {
                Set-FixturePreJournal "$root/$aId" $eventId
                $timer=[Diagnostics.Stopwatch]::StartNew()
                Reject { Send-ChatPreBoardChime $a $device $eventId } 'lost pre-send commit receipt after query recovery'
                Check ((Send-ChatPreBoardChime $a $device $eventId) -ceq $PreferredId) 'Lost default ACK recovery'
                Check ($timer.ElapsedMilliseconds -lt 5000) 'Query recovery exceeded pre-send deadline'
                $owner=Get-Content "$root/$aId/chime-owners/$filename" -Raw | ConvertFrom-Json
                Check ($owner.owner -ceq $PreferredId -and !$listener.Pending()) 'Ambiguous pre-send commit retried or reassigned'
            } elseif ($mode -eq 'decline') {
                Check ((Send-FixtureChime $a $device $eventId) -ceq $bId) 'Explicit negative commit did not reselect'
            } else {
                Reject { Send-FixtureChime $a $device $eventId } 'lost commit receipt'
                Check ($a.BoardChimeStatus($device,$eventId) -ceq 'UNKNOWN') 'Legacy owner yielded a playback result'
                $owner = Get-Content "$root/$aId/chime-owners/$filename" -Raw | ConvertFrom-Json
                Check ($owner.owner -ceq $PreferredId -and -not [IO.File]::Exists("$root/$bId/chime-pending/$filename")) 'Ambiguous commit changed owner'
            }
            Check ($job.AsyncWaitHandle.WaitOne(2000)) 'Commit fixture timed out'
            $null = $worker.EndInvoke($job)
        } finally { $listener.Stop(); $worker.Dispose() }
    }
}
try {
    $a = Start-Fixture 0 $aId 'Fixture A'
    $onLink = [CodexLan.PeerWireV1].GetMethod('SameLanHost',[Reflection.BindingFlags]'NonPublic,Static')
    foreach ($hostCase in @('10.0.0.33','10.0.1.42','10.0.0.1','10.0.0.0','10.0.0.127','10.0.0.128','::1')) {
        $allowed = $onLink.Invoke($null,@([ipaddress]$hostCase,[ipaddress]'10.0.0.1',[ipaddress]'255.255.255.128'))
        Check ($allowed -eq ($hostCase -eq '10.0.0.33')) "LAN discovery scope: $hostCase"
    }
    $b = Start-Fixture 1 $bId 'Fixture B'
    $b.AgentVersion = '20261203091500'
    $limit = [datetime]::UtcNow.AddSeconds(14)
    while (-not ((Get-ChatPeerCandidates $a) -and (Get-ChatPeerCandidates $b))) {
        Check ([datetime]::UtcNow -lt $limit) 'Signed loopback discovery timed out'
        Start-Sleep -Milliseconds 80
    }
    $pickerText = -join (0x1f642,0x1f44d,0x2705,0x1f44b,0x2764,0xfe0f,0x1f389 | ForEach-Object { [char]::ConvertFromUtf32($_) })
    $body = "fixture $([char]0x2603)$([char]0xfe0f)$([char]::ConvertFromUtf32(0x1f602))$pickerText"
    $uuid = [guid]::NewGuid().ToString()
    function Send-Fixture { Send-ChatPeerMessage $a $bId $uuid $body }
    Reject { Send-Fixture } 'unenrolled target'
    Reject { Set-ChatPeerTrust $a $aId 'Fixture A' $a.Pin } 'self trust'
    Set-ChatPeerTrust $a $bId 'Fixture B' $b.Pin
    Reject { $a.Probe($bId,$b.Pin).GetAwaiter().GetResult() } 'unauthorized diagnostic query'
    Reject { Send-Fixture } 'unenrolled sender'
    $sendError = @($a.SendErrors() | Where-Object id -ceq $bId)
    Check ($sendError.Count -eq 1 -and $sendError[0].reason -cne 'ok' -and $sendError[0].detail -and $sendError[0].address -eq $addresses[1]) 'Diagnostics did not record the failed delivery'
    Check (@($a.LanLinkText()).Count -eq 0 -and $a.BindText -eq $addresses[0] -and $a.DiscoveryPort -eq $port) 'Diagnostics runtime fields'
    Set-ChatPeerTrust $b $aId 'Forged Name' $a.Pin
    Reject { Send-Fixture } 'name mismatch'
    Remove-ChatPeerTrust $b $aId
    Set-ChatPeerTrust $b '00000000' 'Fixture A' $a.Pin
    Reject { Send-Fixture } 'sender ID mismatch'
    Reject { Set-ChatPeerTrust $b $aId 'Fixture A' $a.Pin } 'duplicate pin'
    Remove-ChatPeerTrust $b '00000000'
    Set-ChatPeerTrust $b $aId 'Fixture A' $a.Pin
    Check ((Get-ChatPeerRoster $a).online) 'Trusted peer offline'
    $until = [datetime]::UtcNow.AddSeconds(12)
    do {
        $announced = (Get-ChatPeerRoster $a)
        if ($announced.agent_version) { break }
        Start-Sleep -Milliseconds 100
    } while ([datetime]::UtcNow -lt $until)
    Check ($announced.agent_version -ceq $b.AgentVersion -and $announced.file_capable -and $announced.contact_utc) 'Signed peer capabilities'
    Reject { $a.Probe($bId,('0'*64)).GetAwaiter().GetResult() } 'diagnostic pin changed'
    $b.AgentVersion = '20261203091501'
    & {
        . (Join-Path $PSScriptRoot 'agent_update.ps1')
        . (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
        $mailbox = $a.MailboxRoot
        $ctx = @{Peer=$a;Client=$aId;Bindings=@{};Online=@{}}
        $token = [guid]::NewGuid().ToString()
        Write-ChatObject (Join-Path $mailbox 'peer-test.json') @{id=$bId;pin=$b.Pin;token=$token}
        Update-ChatPeerProbe $mailbox $ctx
        Check ($ctx.ProbeTask.Wait(6000)) 'Diagnostic worker timeout'
        Update-ChatPeerProbe $mailbox $ctx
        $result = Read-ChatObject (Join-Path $mailbox 'peer-test-result.json')
        $report = Read-ChatDiagnosticFile (Join-Path $mailbox 'diagnostics.json')
        Check ($result.status -ceq 'ok' -and $result.token -ceq $token -and $result.pin -ceq $b.Pin) 'Pinned diagnostic reply'
        Check ($report.peers[0].agent_version -ceq $b.AgentVersion -and $report.peers[0].last_error) 'Refreshed diagnostic report'
    }
    Check ((Get-ChatPeerRoster $a).agent_version -ceq $b.AgentVersion) 'Diagnostic version refresh'
    # Exercise the actual TLS release query and pinned SEND against the same
    # trusted identity as it reports an old, unknown and supported release.
    & {
        . (Join-Path $PSScriptRoot 'agent_update.ps1')
        . (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
        $noticeId = [guid]::NewGuid().ToString()
        $notice = @{id=$noticeId;text=(Get-ChatBoardNoticeText)}
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $record = [pscustomobject]@{queued=$now;attention=@{targets=@()}}
        $ctx = @{Peer=$a;Client=$aId;Online=@{};Bindings=@{}}
        $ctx.Online[$bId]=$true
        $ctx.Bindings[$bId]=@{fingerprint=$b.Pin}
        $savedVersion=$b.AgentVersion
        try {
            $b.AgentVersion = '20261208161500'
            Reject { $a.SendBoardNotice($bId,$b.Pin,$noticeId,$notice.text) } 'receiver downgraded after release probe'
            foreach ($version in '20261208161500','-','20261208161501') {
                $b.AgentVersion = $version
                $target = [pscustomobject]@{id=$bId;pin=$b.Pin;state='pending';started=0L;retry=0L}
                $record.attention.targets=@($target)
                Send-ChatTarget $a.MailboxRoot $ctx $notice $record $target "$root/notice-journal.json" $now $now -BoardNotice
                $expected = switch ($version) { '-' {'pending'} '20261208161500' {'failed'} default {'delivered'} }
                Check ($target.state -ceq $expected) "Release gate state for $version"
                Check ([IO.File]::Exists("$root/$bId/inbox/$noticeId.json") -eq ($expected -ceq 'delivered')) "Release gate delivery for $version"
            }
            $received = Read-ChatObject "$root/$bId/inbox/$noticeId.json"
            Check ($received.text.Equals((Get-ChatBoardNoticeText))) 'LAN notice payload changed'
            [IO.File]::Delete("$root/$bId/inbox/$noticeId.json")
        } finally { $b.AgentVersion=$savedVersion }
    }
    # A paused TLS handshake must not occupy every receiver slot.
    $idle = [Net.Sockets.TcpClient]::new()
    try {
        $idle.Connect($addresses[1],$b.TcpPort)
        Check ((Send-Fixture) -ceq $uuid) 'Receipt mismatch'
        $idle.ReceiveTimeout = 6500
        Check ($idle.GetStream().ReadByte() -eq -1) 'Handshake deadline not enforced'
    } finally { $idle.Close() }
    $file = Join-Path $root "$bId/inbox/$uuid.json"
    $record = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    Check ($record.sender_id -ceq $aId -and $record.sender_name -ceq 'Fixture A' -and [string]::Equals($record.text,$body,[StringComparison]::Ordinal)) 'Mailbox identity or content mismatch'
    Check ((Send-Fixture) -ceq $uuid) 'Inbox retry'
    [IO.File]::Move($file,(Join-Path $root "$bId/seen/$uuid.json"))
    Check ((Send-Fixture) -ceq $uuid -and -not [IO.File]::Exists($file)) 'Seen retry'
    Reject { Send-ChatPeerMessage $a $bId $uuid 'different' } 'conflicting UUID'
    Reject { Send-ChatPeerMessage $a $aId $uuid $body } 'self delivery'
    Reject { Send-ChatPeerMessage $a $bId $uuid ('x'*513) } 'oversize text'
    $reverse = [guid]::NewGuid().ToString()
    Check ((Send-ChatPeerMessage $b $aId $reverse 'reverse fixture') -ceq $reverse) 'Reverse delivery'
    $device = 'AB12CD'
    $journalDir = [IO.Directory]::CreateDirectory("$root/$aId/board-attempts").FullName
    function Set-FixtureBoardReceipt($Id,$State) {
        $receipt = @{id=$Id;targets=@(@{id='board';device=$device;boot='1234567890abcdef';state=$State})}
        [IO.File]::WriteAllText("$journalDir/$Id.json",($receipt | ConvertTo-Json -Depth 4))
    }
    function Set-FixturePreJournal($Mailbox,$Id) {
        $now=[DateTimeOffset]::UtcNow
        $target=@{id='board';device=$device;boot='1234567890abcdef';state='pending';
            started=$now.ToUnixTimeSeconds();chime_deadline_ms=$now.ToUnixTimeMilliseconds()+5000}
        $journal=[IO.Directory]::CreateDirectory("$Mailbox/board-attempts")
        [IO.File]::WriteAllText("$($journal.FullName)/$Id.json",(@{id=$Id;targets=@($target)} | ConvertTo-Json -Depth 4))
    }
    $localChime = [guid]::NewGuid().ToString()
    Set-ChatPeerChimeEligible $a $true
    Set-ChatPeerChimeEligible $b $true
    Reject { Send-FixtureChime $a $device $localChime } 'no board receipt'
    foreach ($state in 'pending','uncertain','failed') {
        Set-FixtureBoardReceipt $localChime $state
        Reject { Send-FixtureChime $a $device $localChime } "board receipt $state"
    }
    Set-FixtureBoardReceipt $localChime 'delivered'
    [IO.File]::SetLastWriteTimeUtc("$journalDir/$localChime.json",[datetime]::UtcNow.AddMinutes(-16))
    Reject { Send-FixtureChime $a $device $localChime } 'expired board receipt after claim retention'
    Set-FixtureBoardReceipt $localChime 'delivered'
    Reject { Send-FixtureChime $a 'ABCDEF' $localChime } 'different board'
    Check ((Send-FixtureChime $a $device $localChime) -ceq $aId) 'Eligible sender did not win'
    $localFile = "$root/$aId/chime-pending/$device-$aId-$localChime.json"
    Check ([IO.File]::Exists($localFile)) 'Sender did not queue local chime'
    Check ($a.BoardChimeStatus($device,$localChime) -ceq 'PENDING') 'Local pending receipt'
    Reject { $a.CompleteChime($device,$aId,$localChime,$true) } 'completion before claim'
    [IO.File]::Move($localFile,($localFile.Replace('chime-pending','chime-claimed')))
    $a.CompleteChime($device,$aId,$localChime,$false)
    $a.CompleteChime($device,$aId,$localChime,$true)
    Check ($a.BoardChimeStatus($device,$localChime) -ceq 'FAILED') 'Terminal failure changed'
    Check (-not (Send-ChatBoardChime $a $device $localChime)) 'Office election recommitted excluded owner'
    function Check-ChimeRoute($LocalEligible,$LocalActive,$RemoteEligible,$RemoteActive,$Expected) {
        Set-ChatPeerChimeEligible $a $LocalEligible $LocalActive
        Set-ChatPeerChimeEligible $b $RemoteEligible $RemoteActive
        $eventId = [guid]::NewGuid().ToString()
        Set-FixtureBoardReceipt $eventId 'delivered'
        Check ((Send-FixtureChime $a $device $eventId) -ceq $Expected) "Wrong owner for active flags $LocalActive/$RemoteActive"
        $filename = "$device-$aId-$eventId.json"
        foreach ($peerId in $aId,$bId) {
            Check ([IO.File]::Exists("$root/$peerId/chime-pending/$filename") -eq ($peerId -ceq $Expected)) 'Wrong queue after election'
        }
    }
    Check-ChimeRoute $true $false $true $true $bId
    Check-ChimeRoute $true $true $true $true $aId
    Check-ChimeRoute $true $false $false $true $aId
    Set-ChatPeerChimeEligible $b $true $true
    $exchange = $a.GetType().GetMethod('Exchange',[Reflection.BindingFlags]'Instance,NonPublic')
    $legacy = $exchange.Invoke($a,@($bId,[guid]::NewGuid().ToString(),$null,$null,'CHIME_QUERY',$device,$b.Pin,600))
    Check ($legacy -ceq 'ELIGIBLE') 'Active receiver changed legacy query response'
    $remoteChime = [guid]::NewGuid().ToString()
    Set-FixtureBoardReceipt $remoteChime 'delivered'
    Set-ChatPeerChimeEligible $a $false
    Set-ChatPeerChimeEligible $b $false
    Check (-not (Send-FixtureChime $a $device $remoteChime)) 'Ineligible peer selected'
    Set-ChatPeerChimeEligible $b $true
    Remove-ChatPeerTrust $b $aId
    Check (-not (Send-FixtureChime $a $device $remoteChime)) 'Chime accepted without bilateral trust'
    Set-ChatPeerTrust $b $aId 'Fixture A' $a.Pin
    Check ((Send-FixtureChime $a $device $remoteChime) -ceq $bId) 'Remote chime election'
    $basename = "$device-$aId-$remoteChime.json"
    $pending = "$root/$bId/chime-pending/$basename"
    $chime = Get-Content -LiteralPath $pending -Raw | ConvertFrom-Json
    Check ($chime.sender_id -ceq $aId -and $chime.device -ceq $device -and $chime.id -ceq $remoteChime) 'Wrong remote chime identity'
    [IO.File]::Move($pending,"$root/$bId/chime-claimed/$basename")
    Check ($a.BoardChimeStatus($device,$remoteChime) -ceq 'PENDING') 'Claim treated as playback'
    $b.CompleteChime($device,$aId,$remoteChime,$true)
    Check ($a.BoardChimeStatus($device,$remoteChime) -ceq 'PLAYED') 'Pinned owner playback receipt'
    $ownerFile="$root/$aId/chime-owners/$basename"
    $originalOwner=[IO.File]::ReadAllText($ownerFile)
    try {
        [IO.File]::WriteAllText($ownerFile,($originalOwner.Replace($b.Pin,('0'*64))))
        Check ($a.BoardChimeStatus($device,$remoteChime) -ceq 'UNKNOWN') 'Current trust overrode persisted owner pin'
    } finally { [IO.File]::WriteAllText($ownerFile,$originalOwner) }
    $a.Remove($bId)
    Check ($a.BoardChimeStatus($device,$remoteChime) -ceq 'UNKNOWN') 'Removed binding yielded receipt'
    $a.Trust($bId,'Fixture B',$b.Pin)
    Set-ChatPeerChimeEligible $a $true
    Set-ChatPeerChimeEligible $b $false
    Check ((Send-FixtureChime $a $device $remoteChime) -ceq $bId) 'Retry reassigned claimed chime'
    Check (-not ([IO.File]::Exists($pending) -or [IO.File]::Exists("$root/$aId/chime-pending/$basename"))) 'Duplicate chime'
    # Full history rejects new work while preserving live deduplication records.
    $fullId = [guid]::NewGuid().ToString()
    Set-FixtureBoardReceipt $fullId 'delivered'
    $owners = "$root/$aId/chime-owners"
    $ownerCount = [IO.Directory]::GetFiles($owners,'*.json').Length
    for ($i=$ownerCount; $i -lt 128; $i++) {
        $ext = if ($i % 2) { "json" } else { "tmp" }
        $old = Join-Path $owners ("fixture-$i.$ext")
        [IO.File]::WriteAllText($old,'{}')
        [IO.File]::SetLastWriteTimeUtc($old,[datetime]::UtcNow.AddMinutes(-16))
    }
    Check (-not (Send-FixtureChime $a $device $fullId)) 'Owner capacity exceeded'
    $a.PruneChimeRecords()
    Check ([IO.Directory]::GetFiles($owners,'*.json').Length -eq $ownerCount) 'Expired owners retained'
    $claims = "$root/$aId/chime-claimed"
    $occupied = [IO.Directory]::GetFiles("$root/$aId/chime-pending",'*.json').Length + [IO.Directory]::GetFiles($claims,'*.json').Length
    for ($i=$occupied; $i -lt 128; $i++) {
        $old = Join-Path $claims ("fixture-$i.json")
        [IO.File]::WriteAllText($old,'{}')
        [IO.File]::SetLastWriteTimeUtc($old,[datetime]::UtcNow.AddMinutes(-16))
    }
    Check (-not (Send-FixtureChime $a $device $fullId)) 'Playback capacity exceeded'
    $a.PruneChimeRecords()
    Check ((Send-FixtureChime $a $device $fullId) -ceq $aId) 'Expired claims retained'
    Set-ChatPeerChimeEligible $a $false
    Set-ChatPeerChimeEligible $b $true
    $extraCertId = FixtureId
    $extraCert = Get-ChatPeerCertificate $extraCertId
    foreach ($preferredId in '885277C6','BD1A6B88') {
        $dir = "$root/$preferredId"
        foreach ($sub in 'inbox','seen') { [void][IO.Directory]::CreateDirectory("$dir/$sub") }
        # Use an isolated fixture key, never the user's installed speaker identity.
        $preferred = [CodexLan.PeerWireV1]::new($dir,$preferredId,'Speaker fixture',$extraCert,
            [ipaddress]'127.0.0.5',[ipaddress]$addresses[0],$port,0,[string[]]@())
        try {
            $preferred.Trust($aId,'Fixture A',$a.Pin)
            $a.Trust($preferredId,'Speaker fixture',$preferred.Pin)
            $wait = [Diagnostics.Stopwatch]::StartNew()
            while (-not ($a.Roster() | Where-Object { $_.id -ceq $preferredId -and $_.online })) {
                Check ($wait.Elapsed.TotalSeconds -lt 12) 'Preferred candidate discovery timed out'
                Start-Sleep -Milliseconds 40
            }
            $preferred.SetChimeEligible($true)
            if ($preferredId -ceq '885277C6') {
                $secondKeyId=FixtureId
                $secondCert=Get-ChatPeerCertificate $secondKeyId
                $secondId='BD1A6B88'
                foreach ($sub in 'inbox','seen') { [void][IO.Directory]::CreateDirectory("$root/second/$sub") }
                $second=[CodexLan.PeerWireV1]::new("$root/second",$secondId,'Second speaker',$secondCert,
                    [ipaddress]'127.0.0.6',[ipaddress]$addresses[0],$port,0,[string[]]@())
                try {
                    $second.Trust($aId,'Fixture A',$a.Pin)
                    $a.Trust($secondId,'Second speaker',$second.Pin)
                    $wait.Restart()
                    while (-not ($a.Roster() | Where-Object { $_.id -ceq $secondId -and $_.online })) {
                        Check ($wait.Elapsed.TotalSeconds -lt 12) 'Second speaker discovery timed out'
                        Start-Sleep -Milliseconds 40
                    }
                    $second.SetChimeEligible($true,$true)
                    foreach ($firstActive in $false,$true) {
                        $preferred.SetChimeEligible($true,$firstActive)
                        $tie=[guid]::NewGuid().ToString()
                        Set-FixtureBoardReceipt $tie 'delivered'
                        $winner=if ($firstActive) { $preferredId } else { $secondId }
                        Check ((Send-ChatBoardChime $a $device $tie) -ceq $winner) 'Two-speaker office election'
                        $leaf="$device-$aId-$tie.json"
                        Check ([IO.File]::Exists("$dir/chime-pending/$leaf") -eq $firstActive) 'First speaker queue mismatch'
                        Check ([IO.File]::Exists("$root/second/chime-pending/$leaf") -ne $firstActive) 'Second speaker queue mismatch'
                    }
                } finally {
                    $a.Remove($secondId)
                    $second.Dispose()
                    $preferred.SetChimeEligible($true)
                }
            }
            $eventId = [guid]::NewGuid().ToString()
            Set-FixtureBoardReceipt $eventId 'delivered'
            Check ((Send-FixtureChime $a $device $eventId) -ceq $preferredId) "Preferred $preferredId lost to another eligible peer"
            Set-ChatPeerChimeEligible $b $true $true
            $activeId = [guid]::NewGuid().ToString()
            Set-FixtureBoardReceipt $activeId 'delivered'
            Check ((Send-FixtureChime $a $device $activeId) -ceq $bId) 'Connected preferred PC hid an active remote'
            $shown=[guid]::NewGuid().ToString()
            $leaf="$device-$aId-$shown.json"
            function DisplayDeadline { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()+3000 }
            Set-FixturePreJournal "$root/$aId" $shown
            Reject { Send-ChatDisplayedBoardChime $a $device $shown 95 bell (DisplayDeadline) } 'display chime on pending journal'
            Set-FixtureBoardReceipt $shown 'delivered'
            Reject { Send-ChatDisplayedBoardChime $a $device $shown 95 bell ((DisplayDeadline)-4000) } 'expired display deadline'
            Reject { Send-ChatDisplayedBoardChime $a $device $shown 95 bell ((DisplayDeadline)+5000) } 'excessive display deadline'
            Check (!(Test-Path "$root/$aId/chime-owners/$leaf")) 'Rejected display chime assigned an owner'
            Check ((Send-ChatDisplayedBoardChime $a $device $shown 95 bell (DisplayDeadline)) -ceq $preferredId) 'Displayed chime election'
            $queued=Get-Content "$dir/chime-pending/$leaf" -Raw | ConvertFrom-Json
            Check ($queued.sound -ceq 'bell' -and $queued.volume -eq 95) 'Displayed chime lost sound or gain'
            [IO.File]::Move("$dir/chime-pending/$leaf","$dir/chime-claimed/$leaf")
            $preferred.CompleteChime($device,$aId,$shown,$true)
            Check ((Send-ChatDisplayedBoardChime $a $device $shown 310 rise (DisplayDeadline)) -ceq $preferredId) 'Displayed chime retry lost owner'
            Check (!(Test-Path "$dir/chime-pending/$leaf") -and $a.BoardChimeStatus($device,$shown) -ceq 'PLAYED') 'Displayed chime replayed'
            $preId=[guid]::NewGuid().ToString()
            Set-FixtureBoardReceipt $preId 'pending'
            Reject { Send-ChatPreBoardChime $a $device $preId } 'pending journal without pre-send deadline'
            Set-FixturePreJournal "$root/$aId" $preId
            Check ((Send-ChatPreBoardChime $a $device $preId) -ceq $preferredId) 'Office election included unrelated active route'
            $preLeaf="$device-$aId-$preId.json"
            $defaultClaim=Get-Content "$dir/chime-pending/$preLeaf" -Raw | ConvertFrom-Json
            Check ($defaultClaim.sound -ceq 'fart') 'Default sound'
            $default=$defaultClaim.volume
            Check ($default -is [ValueType] -and $default -eq 200) 'Default numeric gain'
            foreach ($selection in @(1,'fart'),@(400,'fart'),@(1,'bell'),@(400,'pulse'),@(75,'clap'),@(120,'siren'),@(110,'gay'),@(100,'pig'),@(150,'pipe'),@(110,'ahh'),@(50,'blyat')) {
                $volume,$sound=$selection
                $gainId=[guid]::NewGuid().ToString()
                Set-FixturePreJournal "$root/$aId" $gainId
                Check ((Send-ChatPreBoardChime $a $device $gainId $volume $sound) -ceq $preferredId) 'Gain delivery'
                $leaf="$device-$aId-$gainId.json"
                [IO.File]::Move("$dir/chime-pending/$leaf","$dir/chime-claimed/$leaf")
                $preferred.CompleteChime($device,$aId,$gainId,$true)
                Check ((Send-ChatPreBoardChime $a $device $gainId 250) -ceq $preferredId) 'Gain retry'
                $claim=Get-Content "$dir/chime-claimed/$leaf" -Raw | ConvertFrom-Json
                Check ($claim.sound -ceq $sound) 'Remote sound changed on retry'
                $stored=$claim.volume
                Check ($stored -is [ValueType] -and $stored -eq $volume -and ![IO.File]::Exists("$dir/chime-pending/$leaf")) 'Gain lost or replayed after claim'
            }
            $localId=[guid]::NewGuid().ToString()
            Set-FixturePreJournal $dir $localId
            Check ((Send-ChatPreBoardChime $preferred $device $localId 65 rise) -ceq $preferredId) 'Local gain election'
            Check ((Get-Content "$dir/chime-pending/$device-$preferredId-$localId.json" -Raw | ConvertFrom-Json).volume -eq 65) 'Local gain missing'
            Check ((Get-Content "$dir/chime-pending/$device-$preferredId-$localId.json" -Raw | ConvertFrom-Json).sound -ceq 'rise') 'Local sound missing'
            $mute=[guid]::NewGuid().ToString()
            Set-FixturePreJournal "$root/$aId" $mute
            Check (-not (Send-ChatPreBoardChime $a $device $mute 0)) 'Mute selected an owner'
            Check (-not (Send-ChatPreBoardChime $a $device $mute 400 mute)) 'Mute sound selected an owner'
            Reject { Send-ChatPreBoardChime $a $device $mute 200 bogus } 'unknown sound'
            Reject { $exchange.Invoke($a,@($preferredId,$mute,'200:bogus',$null,'CHIME_SOUND',$device,$preferred.Pin,900)) } 'inbound unknown sound'
            Check (!$a.SendPreBoardChime($device,[guid]::NewGuid().ToString(),200,'mute')) 'Mute required an election journal'
            Check (![IO.File]::Exists("$root/$aId/chime-owners/$device-$aId-$mute.json")) 'Mute created assignment'
            Reject { Send-ChatPreBoardChime $a $device $mute -1 } 'negative gain'
            Reject { $a.SendPreBoardChime($device,$mute,401) } 'excessive gain'
            Check ($exchange.Invoke($a,@($preferredId,$mute,'0',$null,'CHIME_GAIN',$device,$preferred.Pin,900)) -ceq 'INELIGIBLE') 'Inbound mute'
            Reject { $exchange.Invoke($a,@($preferredId,$mute,'401',$null,'CHIME_GAIN',$device,$preferred.Pin,900)) } 'inbound excessive gain'
            Check (![IO.File]::Exists("$dir/chime-pending/$device-$aId-$mute.json")) 'Muted or malformed request queued'
            Set-FixtureBoardReceipt $preId 'delivered'
            Check ((Send-ChatBoardChime $a $device $preId) -ceq $preferredId) 'Post-send changed owner'
            Set-ChatPeerChimeEligible $b $true
            for ($n=1; $n -lt 128; $n++) { [IO.File]::WriteAllText("$dir/chime-claimed/$n.json",'{}') }
            $fallbackId = [guid]::NewGuid().ToString()
            Set-FixtureBoardReceipt $fallbackId 'delivered'
            Check ((Send-FixtureChime $a $device $fallbackId) -ceq $bId) 'A full preferred mailbox hid an eligible fallback'
            $preferredPort = $preferred.TcpPort
            $preferred.Dispose()
            if ($preferredId -ceq 'BD1A6B88') {
                Test-ChimeCommitBoundary $preferredPort $extraCert $preferredId
            }
        } finally {
            $a.Remove($preferredId)
            $preferred.Dispose()
        }
    }
    Set-ChatPeerChimeEligible $a $true
    Set-ChatPeerChimeEligible $b $false
    $pin = $b.Pin
    $oldPort = $b.TcpPort
    Stop-ChatPeerRuntime $b
    # A fresh beacon can outlive a working peer. This listener accepts TCP
    # but never answers TLS, so lookup must finish inside the election budget.
    $silent = [Net.Sockets.TcpListener]::new([ipaddress]$addresses[1],$oldPort)
    $silent.Start()
    try {
        $lost = [guid]::NewGuid().ToString()
        Set-FixtureBoardReceipt $lost 'delivered'
        Set-ChatPeerChimeEligible $a $false
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Check ($a.BoardChimeStatus($device,$remoteChime) -ceq 'UNKNOWN') 'Stalled owner returned playback'
        Check ($silent.Pending() -and $clock.ElapsedMilliseconds -lt 1800) 'Playback query exceeded budget'
        $silent.AcceptTcpClient().Close()
        $clock.Restart()
        Check (-not (Send-FixtureChime $a $device $lost)) 'Silent peer selected'
        Check ($silent.Pending() -and $clock.ElapsedMilliseconds -lt 2000) 'Silent peer exceeded lookup budget'
        $silent.AcceptTcpClient().Close()
        # Seed only the discovery cache for this timing fixture. All TCP/TLS queries
        # still use real sockets and stall on handshake at the loopback listener.
        $wire = $a.GetType()
        $flags = [Reflection.BindingFlags]'Instance,NonPublic'
        $cache = $wire.GetField('locations',$flags).GetValue($a)
        $sync = $wire.GetField('gate',$flags).GetValue($a)
        $type = $wire.GetNestedType('Location',[Reflection.BindingFlags]::NonPublic)
        $ids = @('885277C6','BD1A6B88') + @(1..18 | ForEach-Object { '{0:X8}' -f $_ })
        foreach ($sid in $ids) {
            $key = $sid.PadLeft(64,'0')
            $a.Trust($sid,'Stalled fixture',$key)
            $location = [Activator]::CreateInstance($type,$true)
            $location.Id=$sid; $location.Name='Stalled fixture'; $location.Pin=$key
            $location.Endpoint=[Net.IPEndPoint]::new([ipaddress]$addresses[1],$oldPort)
            [Threading.Monitor]::Enter($sync)
            try { $cache[$key]=$location } finally { [Threading.Monitor]::Exit($sync) }
        }
        $clock.Restart()
        Check (-not (Send-FixtureChime $a $device $lost)) 'Stalled peers elected'
        $elapsed = $clock.ElapsedMilliseconds
        $connections = 0
        while ($silent.Pending()) { $silent.AcceptTcpClient().Close(); $connections++ }
        Check ($connections -gt 4 -and $elapsed -lt 2200) "Shared query deadline: $connections connections, ${elapsed}ms"
        foreach ($sid in $ids) { $a.Remove($sid) }
        "PASS: both preferred speaker IDs, full-mailbox fallback, negative and lost commit receipts; $connections stalled queries in ${elapsed}ms." 
    } finally { $silent.Stop() }
    Test-ReceiptBoundary $addresses[1] $oldPort (Get-ChatPeerCertificate $aId) $a.Pin $false
    Test-ReceiptBoundary $addresses[1] $oldPort (Get-ChatPeerCertificate $bId) $a.Pin $true
    # Fresh caches. A's periodic announcements reach B; B's go only to a loopback sink.
    Stop-ChatPeerRuntime $a
    $sink = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]'127.0.0.4',$port))
    $b = Start-Fixture 1 $bId 'Fixture B' '127.0.0.4'
    Check ($b.Pin -ceq $pin) 'Certificate changed across restart'
    $a = Start-Fixture 0 $aId 'Fixture A'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not ((Get-ChatPeerCandidates $a) -and (Get-ChatPeerCandidates $b))) {
        Check ($clock.Elapsed.TotalSeconds -lt 10) 'Unpaired asymmetric discovery timed out'
        Start-Sleep -Milliseconds 100
    }
    $clock.Restart()
    while ($clock.Elapsed.TotalSeconds -lt 21) {
        $atA = Get-ChatPeerCandidates $a
        $atB = Get-ChatPeerCandidates $b
        Check ($atA.id -ceq $bId -and $atA.pin -ceq $b.Pin -and $atA.address -eq $addresses[1]) 'Unpaired B candidate missing at A'
        Check ($atB.id -ceq $aId -and $atB.pin -ceq $a.Pin -and $atB.address -eq $addresses[0]) 'Unpaired A candidate missing at B'
        Start-Sleep -Milliseconds 200
    }
    Check (-not ((Get-ChatPeerRoster $a) -or (Get-ChatPeerRoster $b))) 'Discovery granted trust'
    $probeId = [guid]::NewGuid().ToString()
    Reject { Send-ChatPeerMessage $a $bId $probeId 'before approval' } 'unpaired A to B'
    Reject { Send-ChatPeerMessage $b $aId $probeId 'before approval' } 'unpaired B to A'
    Set-ChatPeerTrust $a $bId 'Fixture B' $b.Pin
    Reject { Send-ChatPeerMessage $a $bId $probeId 'before approval' } 'missing receiver approval'
    Reject { Send-ChatPeerMessage $b $aId $probeId 'before approval' } 'missing sender approval'
    foreach ($id in $aId,$bId) {
        Check (-not [IO.File]::Exists("$root/$id/inbox/$probeId.json")) 'Unapproved message reached the inbox'
    }
    Set-ChatPeerTrust $b $aId 'Fixture A' $a.Pin
    $clock.Restart()
    while ($clock.Elapsed.TotalSeconds -lt 21) {
        Check ((Get-ChatPeerRoster $a).online -and (Get-ChatPeerRoster $b).online) 'Asymmetric presence expired'
        Start-Sleep -Milliseconds 200
    }
    Check ($sink.Available -gt 0) 'Missing periodic announcements at the loopback sink'
    $fresh = [guid]::NewGuid().ToString()
    Check ((Send-ChatPeerMessage $a $bId $fresh 'one-way discovery') -ceq $fresh) 'Delivery after asymmetric discovery TTL'
    $senderPort = $b.TcpPort
    Stop-ChatPeerRuntime $b
    Test-BeaconReplies $a.Pin $senderPort $pin
    # Both normal announcements go to a sink after restart. Only the saved route can reconnect them.
    Stop-ChatPeerRuntime $a
    $a = Start-Fixture 0 $aId 'Fixture A' '127.0.0.4'
    $b = Start-Fixture 1 $bId 'Fixture B' '127.0.0.4'
    Set-ChatPeerTrust $a $bId 'Fixture B' $b.Pin
    Set-ChatPeerTrust $b $aId 'Fixture A' $a.Pin
    $a.RestoreRoute($bId,$b.Pin,[string]$addresses[1])
    Check (-not (Get-ChatPeerRoster $a).online) 'Saved IP falsely marked an offline peer online'
    $clock.Restart()
    while (-not ((Get-ChatPeerRoster $a).online -and (Get-ChatPeerRoster $b).online)) {
        Check ($clock.Elapsed.TotalSeconds -lt 22) 'Pinned route did not recover without broadcast'
        Start-Sleep -Milliseconds 200
    }
    Check ((Send-FixtureChime $a $device $remoteChime) -ceq $bId) 'Restart lost chime owner or claim'
    Check (-not [IO.File]::Exists($pending)) 'Restart replayed chime'
    Check ($a.BoardChimeStatus($device,$remoteChime) -ceq 'PLAYED') 'Restart lost playback result'
    'PASS: validated board journal, eligible local and trusted remote selection, durable chime claims and restart.'
    $recovered = [guid]::NewGuid().ToString()
    Check ((Send-ChatPeerMessage $a $bId $recovered 'after restart') -ceq $recovered) 'Reconnected route did not deliver'
    Stop-ChatPeerRuntime $a
    Stop-ChatPeerRuntime $b
    # Different discovery ports model a network that drops all UDP between these hosts.
    $portPicker = [Net.Sockets.UdpClient]::new(0)
    try {
        $otherPort = $portPicker.Client.LocalEndPoint.Port
        if ($otherPort -eq $port) {
            $secondPicker = [Net.Sockets.UdpClient]::new(0)
            try { $otherPort = $secondPicker.Client.LocalEndPoint.Port } finally { $secondPicker.Close() }
        }
    } finally { $portPicker.Close() }
    $a = Start-Fixture 0 $aId 'Fixture A' '127.0.0.4'
    $b = Start-Fixture 1 $bId 'Fixture B' '127.0.0.4' $otherPort
    Set-ChatPeerTrust $a $bId 'Fixture B' $b.Pin
    Set-ChatPeerTrust $b $aId 'Fixture A' $a.Pin
    $a.RestoreRoute($bId,$b.Pin,[string]$addresses[1],$b.TcpPort)
    $clock.Restart()
    while (-not (Get-ChatPeerRoster $a).online) {
        Check ($clock.Elapsed.TotalSeconds -lt 8) 'Pinned TCP did not recover without UDP'
        Start-Sleep -Milliseconds 100
    }
    Check (-not (Get-ChatPeerRoster $b).online) 'UDP unexpectedly reached the isolated fixture'
    $recovered = [guid]::NewGuid().ToString()
    Check ((Send-ChatPeerMessage $a $bId $recovered 'without UDP') -ceq $recovered) 'Authenticated fallback did not deliver'
    $wrongPin = 'AA' * 32
    Set-ChatPeerTrust $a $bId 'Fixture B' $wrongPin
    $a.RestoreRoute($bId,$wrongPin,[string]$addresses[1],$b.TcpPort)
    Start-Sleep -Seconds 3
    Check (-not (Get-ChatPeerRoster $a).online) 'Saved address accepted the wrong certificate'
    'PASS: authenticated TCP restored a pinned route and delivered a message without UDP.'
    'PASS: one-way discovery kept unpaired candidates and approved peers visible past TTL; delivery required bilateral approval.'
    'PASS: loopback UDP discovery, bilateral TLS pins, sender ID/name checks, validated receipt, durable deduplication, bounded text, reverse delivery and restart.'
} finally {
    if ($sink) { $sink.Close() }
    Stop-ChatPeerRuntime $a
    Stop-ChatPeerRuntime $b
    foreach ($id in @($aId,$bId,$extraCertId,$secondKeyId) | Where-Object { $_ }) {
        Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id" | ForEach-Object { Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $_.Thumbprint) -DeleteKey -Force }
    }
    $full = [IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($full) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -match '^lf-peer-[a-f0-9]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
