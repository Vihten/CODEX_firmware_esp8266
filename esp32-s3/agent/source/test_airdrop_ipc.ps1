#requires -Version 5.1
param([switch]$LargeManifest)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')

function Check($condition,$message) { if (!$condition) { throw $message } }
function Read-Target($recipient) {
    (Read-ChatObject $journal).targets | Where-Object id -ceq $recipient
}
function Fail-Send($recipient,$reason) {
    $failure = [IO.IOException]::new('fixture transport')
    $failure.Data['ChatFileReason'] = $reason
    $wire.Tasks[$recipient].SetException($failure)
}
function New-FixtureContext {
    $ctx = @{Peer=$wire;Client='FFFFFFFF';Name='Sender';Transport=@{};Online=@{}}
    Sync-ChatTrust $root $ctx
    Publish-ChatRoster $root $ctx $endpoint
    $ctx
}
function New-FixtureBatch([string[]]$recipients) {
    $script:id = [guid]::NewGuid().ToString()
    $script:journal = Join-Path $root "deliveries/$id.json"
    $script:pause = Join-Path $root "airdrop-pause-$id-$first"
    $script:manifest = Join-Path $root "attempts/$id.manifest"
    $msg = @{id=$id;recipient_ids=$recipients;text='';sources=$refs}
    Write-ChatSourceManifest $root $msg (Get-ChatDraftDigest $msg)
    Write-ChatObject "$root/outbox/$id.json" $msg
}

$fixture = Join-Path ([IO.Path]::GetTempPath()) ('airdrop-ipc-'+[guid]::NewGuid().ToString('N'))
$root = Join-Path $fixture 'mailbox'
$endpoint = Join-Path $fixture 'absent.json'
$first = 'ABCD0001'
$second = 'ABCD0002'
$a = [pscustomobject]@{id=$first;name='One';pin=('A'*64);online=$true;transfer_status='ready'}
$b = [pscustomobject]@{id=$second;name='Two';pin=('B'*64);online=$true}
$wire = [pscustomobject]@{Pin=('C'*64);PhysicalLanCandidatesOnly=$true;Rows=@($a);Discovered=@($b)
    Tasks=@{};Starts=@();Cancels=@();Progress=@();Delay=$false}
