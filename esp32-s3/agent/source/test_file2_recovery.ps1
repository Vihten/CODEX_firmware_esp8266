#requires -Version 5.1
# Run in a fresh Windows PowerShell process. All traffic is between loopback peers.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_ipc.ps1')

function Check($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Wait-Fixture([string]$Label, [scriptblock]$Condition, [switch]$Pump) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($Pump) { Send-ChatOutbox $mailbox $context }
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 20
    } while ($clock.Elapsed.TotalSeconds -lt 90)
    $journal = "$mailbox\deliveries\$batch.json"
    $detail = if ([IO.File]::Exists($journal)) { [IO.File]::ReadAllText($journal) }
    throw "Timed out waiting for $Label. $detail"
}

function Start-FixturePeer([int]$Index) {
    $destination = if ($Index -eq 0) { $addresses[1] } else { $addresses[0] }
    Start-ChatPeerRuntime "$root\peer$Index" $ids[$Index] "Fixture $Index" -BindAddress $addresses[$Index] `
        -DiscoveryAddress $destination -DiscoveryPort $port -TcpPort 0 -DownloadsDirectory "$root\downloads$Index"
}

function Connect-FixturePeers {
    $peers[0].EnableFile3=$false
    $context.Bindings = @{}
    $context.Online = @{}
    foreach ($index in 1,2) {
        $id = $ids[$index]
        Set-ChatPeerTrust $peers[0] $id "Fixture $index" $peers[$index].Pin
        Set-ChatPeerTrust $peers[$index] $ids[0] 'Fixture 0' $peers[0].Pin
        $context.Bindings[$id] = @{name="Fixture $index";fingerprint=$peers[$index].Pin}
    }
    Wait-Fixture 'both FILE2 peers to be discovered' {
        @($peers[0].Roster() | Where-Object { $_.online -and $_.file2_capable }).Count -eq 2
    }
    foreach ($id in $ids[1..2]) { $context.Online[$id] = $true }
}

function Get-Target([int]$Index) {
    (Read-ChatObject "$mailbox\deliveries\$batch.json").targets | Where-Object id -ceq $ids[$Index]
}

function Get-ReceivedBytes([int]$Index) {
    $progress = $peers[$Index].File2Progress() | Where-Object id -ceq $batch
    [long]$progress.completed
}

function Test-ReceiverSpace($Receiver) {
    # The real volume is queried. Only the requested byte count is synthetic.
    $directory = [IO.Directory]::CreateDirectory("$root\space-check").FullName
    $reserve = $Receiver.GetType().GetMethod('ReserveSpace',[Reflection.BindingFlags]'Instance,NonPublic')
    $transfer = [Activator]::CreateInstance($reserve.GetParameters()[0].ParameterType,$true)
    $reason = $null
    try { $null = $reserve.Invoke($Receiver,@($transfer,$directory,[long]::MaxValue)) }
    catch { $reason = $_.Exception.GetBaseException().Data['ChatFileReason'] }
    Check ($reason -ceq 'remote-space') "Oversized reservation returned '$reason', expected remote-space"
    Check ([IO.Directory]::GetFileSystemEntries($directory).Length -eq 0) 'Space check created payload files'
    'PASS receiver rejected Int64.MaxValue with remote-space'
}

function Test-ReceiverIdle($Receiver) {
    # A paced TLS client lets the production receiver own its real socket timer.
    $id = [guid]::NewGuid().ToString()
    $cert = Get-ChatPeerCertificate $ids[0]
    $client = [Net.Sockets.TcpClient]::new([Net.IPEndPoint]::new([ipaddress]$addresses[0],0))
    try {
        $client.Connect($addresses[1],$Receiver.TcpPort)
        $tls = [Net.Security.SslStream]::new($client.GetStream(),$false,{
            param($sender,$remote,$chain,$errors)
            $hash = [Security.Cryptography.SHA256]::Create()
            try { return [BitConverter]::ToString($hash.ComputeHash($remote.GetRawCertData())).Replace('-','') -ceq $Receiver.Pin }
            finally { $hash.Dispose() }
        },{ return $cert })
        try {
            $tls.ReadTimeout = 10000
            $tls.WriteTimeout = 10000
            $certs = [Security.Cryptography.X509Certificates.X509CertificateCollection]::new()
            [void]$certs.Add($cert)
            $tls.AuthenticateAsClient('fixture',$certs,[Security.Authentication.SslProtocols]::Tls12,$false)
            $flags = [Reflection.BindingFlags]'Static,NonPublic'
            $frame = $Receiver.GetType().GetMethod('Frame',$flags)
            $readFrame = $Receiver.GetType().GetMethod('ReadFrame',$flags)
            $block = [byte[]]::new(65536)
            $manifest = ConvertTo-Json -Compress -InputObject @(@{name='paced.bin';directory=$false;size=(3 * $block.Length);mtime=0})
            $data = [Text.Encoding]::UTF8.GetBytes($manifest)
            $name = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('Fixture 0'))
            $fields = [string[]]@('LFPEER1','FILE2',$ids[0],$ids[1],$id,$name,'',"$($data.Length)")
            $null = $frame.Invoke($null,@($tls,$fields))
            $tls.Write($data,0,$data.Length)
            Check (($readFrame.Invoke($null,@($tls)) -join '|') -ceq 'READY') 'Paced fixture did not get READY'
            Check (($readFrame.Invoke($null,@($tls)) -join '|') -ceq 'OFFSET|0') 'Paced fixture did not start at zero'
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $tls.Write($block,0,$block.Length)
            Wait-Fixture 'first paced block' { ($Receiver.File2Progress() | Where-Object id -ceq $id).completed -eq $block.Length }
            Start-Sleep -Seconds 12
            $lastWrite = $clock.Elapsed.TotalSeconds
            $tls.Write($block,0,$block.Length)
            Wait-Fixture 'second paced block' { ($Receiver.File2Progress() | Where-Object id -ceq $id).completed -eq (2 * $block.Length) }
            $lastObserved = $clock.Elapsed.TotalSeconds
            Check ($lastObserved -lt 25) 'Host delay prevented watchdog timing measurement'

            # Leave the third block pending. Observe the connection until the receiver closes it.
            # An unreset 30-second timer expires around t=30 instead of t=42.
            $disconnect = $tls.BeginRead([byte[]]::new(1),0,1,$null,$null)
            try {
                Check (!$disconnect.AsyncWaitHandle.WaitOne([int][Math]::Ceiling((32 - $lastObserved)*1000))) 'Receiver closed at the original wall deadline'
                Check (($Receiver.File2Progress() | Where-Object id -ceq $id).completed -eq (2 * $block.Length)) 'Receiver lost the paced transfer'
                Check ($disconnect.AsyncWaitHandle.WaitOne(20000)) 'Receiver left the idle socket open'
                $closedAt = $clock.Elapsed.TotalSeconds
                $eof = $false
                try { $eof = $tls.EndRead($disconnect) -eq 0 } catch [IO.IOException] { $eof = $true }
                Check $eof 'Expected receiver disconnect during idle interval'
                Check ($closedAt -ge ($lastWrite + 29) -and $closedAt -le ($lastObserved + 35)) 'Receiver did not close near 30 seconds after progress'
            } finally { $disconnect.AsyncWaitHandle.Close() }
            Wait-Fixture 'idle receiver cleanup' { !($Receiver.File2Progress() | Where-Object id -ceq $id) }
            Check (![IO.File]::Exists("$root\peer1\inbox\$id.json")) 'Idle partial upload produced a receipt'
            'PASS receiver stayed active past 32 s and disconnected after {0:N1} s idle ({1:N1} s total)' -f ($closedAt-$lastWrite),$closedAt
        } finally { $tls.Dispose() }
    } finally { $client.Close(); $cert.Dispose() }
}

function Check-Download([int]$Index) {
    $receipt = Read-ChatObject "$root\peer$Index\inbox\$batch.json"
    Check ($receipt.id -ceq $batch -and $receipt.sender_id -ceq $ids[0] -and $receipt.text -ceq 'Fixture selection') 'File receipt identity or caption differed'
    Check (@($receipt.attachments).Count -eq 3) 'Expected all three selected roots in the receipt'
    $paths = @{}
    $directory = $null
    foreach ($item in $receipt.attachments) {
        $parent = [IO.Path]::GetDirectoryName($item.path)
        Check ($parent.StartsWith("$root\downloads$Index\",[StringComparison]::OrdinalIgnoreCase)) 'Receipt escaped fixture Downloads'
        if ($directory) { Check ($directory -eq $parent) 'Batch roots published in different folders' }
        $directory = $parent
        $paths[$item.name] = $item.path
    }
    Check ((Get-FileHash -LiteralPath $paths['payload.bin']).Hash -ceq $payloadHash) 'Streamed payload hash differed'
    Check ((Get-Item -LiteralPath $paths['empty.bin']).Length -eq 0) 'Zero-byte root changed'
    $tree = $paths['Tree']
    Check ([IO.Directory]::Exists("$tree\empty") -and [IO.Directory]::GetFileSystemEntries("$tree\empty").Length -eq 0) 'Empty folder lost'
    foreach ($branch in 'left','right') {
        Check ([IO.File]::ReadAllText("$tree\$branch\same.txt") -ceq $branch) 'Duplicate leaf names were conflated'
    }
    return $directory
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('file2-recovery-' + [guid]::NewGuid().ToString('N'))
$mailbox = "$root\peer0"
$ids = @()
$peers = [object[]]::new(3)
$addresses = '127.0.0.2','127.0.0.3','127.0.0.4'
$batch = [guid]::NewGuid().ToString()
$textId = [guid]::NewGuid().ToString()
$context = @{}
try {
    $probe = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([ipaddress]$addresses[0],0))
    try { $port = $probe.Client.LocalEndPoint.Port } finally { $probe.Close() }
    foreach ($index in 0..2) {
        do { $id = [guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant() }
        while ($ids -contains $id -or (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id"))
        $ids += $id
        Initialize-ChatMailbox "$root\peer$index"
        $peers[$index] = Start-FixturePeer $index
    }
    $context = @{Peer=$peers[0];Client=$ids[0]}
    Connect-FixturePeers
    $sources = "$root\originals"
    foreach ($branch in 'left','right','empty') {
        [void][IO.Directory]::CreateDirectory("$sources\Tree\$branch")
        if ($branch -ne 'empty') { [IO.File]::WriteAllText("$sources\Tree\$branch\same.txt",$branch) }
    }
    [IO.File]::WriteAllBytes("$sources\empty.bin",[byte[]]@())
    $payload = "$sources\payload.bin"
    $block = [byte[]]::new(1MB)
    [Random]::new(137).NextBytes($block)
    $stream = [IO.File]::Create($payload)
    try {
        foreach ($n in 1..128) { $block[0] = $n; $stream.Write($block,0,$block.Length) }
    } finally { $stream.Dispose() }
    $payloadHash = (Get-FileHash -LiteralPath $payload).Hash
    $selection = @(
        @{Path=$payload;Name='payload.bin';Kind='file'}
        @{Path="$sources\Tree";Name='Tree';Kind='folder'}
        @{Path="$sources\empty.bin";Name='empty.bin';Kind='file'}
    )
    $refs = @(New-ChatSourceReferences $mailbox $selection)
    Write-ChatObject "$mailbox\outbox\$batch.json" @{id=$batch;recipient_ids=$ids[1..2];text='Fixture selection';sources=$refs}
    Wait-Fixture 'both sender tasks' { $context.TransferJobs.Count -eq 2 } -Pump
    Wait-Fixture 'both receivers to stream the same selection' {
        (Get-ReceivedBytes 1) -ge 24MB -and (Get-ReceivedBytes 2) -ge 24MB
    }
    # Keep both file streams in flight while the text path warms up. On fast
    # loopback the final SHA can otherwise arrive before the cancel request.
    $locks=@(foreach ($index in 1,2) {
        $peers[$index].GetType().GetField('reserveGate',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($peers[$index])
    })
    foreach ($sync in $locks) { [Threading.Monitor]::Enter($sync) }
    try {
        Write-ChatObject "$mailbox\outbox\$textId.json" @{id=$textId;recipient_ids=@($ids[1]);text='Fixture concurrent text'}
        Send-ChatOutbox $mailbox $context
        $textReceipt = Read-ChatObject "$root\peer1\inbox\$textId.json"
        Check ($textReceipt.id -ceq $textId -and $textReceipt.sender_id -ceq $ids[0] -and $textReceipt.text -ceq 'Fixture concurrent text') 'Text receipt differed'
        Check ((Get-ReceivedBytes 1) -gt 0 -and ![IO.File]::Exists("$root\peer1\inbox\$batch.json")) 'File was not in flight when the text receipt arrived'
        Check (!(Test-Path -LiteralPath "$root\peer2\inbox\$textId.json")) 'Unaddressed peer received the text'
        Request-ChatRecipientCancel $mailbox $batch $ids[2]
        # Hold the final rename on receiver 1 until sender 1 has sent its
        # last checksum. A late cancel must keep the channel for the ACK.
        $commitGate=$peers[1].GetType().GetField('gate',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($peers[1])
        [Threading.Monitor]::Enter($commitGate)
    } finally {
        foreach ($sync in $locks) { [Threading.Monitor]::Exit($sync) }
    }
    try {
        Wait-Fixture 'sender waiting for receipt' {
            ($peers[0].File2Progress() | Where-Object recipient_id -ceq $ids[1]).phase -ceq 'saving'
        }
        Request-ChatRecipientCancel $mailbox $batch $ids[1]
        $peers[0].CancelFile2($batch,$ids[1])
    } finally { [Threading.Monitor]::Exit($commitGate) }
    Wait-Fixture 'recipient 2 cancellation and recipient 1 delivery' {
        (Get-Target 2).state -ceq 'cancelled' -and (Get-Target 1).state -ceq 'delivered'
    } -Pump
    Check (![IO.File]::Exists("$root\peer2\inbox\$batch.json")) 'Cancelled recipient published a receipt'
    $firstDirectory = Check-Download 1
    $chatFolder = [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($firstDirectory))
    $occupied = Join-Path "$root\downloads2\$chatFolder" "Transfer $batch"
    Check (![IO.Directory]::Exists($occupied)) 'Cancelled batch published a visible folder'
    [void][IO.Directory]::CreateDirectory($occupied)
    [IO.File]::WriteAllText("$occupied\sentinel.txt",'keep')
    $firstReceiptHash = (Get-FileHash -LiteralPath "$root\peer1\inbox\$batch.json").Hash

    # Restart the sender and cancelled receiver with their durable mailboxes and Downloads.
    foreach ($index in 0,2) {
        Stop-ChatPeerRuntime $peers[$index]
        $peers[$index] = $null
        $peers[$index] = Start-FixturePeer $index
    }
    $context = @{Peer=$peers[0];Client=$ids[0]}
    Connect-FixturePeers
    # Editing the original between attempts must fail the persisted manifest.
    $stamp = [IO.File]::GetLastWriteTimeUtc($payload)
    $edit = [IO.File]::OpenWrite($payload)
    try { $edit.WriteByte(249) } finally { $edit.Dispose() }
    [IO.File]::SetLastWriteTimeUtc($payload,$stamp.AddSeconds(2))
    Request-ChatRecipientRetry $mailbox $batch $ids[2]
    Wait-Fixture 'changed original to fail retry' { (Get-Target 2).state -ceq 'failed' } -Pump
    Check ((Get-Target 2).file_error -ceq 'source-changed') 'Changed original reported the wrong failure'
    Check (![IO.File]::Exists("$root\peer2\inbox\$batch.json")) 'Changed original produced a receipt'
    $edit = [IO.File]::OpenWrite($payload)
    try { $edit.WriteByte(1) } finally { $edit.Dispose() }
    [IO.File]::SetLastWriteTimeUtc($payload,$stamp)

    Request-ChatRecipientRetry $mailbox $batch $ids[2]
    # On FILE2 the receiver reports verifying while reading its retained bytes
    # and receiving while writing new payload. Observe a nonempty verified prefix.
    # Once launched, both TLS tasks proceed independently. Pumping the entire
    # PowerShell worker on every observation can miss the short verify phase.
    Wait-Fixture 'retry task after restart' { $context.TransferJobs.Count -eq 1 } -Pump
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $verified=$false
    do {
        foreach($p in $peers[2].File2Progress()) {
            if ($p.id -ceq $batch -and $p.phase -ceq 'verifying' -and $p.completed -ge 1MB) { $verified=$true }
        }
        if (!$verified) { Start-Sleep -Milliseconds 1 }
    } while (!$verified -and $watch.Elapsed.TotalSeconds -lt 15)
    Check $verified 'Receiver did not verify the retained prefix after restart'
    Wait-Fixture 'retried recipient receipt after restart' { (Get-Target 2).state -ceq 'delivered' } -Pump
    $secondDirectory = Check-Download 2
    Check ($secondDirectory -eq "$occupied (1)") 'Retry did not select a unique batch folder'
    Check ([IO.Directory]::GetFileSystemEntries($occupied).Count -eq 1 -and
        [IO.File]::ReadAllText("$occupied\sentinel.txt") -ceq 'keep') 'Pre-existing destination changed'
    Check ((Get-Target 1).state -ceq 'delivered' -and [long](Get-Target 1).generation -eq 0 -and [long](Get-Target 2).generation -eq 2) 'Retry changed the wrong recipient generation'
    Check ((Get-FileHash -LiteralPath "$root\peer1\inbox\$batch.json").Hash -ceq $firstReceiptHash) 'Retry changed the first receipt'
    Check ([IO.Directory]::GetDirectories([IO.Path]::GetDirectoryName($firstDirectory)).Length -eq 1) 'Retry duplicated the first delivery'
    Check ((Get-FileHash -LiteralPath $payload).Hash -ceq $payloadHash) 'Original payload changed'
    Test-ReceiverSpace $peers[1]
    Test-ReceiverIdle $peers[1]
    'PASS concurrent text, independent FILE2 cancel/retry across restart, changed original, retained prefix, multi-root content, destination collision and duplicate leaf names'
} finally {
    foreach ($peer in $peers) { Stop-ChatPeerRuntime $peer }
    foreach ($id in $ids) {
        Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq "CN=Codex-LAN-Peer-v1-$id" | ForEach-Object {
            Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $_.Thumbprint) -DeleteKey -Force
        }
    }
    $full = [IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($full) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -match '^file2-recovery-[0-9a-f]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
