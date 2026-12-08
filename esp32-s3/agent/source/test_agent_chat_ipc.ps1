#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')
function Check($condition,$label) { if (-not $condition) { throw $label } }
function Reject([scriptblock]$action) { try { & $action } catch { return }; throw 'Expected failure' }
$root = Join-Path ([IO.Path]::GetTempPath()) ('chat-fixture-' + [guid]::NewGuid())
function Mode($value) { [IO.File]::WriteAllText("$root/mode",$value) }
$pickerText = -join (0x1f642,0x1f44d,0x2705,0x1f44b,0x2764,0xfe0f,0x1f389 | ForEach-Object { [char]::ConvertFromUtf32($_) })
$fixtureText = "test" + [char]10 + [char]0x2603 + [char]0xfe0f + [char]::ConvertFromUtf32(0x1f602) + $pickerText
function Queue($id,$targets) {
    Write-ChatObject "$root/outbox/$id.json" @{id=$id;recipient_ids=$targets;text=$fixtureText}
}
try {
    # A blocked transport must not prevent board/tray shutdown or release a live mailbox lock.
    $stuck = [Threading.ManualResetEvent]::new($false)
    $sessionStop = [Threading.ManualResetEvent]::new($false)
    $mailboxLock = [IO.MemoryStream]::new()
    try {
        $jobs = foreach ($role in 'transport','board','tray') {
            @{Role=$role;Task=@{AsyncWaitHandle=$stuck}}
        }
        $stalled = @{Jobs=$jobs;Stop=$sessionStop;Lock=$mailboxLock}
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Stop-AgentChatSession $stalled -WorkerExiting
        Check (($stalled.UnfinishedRoles -join ',') -eq 'transport,board,tray') 'Missing blocked chat roles'
        Check ($clock.Elapsed.TotalSeconds -lt 12) 'Chat roles used independent shutdown deadlines'
        Check ($sessionStop.WaitOne(0) -and $mailboxLock.CanWrite) 'Released resources still used by blocked jobs'
    } finally { $stuck.Dispose(); $sessionStop.Dispose(); $mailboxLock.Dispose() }
    Initialize-ChatMailbox $root
    $ctx = @{Client='01020304';Seq=0L}
    $key = Get-ChatSecret $root '112233' $ctx.Client -Create
    $hex = [BitConverter]::ToString($key).Replace('-','')
    [IO.File]::WriteAllText("$root/fixture.key",$hex)
    Mode idle
    $fixture = Join-Path $PSScriptRoot 'test_chat_relay_fixture.py'
    $proc = Start-Process python -ArgumentList ('"' + $fixture + '" "' + $root + '"') -WindowStyle Hidden -PassThru
    $deadline = [datetime]::UtcNow.AddSeconds(8)
    while (-not [IO.File]::Exists("$root/port")) {
        if ($proc.HasExited -or [datetime]::UtcNow -gt $deadline) { throw 'Fixture startup failed' }
        Start-Sleep -Milliseconds 30
    }
    $ep = "$root/endpoint.json"
    @{Host='127.0.0.1';HttpPort=[int][IO.File]::ReadAllText("$root/port");Account='53197668';Device='112233'} | ConvertTo-Json | Set-Content -Encoding UTF8 $ep
    # Fault injection at the pinned-peer API boundary. HTTP still uses the real signed fixture.
    $peerId = 'AABBCCDD'
    $pin = '1' * 64
    $ctx.Peer = @{Pin=('0' * 64)}
    $ctx.Peer | Add-Member ScriptMethod RestoreRoute { param($id,$pin,$address)
        $script:restoredRoute = "$id/$pin/$address"
    }
    $ctx.Name = 'Sender'
    $sent = @{}
    $script:loseReceipt = $false
    function Candidate($id,$name,$pin) {
        [pscustomobject]@{id=$id;name=$name;pin=$pin;address='127.0.0.2'}
    }
    $desk = Candidate $peerId 'Workshop north' $pin
    $script:advertised = @($desk)
    function Get-ChatPeerCandidates($runtime) { $script:advertised }
    $script:peerOnline = $true
    function Get-ChatPeerRoster($runtime) { [pscustomobject]@{id=$peerId;name='Desk';online=$script:peerOnline;address='127.0.0.2'} }
    function Set-ChatPeerTrust($runtime,$id,$name,$fingerprint) { Check ($fingerprint -ceq $pin) 'Wrong applied pin' }
    function Remove-ChatPeerTrust($runtime,$id) {}
    function Send-ChatPeerMessage($runtime,$to,$uuid,$text) {
        Check ($to -ceq $peerId -and [string]::Equals($text,$fixtureText,[StringComparison]::Ordinal)) 'Wrong peer or body'
        $sent[$uuid] = 1 + [int]$sent[$uuid]
        if ($script:loseReceipt) { throw 'Lost receipt' }
        $uuid
    }
    function Cycle { Invoke-ChatCycle $root $ep $ctx }
    function Journal($id) { Read-ChatObject "$root/deliveries/$id.json" }
    function RetryNow($id) {
        foreach ($folder in 'deliveries','board-attempts') {
            $path = "$root/$folder/$id.json"
            if ([IO.File]::Exists($path)) {
                $rec = Read-ChatObject $path
                foreach ($target in $rec.targets) { $target.retry = 0L }
                Write-ChatObject $path $rec
            }
        }
    }
    function Calls { if ([IO.File]::Exists("$root/calls")) { (Get-Content "$root/calls") -join ',' } else { '' } }
    Cycle
    $snapshot = Read-ChatObject "$root/roster.json"
    Check ($snapshot.self_fingerprint -ceq $ctx.Peer.Pin -and $snapshot.candidates[0].fingerprint -ceq $pin) 'Missing verification metadata'
    Check ($snapshot.agents.id -cnotcontains $peerId) 'Unverified advertisement enabled'
    $ctx.Peer.PhysicalLanCandidatesOnly = $true
    $other = 'AABBCCEE'
    $secondPin = '2' * 64
    $script:advertised = @($desk; (Candidate $peerId 'Another desk' $secondPin))
    Cycle
    Check (-not [IO.File]::Exists("$root/trusted/$peerId.json")) 'Duplicate ID adopted'
    $script:advertised = @($desk; (Candidate $other 'Other' $pin);
        (Candidate $ctx.Client 'Self ID' $secondPin); (Candidate 'DEADBEEF' 'Self pin' $ctx.Peer.Pin))
    Cycle
    Check (@(Get-ChildItem "$root/trusted/*.json").Count -eq 0) 'Duplicate or self identity adopted'
    $script:advertised = @($desk)
    Cycle
    $path = "$root/trusted/$peerId.json"
    $saved = Read-ChatObject $path
    Check ($saved.name -ceq $desk.name -and $saved.id -ceq $peerId -and $saved.fingerprint -ceq $pin -and
        $ctx.Applied[$peerId].fingerprint -ceq $pin) 'First-cycle adoption failed'
    [IO.File]::Move($path,"$path.revoked")
    Cycle
    Cycle
    Check (-not [IO.File]::Exists($path) -and -not $ctx.Applied.ContainsKey($peerId) -and
        [IO.File]::Exists("$path.revoked")) 'Revoked ID automatically re-paired'
    $script:advertised = @((Candidate $peerId 'Replacement desk' $secondPin))
    Cycle
    Check (-not [IO.File]::Exists($path)) 'Revoked ID adopted with a different key'
    # The manual UI publishes this schema with a create-only rename.
    Write-ChatObject $path @{id=$peerId;name=$desk.name;fingerprint=$pin}
    Cycle
    Check ($ctx.Applied[$peerId].fingerprint -ceq $pin -and [IO.File]::Exists("$path.revoked")) 'Manual reapproval blocked'
    [IO.File]::Delete("$path.revoked")
    $original = [IO.File]::ReadAllText($path)
    foreach ($changed in @((Candidate $peerId 'Renamed' $pin); (Candidate $peerId $desk.name $secondPin);
        (Candidate $other 'Reused pin' $pin))) {
        $script:advertised = @($changed)
        Cycle
        Check ([IO.File]::ReadAllText($path) -ceq $original -and -not [IO.File]::Exists("$root/trusted/$other.json")) 'Rebound saved identity'
    }
    # A conflicting manual record must never win by directory enumeration order.
    Write-ChatObject "$root/trusted/$other.json" @{id=$other;name='Manual';fingerprint=$pin}
    Cycle
    Check ($ctx.Applied.Count -eq 0 -and $ctx.Bindings.Count -eq 0) 'Conflicting stored pin applied'
    [IO.File]::Delete("$root/trusted/$other.json")
    $script:advertised = @($desk)
    Cycle
    # Competing publishers must leave one complete record with the winner's exact pin.
    $writers = @()
    try {
        foreach ($racePin in @($secondPin,('3' * 64))) {
            $shell = [PowerShell]::Create()
            [void]$shell.AddScript({
                param($dir,$mailbox,$id,$pin)
                $ErrorActionPreference = 'Stop'
                . (Join-Path $dir 'agent_update.ps1')
                . (Join-Path $dir 'agent_chat_ipc.ps1')
                New-ChatTrustBinding "$mailbox/trusted" @{id=$id;name=$pin.Substring(0,1);fingerprint=$pin}
            }).AddArgument($PSScriptRoot).AddArgument($root).AddArgument($other).AddArgument($racePin)
            $writers += @{Shell=$shell;Task=$shell.BeginInvoke()}
        }
        foreach ($writer in $writers) {
            [void]$writer.Shell.EndInvoke($writer.Task)
            Check (-not $writer.Shell.HadErrors) 'Concurrent trust writer failed'
        }
        $winner = Read-ChatObject "$root/trusted/$other.json"
        Check ($winner.id -ceq $other -and $winner.name -cin @('2','3') -and
            $winner.fingerprint -ceq ($winner.name * 64) -and
            @(Get-ChildItem "$root/trusted/*.tmp").Count -eq 0) 'Incomplete race winner'
    } finally { foreach ($writer in $writers) { $writer.Shell.Dispose() } }
    [IO.File]::Delete("$root/trusted/$other.json")
    $stamp = [IO.File]::GetLastWriteTimeUtc("$root/roster.json")
    Cycle
    Check ((Calls) -ceq '' -and [IO.File]::GetLastWriteTimeUtc("$root/roster.json") -eq $stamp) 'Idle HTTP or roster churn'

    # No endpoint or board key is required to send directly.
    [IO.File]::Move($ep,"$ep.off")
    $id = [guid]::NewGuid().ToString()
    Queue $id @($peerId)
    Cycle
    Check ($sent[$id] -eq 1 -and -not [IO.File]::Exists("$root/outbox/$id.json") -and (Calls) -ceq '') 'Controller-free delivery failed'
    Check ((Journal $id).text -ceq $fixtureText) 'Successful cleanup lost the journal body'
    $mixed = [guid]::NewGuid().ToString()
    Queue $mixed @('board',$peerId)
    Cycle
    $rec = Journal $mixed
    Check ($sent[$mixed] -eq 1 -and $rec.targets[0].state -ceq 'pending' -and $rec.targets[1].state -ceq 'delivered') 'Mixed selection lost'
    Check ((Read-ChatObject "$root/outbox/$mixed.json").recipient_ids.Count -eq 2) 'Original selections changed'
    [IO.File]::Move("$ep.off",$ep)
    RetryNow $mixed
    Cycle
    Check ($sent[$mixed] -eq 1 -and (Calls) -ceq 'state,send' -and -not [IO.File]::Exists("$root/outbox/$mixed.json")) 'Board recovery duplicated peer or ignored receipt'

    # Retry after a lost peer receipt keeps the UUID, across a fresh worker context.
    $id = [guid]::NewGuid().ToString()
    Queue $id @($peerId)
    $script:loseReceipt = $true
    Cycle
    Check ((Journal $id).targets[0].state -ceq 'pending') 'Uncertain peer send lost'
    $oldRecord = Journal $id
    $oldRecord.PSObject.Properties.Remove('text')
    Write-ChatObject "$root/deliveries/$id.json" $oldRecord
    $ctx = @{Client=$ctx.Client;Name=$ctx.Name;Peer=$ctx.Peer;Seq=0L}
    $script:loseReceipt = $false
    RetryNow $id
    Cycle
    Check ($script:restoredRoute -ceq "$peerId/$pin/127.0.0.2") 'Pinned address not restored after transport restart'
    Check ($sent[$id] -eq 2 -and (Journal $id).targets[0].state -ceq 'delivered') 'Restart retry failed'
    Check ((Journal $id).text -ceq $fixtureText) 'Existing queued delivery lost its body during upgrade'

    $legacy = [guid]::NewGuid().ToString()
    Queue $legacy @($peerId,'board')
    Write-ChatObject "$root/attempts/$legacy.json" @{boot='0123456789abcdef';digest='old';started=1}
    Cycle
    Check ([IO.File]::Exists("$root/failed/$legacy.json") -and [IO.File]::Exists("$root/attempts/$legacy.json") -and
        -not $sent.ContainsKey($legacy) -and (Calls) -ceq 'state,send' -and (Journal $legacy).targets.state -notcontains 'pending') 'Replayed old relay attempt'

    $id = [guid]::NewGuid().ToString()
    Queue $id @('board')
    Mode unsigned
    Cycle
    Check ((Journal $id).targets[0].state -ceq 'pending') 'Unsigned receipt accepted'
    Mode reboot
    RetryNow $id
    Cycle
    Check ((Journal $id).targets[0].state -ceq 'uncertain' -and (Calls) -ceq 'state,send,state,send,state') 'Replayed uncertain board send after reboot'
    Request-ChatRecipientRetry $root $id board
    Cycle
    Check ((Journal $id).targets[0].state -ceq 'delivered' -and (Calls) -ceq 'state,send,state,send,state,state,send') 'Explicit retry used the stale board attempt'
    $setting = Join-Path $root 'board-text-speed.txt'
    foreach ($invalid in '49','401','-1','50.5','fast','') {
        [IO.File]::WriteAllText($setting,$invalid)
        Check ((Get-ChatBoardSetting $root 'board-text-speed.txt' 50 400 100) -eq 100) "Wrong speed fallback for '$invalid'"
    }
    [IO.File]::WriteAllText($setting,'400')
    $id = [guid]::NewGuid().ToString()
    Queue $id @('board')
    Mode speed-unsigned
    $ctx.BoardSpeedBoot = $null
    Cycle
    $path = "$root/board-attempts/$id.json"
    $first = (Read-ChatObject $path).targets[0]
    Check ($first.text_speed -eq 400 -and !$first.started -and (Calls).EndsWith('state,roster')) 'Accepted unsigned speed capability'
    [IO.File]::WriteAllText($setting,'50')
    Mode speed-lost
    RetryNow $id
    Cycle
    Check ((Read-ChatObject $path).targets[0].started -and (Calls).EndsWith('state,roster,send')) 'Speed-capable send missing'
    Mode speed-400
    RetryNow $id
    $ctx = @{Client=$ctx.Client;Name=$ctx.Name;Peer=$ctx.Peer;Seq=0L}
    Cycle
    $retried = (Read-ChatObject $path).targets[0]
    Check ((Journal $id).targets[0].state -ceq 'delivered' -and $retried.text_speed -eq 400 -and
        $retried.board_to -ceq 'board@400' -and (Calls).EndsWith('state,send')) 'Restart changed signed speed'
    $id = [guid]::NewGuid().ToString()
    Queue $id @('board')
    Mode speed-50
    Cycle
    Check ((Journal $id).targets[0].state -ceq 'delivered' -and (Calls).EndsWith('state,roster,send')) '50% send failed'
    Mode reboot
    $id = [guid]::NewGuid().ToString()
    Queue $id @('board')
    Cycle
    Check ((Journal $id).targets[0].state -ceq 'delivered' -and (Calls).EndsWith('state,roster,send')) 'Old board received an extended recipient'
    [IO.File]::Delete($setting)
    $self = [guid]::NewGuid().ToString()
    Queue $self @($ctx.Client)
    Cycle
    Check ([IO.File]::Exists("$root/failed/$self.json")) 'Self delivery accepted'
    $script:peerOnline = $false
    $expired = [guid]::NewGuid().ToString()
    Queue $expired @($peerId)
    Cycle
    $rec = Journal $expired
    Check ($rec.targets[0].started -eq 0 -and $rec.targets[0].state -ceq 'pending') 'Offline draft lost before its deadline'
    $rec.queued -= 86401
    Write-ChatObject "$root/deliveries/$expired.json" $rec
    Cycle
    Check ((Journal $expired).targets[0].state -ceq 'failed' -and [IO.File]::Exists("$root/failed/$expired.json")) 'Offline draft never expired'
    $local = Join-Path $root 'session'
    $localId = [guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant()
    Import-Module Microsoft.PowerShell.Security -ErrorAction Stop
    $subject = "CN=Codex-LAN-Peer-v1-$localId"
    Check (-not (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq $subject)) 'Fixture ID already in use'
    $probe = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([IPAddress]::Loopback,0))
    $port = $probe.Client.LocalEndPoint.Port
    $probe.Dispose()
    $session = $null
    try {
        $session = Start-AgentChatSession $PSScriptRoot "$local/missing.json" $localId $local 'Fixture desk' @{
            BindAddress='127.0.0.1';DiscoveryAddress='127.0.0.2';DiscoveryPort=$port;TcpPort=0
        } -LogPath "$local/agent.log"
        $deadline = [datetime]::UtcNow.AddSeconds(25)
        do {
            foreach ($job in $session.Jobs) { Check (-not $job.Task.IsCompleted) 'Chat runspace exited early' }
            # The worker replaces the roster atomically; a read can race the replacement.
            try { $live = Read-ChatObject "$local/roster.json" } catch [IO.IOException] { $live = $null }
            if ($live.self_fingerprint -cmatch '\A[0-9A-F]{64}\z') { break }
            Start-Sleep -Milliseconds 150
        } while ([datetime]::UtcNow -lt $deadline)
        Check ($live.self_fingerprint -cmatch '\A[0-9A-F]{64}\z' -and $live.agents.id -ccontains $localId) 'Peer runtime did not start'
        # Diagnostics wiring inside the real session runspaces.
        $deadline = [datetime]::UtcNow.AddSeconds(25)
        do {
            $diag = $null; $net = $null
            try { $diag = Read-ChatDiagnosticFile "$local/diagnostics.json"; $net = Read-ChatDiagnosticFile "$local/network-check.json" } catch { }
            if ($diag -and $diag.runtime.running -and $net) { break }
            Start-Sleep -Milliseconds 200
        } while ([datetime]::UtcNow -lt $deadline)
        Check ($diag -and $diag.runtime.running -and $diag.self_id -ceq $localId -and $diag.runtime.bind -eq '127.0.0.1') 'Session did not publish diagnostics'
        Check ($net -and $net.checked_utc -and $null -ne $net.firewall) 'Session did not probe network and firewall'
        Check (-not [IO.File]::Exists("$local/board-roster.json")) 'Idle session requested the board roster'
        Check ([IO.File]::Exists("$local/agent.log") -eq $false -or -not ((Get-Content "$local/agent.log") -match 'failed to start')) 'Unexpected chat start failure log'
        # A paired session asks the signed relay for its roster once at startup with the report closed.
        Mode idle
        $paired = Join-Path $root 'paired'
        Initialize-ChatMailbox $paired
        foreach ($name in "chat-key-112233-$($ctx.Client).bin","sequence-112233-$($ctx.Client).json") {
            if ([IO.File]::Exists("$root/$name")) { [IO.File]::Copy("$root/$name","$paired/$name") }
        }
        $pairedSubject = "CN=Codex-LAN-Peer-v1-$($ctx.Client)"
        Check (-not (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq $pairedSubject)) 'Paired fixture ID already in use'
        $probe = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([IPAddress]::Loopback,0))
        $pairedPort = $probe.Client.LocalEndPoint.Port
        $probe.Dispose()
        $pairedSession = $null
        try {
            [IO.File]::WriteAllText("$root/calls",'')
            $pairedSession = Start-AgentChatSession $PSScriptRoot $ep $ctx.Client $paired 'Paired desk' @{
                BindAddress='127.0.0.1';DiscoveryAddress='127.0.0.2';DiscoveryPort=$pairedPort;TcpPort=0
            }
            $deadline = [datetime]::UtcNow.AddSeconds(15)
            do {
                $boardRoster = Read-ChatDiagnosticFile "$paired/board-roster.json"
                if ($boardRoster) { break }
                Start-Sleep -Milliseconds 200
            } while ([datetime]::UtcNow -lt $deadline)
            Check ($boardRoster.status -ceq 'ok' -and (@($boardRoster.agents).id -join ',') -ceq 'AABBCCDD') "Background check did not fetch the board roster: $($boardRoster.status) $($boardRoster.error)"
            Check (@((Calls) -split ',' | Where-Object { $_ -ceq 'roster' }).Count -eq 1) "Expected exactly one roster call: $(Calls)"
        } finally {
            if ($pairedSession) { Stop-AgentChatSession $pairedSession }
            foreach ($cert in (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq $pairedSubject)) {
                Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $cert.Thumbprint) -DeleteKey
            }
        }
    } finally {
        if ($session) { Stop-AgentChatSession $session }
        foreach ($cert in (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq $subject)) {
            Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $cert.Thumbprint) -DeleteKey
        }
    }
    foreach ($job in $session.Jobs) {
        Check ($job.Space.RunspaceStateInfo.State -eq 'Closed' -and -not $job.Failure) "Failed to close $($job.Role)"
    }
    'PASS: LAN trust adoption, pin conflicts, revocation, manual reapproval, concurrent publication, independent delivery, mixed recipients, throttled board verification, pinned roster, restart retry, legacy migration, board reboot and runspace lifecycle'
} finally {
    if ($proc) { if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }; $proc.Dispose() }
    if ([IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($root) -match '^chat-fixture-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}