$wire | Add-Member ScriptMethod Roster { $this.Rows }
$wire | Add-Member ScriptMethod Candidates { $this.Discovered }
$wire | Add-Member ScriptMethod Trust { param($who,$name,$pin) }
$wire | Add-Member ScriptMethod Remove { param($who) }
$wire | Add-Member ScriptMethod File2Progress { $this.Progress }
$wire | Add-Member ScriptMethod StartFile2 {
    param($recipient,$uuid,$json,$caption,$generation)
    $this.Starts += "$uuid.$recipient.$generation"
    $this.Tasks[$recipient] = [Threading.Tasks.TaskCompletionSource[string]]::new()
    $this.Tasks[$recipient].Task
}
$wire | Add-Member ScriptMethod CancelFile2 {
    param($uuid,$recipient)
    $this.Cancels += "$uuid.$recipient"
    if (!$this.Delay) { $this.Tasks[$recipient].SetCanceled() }
}
try {
    Initialize-ChatMailbox $root
    $knownOnly = Join-Path $root 'airdrop-known-only'
    [IO.File]::WriteAllText($knownOnly,'')
    Write-ChatObject "$root/trusted/$first.json" @{id=$first;name=$a.name;fingerprint=$a.pin}
    $ctx = New-FixtureContext
    Check ($ctx.Applied.Count -eq 1 -and $ctx.Applied[$first].fingerprint -ceq $a.pin -and
        ![IO.File]::Exists("$root/trusted/$second.json")) 'Known-only changed an existing pin or admitted a new peer'
    [IO.File]::Delete($knownOnly)
    Sync-ChatTrust $root $ctx
    Check ($ctx.Applied[$second].fingerprint -ceq $b.pin) 'Automatic discovery did not recover'
    $wire.Discovered = @()
    $wire.Rows = @($a,$b)
    [IO.File]::WriteAllText($knownOnly,'')
    $ctx = New-FixtureContext
    $roster = Read-ChatObject "$root/roster.json"
    Check ($roster.agents[1].transfer_status -ceq 'ready' -and $roster.agents[2].transfer_status -ceq 'unknown') 'Unexpected authenticated/legacy status'
    $a.transfer_status = 'blocked'
    $b.online = $false
    Publish-ChatRoster $root $ctx $endpoint
    $roster = Read-ChatObject "$root/roster.json"
    Check ($roster.agents[1].transfer_status -ceq 'blocked' -and $roster.agents[2].transfer_status -ceq 'offline') 'Failed to publish blocked/offline'
    $a.pin = 'D'*64
    $a.transfer_status = 'ready'
    Publish-ChatRoster $root $ctx $endpoint
    Check ((Read-ChatObject "$root/roster.json").agents[1].transfer_status -ceq 'unknown') 'Readiness crossed a pin change'
    $a.pin = 'A'*64
    $b.online = $true
    $ctx = New-FixtureContext
    $source = Join-Path $fixture 'sample.txt'
    [IO.File]::WriteAllText($source,'0123456789')
    $refs = @(New-ChatSourceReferences $root @(@{Path=$source;Name='sample.txt';Kind='file'}))

    New-FixtureBatch @($first,$second)
    $original = [IO.File]::ReadAllText($manifest)
    Send-ChatOutbox $root $ctx
    $wire.Progress = @([pscustomobject]@{id=$id;recipient_id=$first;completed=6;total=10;bytes_per_second=8;phase='sending'})
    [IO.File]::WriteAllText($pause,'')
    Send-ChatOutbox $root $ctx
    $wire.Progress = @()
    $t = Read-Target $first
    Check ($wire.Cancels.Count -eq 1 -and $wire.Cancels[0] -ceq "$id.$first" -and $ctx.TransferJobs.Count -eq 1) 'Wrong transfer interrupted'
    Check ($t.state -ceq 'pending' -and $t.file_phase -ceq 'paused' -and $t.file_bytes -eq 6 -and
        $t.bytes_per_second -eq 0 -and !$t.file_error -and !(Test-ChatRetryState $t)) 'Pause lost progress or became a failure'
    $wire.Tasks[$second].SetResult($id)
    Send-ChatOutbox $root $ctx
    Check ((Read-Target $second).state -ceq 'delivered') 'Pause blocked the other recipient'
    $ctx = New-FixtureContext
    Send-ChatOutbox $root $ctx
    Check ($wire.Starts.Count -eq 2 -and (Read-Target $first).file_phase -ceq 'paused') 'Restart lost pause'
    $a.online = $false
    $a.transfer_status = 'offline'
    [IO.File]::Delete($pause)
    $ctx = New-FixtureContext
    Send-ChatOutbox $root $ctx
    $t = Read-Target $first
    Check ($t.file_phase -ceq 'waiting' -and $t.file_error -ceq 'peer-offline' -and $t.file_bytes -eq 6) 'Offline resume lost progress'
    $a.online = $true
    $a.transfer_status = 'ready'
    $ctx = New-FixtureContext
    Send-ChatOutbox $root $ctx
    Check ($wire.Starts.Count -eq 3 -and $wire.Starts[-1] -ceq "$id.$first.0" -and
        [IO.File]::ReadAllText($manifest) -ceq $original) 'Resume changed UUID, generation or manifest'

    # The marker may disappear before the transport reports cancellation.
    $wire.Delay = $true
    [IO.File]::WriteAllText($pause,'')
    Send-ChatOutbox $root $ctx
    Send-ChatOutbox $root $ctx
    [IO.File]::Delete($pause)
    Fail-Send $first 'cancelled'
    Send-ChatOutbox $root $ctx
    Send-ChatOutbox $root $ctx
    Check ($wire.Starts.Count -eq 4 -and $wire.Cancels.Count -eq 2 -and !(Read-Target $first).file_error) 'Delayed cancellation caused a retry storm or failed the transfer'
    [IO.File]::WriteAllText($pause,'')
    Send-ChatOutbox $root $ctx
    $wire.Tasks[$first].SetResult($id)
    Send-ChatOutbox $root $ctx
    Check ((Read-Target $first).state -ceq 'delivered' -and ![IO.File]::Exists($pause)) 'A late receipt lost to pause'

    $wire.Delay = $false
    New-FixtureBatch @($first)
    [IO.File]::WriteAllText($pause,'')
    Send-ChatOutbox $root $ctx
    Check ($wire.Starts.Count -eq 4 -and (Read-Target $first).file_phase -ceq 'paused') 'Paused queue started a send'
    Request-ChatRecipientCancel $root $id $first
    Send-ChatOutbox $root $ctx
    Check ((Read-Target $first).state -ceq 'cancelled' -and ![IO.File]::Exists($pause) -and [IO.File]::Exists($manifest)) 'Cancel did not supersede pause'
    Request-ChatRecipientRetry $root $id $first
    Send-ChatOutbox $root $ctx
    Check ($wire.Starts[-1] -ceq "$id.$first.1") 'Explicit retry did not start after cancellation'
    Fail-Send $first 'remote-dnd'
    Send-ChatOutbox $root $ctx
    $t = Read-Target $first
    Check ($t.state -ceq 'pending' -and $t.file_error -ceq 'remote-dnd' -and
        $t.retry -gt [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()+50) 'DND needs durable, delayed retry'
    Request-ChatRecipientRetry $root $id $first
    [IO.File]::WriteAllText($pause,'')
    Send-ChatOutbox $root $ctx
    Check ((Read-Target $first).generation -eq 1 -and (Read-Target $first).file_phase -ceq 'paused') 'Queued retry bypassed pause'
    [IO.File]::Delete($pause)
    Send-ChatOutbox $root $ctx
    Fail-Send $first 'legacy-manifest'
    Send-ChatOutbox $root $ctx
    $t = Read-Target $first
    Check ($t.state -ceq 'failed' -and $t.file_error -ceq 'legacy-manifest' -and (Test-ChatRetryState $t) -and
        [IO.File]::Exists("$root/failed/$id.json")) 'Legacy rejection should permit retry after upgrade'

    # Once the receiver may have committed the file, cancellation must not
    # imply that the peer definitely did not receive it.
    New-FixtureBatch @($first)
    Send-ChatOutbox $root $ctx
    Fail-Send $first 'receipt-lost'
    [IO.File]::WriteAllText($pause,'')
    Send-ChatOutbox $root $ctx
    Request-ChatRecipientCancel $root $id $first
    Send-ChatOutbox $root $ctx
    Check ((Read-Target $first).state -ceq 'uncertain' -and ![IO.File]::Exists($pause)) 'Pause erased an ambiguous receipt'

    # Known-only prevents new discovery, while a verified renewal still advances
    # the saved pin. It must never silently retarget a previously paused send.
    New-FixtureBatch @($first)
    [IO.File]::WriteAllText($pause,'')
    Send-ChatOutbox $root $ctx
    $expires = [DateTime]::UtcNow.AddDays(30).Ticks
    $cert = '45'*32
    Write-ChatObject "$root/trusted/$first.json" @{id=$first;name=$a.name;fingerprint=$a.pin;certificate_key=$cert;certificate_expires=$expires}
    Sync-ChatTrust $root $ctx
    $a.online = $false
    $wire | Add-Member ScriptMethod Observations {
        [pscustomobject]@{id=$first;name='One';age_ms=1;reason='key-changed';replacement_pin=('D'*64)
            certificate_key=$cert;certificate_expires=($expires+1)}
    }
    Update-ChatCertificateContinuity $root $ctx
    Sync-ChatTrust $root $ctx
    Check ($ctx.Bindings[$first].fingerprint -ceq ('D'*64)) 'Known-only blocked verified renewal'
    Send-ChatOutbox $root $ctx
    $t = Read-Target $first
    Check ($t.state -ceq 'failed' -and $t.file_error -ceq 'binding-changed' -and $t.pin -ceq $a.pin -and
        ![IO.File]::Exists($pause)) 'Paused transfer ignored the original recipient pin'

    try {
        Write-ChatSourceManifest $root @{id=$id;sources=($refs*32769)} 'oversized'
        throw 'Accepted more than 32768 entries'
    } catch { if ($_.Exception.Message -cne 'Attachment contains too many entries') { throw } }
    if ($LargeManifest) {
        # Different aliases of one read-only fixture file exercise both legacy
        # limits without creating thousands of files or touching the network.
        $many = @(foreach ($n in 1..5000) {
            @{Path=$source;Name=(('界'*110)+$n);Kind='file';mtime=$refs[0].mtime;size=10L}
        })
        $batch = [guid]::NewGuid().ToString()
        Write-ChatSourceManifest $root @{id=$batch;sources=$many} 'large'
        $saved = Read-ChatObject "$root/attempts/$batch.manifest" 32MB
        Check ($saved.root_sizes.Count -eq 5000 -and $chatUtf8.GetByteCount($saved.manifest) -gt 2MB) 'Large UTF-8 manifest was truncated'
    }
    'PASS AirDrop trust, roster readiness, durable independent pause, resume, cancel, late receipt and peer refusal'
} finally {
    $full = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($full) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -cmatch '^airdrop-ipc-[0-9a-f]{32}$' -and [IO.Directory]::Exists($full)) {
        [IO.Directory]::Delete($full,$true)
    }
}
