#requires -Version 5.1
param([ValidateSet(4,12)][int]$SendLimit=4)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1)
. (Join-Path $PSScriptRoot wpf/Bridge.ps1)

function Check($condition,$message) { if (!$condition) { throw $message } }
function Reject([scriptblock]$operation) {
    try { $null = & $operation } catch { return }
    throw 'Expected invalid reference to be rejected'
}
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('file2-ipc-'+[guid]::NewGuid().ToString('N'))
$MailboxRoot = Join-Path $fixture mailbox
$downloads = Join-Path $fixture Downloads
function Get-ChatDownloadsDirectory { $downloads }
$id = [guid]::NewGuid().ToString()
$count = [Math]::Min(12,$SendLimit+1)
$ids = @(1..$count | ForEach-Object { $_.ToString('X8') })
$tasks = @{}
$peer = [pscustomobject]@{File2SendLimit=$SendLimit}
$peer | Add-Member ScriptMethod File2Progress { @() }
$peer | Add-Member ScriptMethod StartFile2 {
    param($target,$uuid,$manifest,$caption)
    $tasks[$target] = [Threading.Tasks.TaskCompletionSource[string]]::new()
    $tasks[$target].Task
}
$peer | Add-Member ScriptMethod CancelFile2 {
    param($uuid,$target)
    $null = $tasks[$target].TrySetCanceled()
}
try {
    Initialize-ChatMailbox $MailboxRoot
    $tree = Join-Path $fixture 'Folder.ext'
    $null = [IO.Directory]::CreateDirectory("$tree\empty")
    $source = Join-Path $tree 'large.bin'
    $stream = [IO.File]::Create($source)
    try { $stream.SetLength(103MB) } finally { $stream.Dispose() }
    $selection = @(@{Path=$tree;Name='Folder.ext';Kind='folder'})
    $sources = @(New-ChatSourceReferences $MailboxRoot $selection)
    Reject { New-ChatSourceReferences $MailboxRoot ($selection + @{Path=$tree;Name='FOLDER.EXT';Kind='folder'}) }
    Reject { New-ChatSourceReferences $MailboxRoot @(@{Path=$tree;Name='bad.';Kind='folder'}) }
    Reject { New-ChatSourceReferences $MailboxRoot @(@{Path=$tree;Name='REPORT~1.TXT';Kind='folder'}) }
    Reject { New-ChatSourceReferences $MailboxRoot @(@{Path=$tree;Name='.lf-stage';Kind='folder'}) }

    $duplicates = @(foreach ($row in @(@('one','report.txt'),@('two','Report.txt'),@('three','report (2).txt'))) {
        $dir = Join-Path $fixture $row[0]
        $null = [IO.Directory]::CreateDirectory($dir)
        $path = Join-Path $dir $row[1]
        [IO.File]::WriteAllText($path,$row[0])
        @{Path=$path;Name=$row[1];Kind='file'}
    })
    $unique = @(New-ChatSourceReferences $MailboxRoot $duplicates)
    Check (($unique.Name -join '|') -ceq 'report.txt|Report (3).txt|report (2).txt') 'Explicit numbered name was not reserved'
    $two = @(New-ChatSourceReferences $MailboxRoot $duplicates[0..1])
    Check ($two[1].Name -ceq 'Report (2).txt') 'Duplicate basename did not receive a suffix'
    $duplicateId = [guid]::NewGuid().ToString()
    Write-ChatSourceManifest $MailboxRoot @{id=$duplicateId;sources=$unique} 'fixture'
    $list = ConvertFrom-Json (Read-ChatObject "$MailboxRoot\attempts\$duplicateId.manifest").manifest
    foreach ($ref in $unique) {
        $entry = @($list | Where-Object name -ceq $ref.Name)
        Check ($entry.Count -eq 1 -and $entry[0].path -ceq $ref.Path) 'Duplicate name lost its original source'
    }
    $message = @{id=$id;text='';recipient_ids=$ids;sources=$sources}
    $context = @{Peer=$peer;Client='FFFFFFFF';Bindings=@{};Online=@{}}
    foreach ($target in $ids) {
        $context.Bindings[$target] = @{fingerprint=('f'*64);name=$target}
        $context.Online[$target] = $true
    }
    $outbox = Join-Path $MailboxRoot "outbox/$id.json"
    $journal = Join-Path $MailboxRoot "deliveries/$id.json"
    Write-ChatObject $outbox $message
    $deadline = [datetime]::UtcNow.AddSeconds(20)
    do {
        Send-ChatOutbox $MailboxRoot $context
        if ([datetime]::UtcNow -gt $deadline) { throw 'Manifest preparation stalled' }
        Start-Sleep -Milliseconds 20
    } until ($tasks.Count -eq $SendLimit)
    $manifest = Read-ChatObject (Join-Path $MailboxRoot "attempts/$id.manifest") 2MB
    $entries = ConvertFrom-Json $manifest.manifest
    Check ($manifest.total -eq 103MB -and $entries.Count -eq 3 -and $entries.name -ccontains 'Folder.ext/empty') 'Incorrect tree manifest'
    Check (![IO.Directory]::GetFiles("$MailboxRoot\outgoing-attachments").Length) 'Queue staged original file bytes'
    Request-ChatRecipientCancel $MailboxRoot $id $ids[0]
    Send-ChatOutbox $MailboxRoot $context
    Send-ChatOutbox $MailboxRoot $context
    $delivery = Get-WpfDelivery $id
    Check ($delivery.targets[0].state -ceq 'cancelled' -and $delivery.targets[0].can_retry) 'Cancel state not durable'
    Check ($tasks.Count -eq $count) 'Waiting recipient never acquired released slot'
    foreach ($target in $ids[1..($count-1)]) { $tasks[$target].SetResult($id) }
    Send-ChatOutbox $MailboxRoot $context
    Check ([IO.File]::Exists("$MailboxRoot\failed\$id.json")) 'Undelivered selection not retained'
    Request-ChatRecipientRetry $MailboxRoot $id $ids[0]
    Send-ChatOutbox $MailboxRoot $context
    $tasks[$ids[0]].SetResult($id)
    Send-ChatOutbox $MailboxRoot $context
    Check (@((Get-WpfDelivery $id).targets | Where-Object state -ne 'delivered').Count -eq 0) 'Retry did not finish all targets'
    Check ((Get-Item -LiteralPath $source).Length -eq 103MB) 'Original file changed'
    Check (![IO.File]::Exists($outbox)) 'Completed queue envelope retained'

    # A peer can reject a corrupt partial prefix after resetting its staging file.
    # Reuse that transfer ID once. A second integrity error must remain visible.
    $id=[guid]::NewGuid().ToString()
    $dest=$ids[0]
    $message=@{id=$id;text='';recipient_ids=@($dest);sources=$sources} | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $journal=Join-Path $MailboxRoot "deliveries/$id.json"
    $record=New-ChatDelivery $context $message $false
    Write-ChatSourceManifest $MailboxRoot $message $record.digest
    $context.TransferJobs["other.$dest"]=[Threading.Tasks.TaskCompletionSource[string]]::new().Task
    Update-ChatReferenceDelivery $MailboxRoot $context $message $record $journal 100
    Check (!$context.TransferJobs.ContainsKey("$id.$dest")) 'Concurrent batches for the same PC'
    $context.TransferJobs["other.$dest"]=[Threading.Tasks.Task]::FromResult('done')
    Send-ChatOutbox $MailboxRoot $context
    Check (!$context.TransferJobs.ContainsKey("other.$dest")) 'A missing queue entry kept a completed peer slot'
    foreach ($now in 100L,110L) {
        Update-ChatReferenceDelivery $MailboxRoot $context $message $record $journal $now
        Check $context.TransferJobs.ContainsKey("$id.$dest") 'Lost transfer slot'
        $error1=[IO.IOException]::new('test')
        $error1.Data['ChatFileReason']='remote-integrity'
        $tasks[$dest].SetException($error1)
        Update-ChatReferenceDelivery $MailboxRoot $context $message $record $journal $now
        $t=$record.targets[0]
        if ($now -eq 100) {
            Check ($t.state -eq 'pending' -and $t.retry -ge 102 -and $t.retry -le 104) 'Invalid retry delay'
        } else {
            Check ($t.state -eq 'failed' -and $t.file_error -eq 'remote-integrity') 'Repeated bad data was not stopped'
        }
    }

    $chat = Join-Path $downloads 'Офісний чат'
    $batch = Join-Path $chat "Transfer $id (2)"
    $null = [IO.Directory]::CreateDirectory("$batch\Folder.ext")
    [IO.File]::WriteAllText("$batch\report.txt",'abc')
    $folder = @{name='Folder.ext';directory=$true;size=0;path="$batch\Folder.ext"}
    $file = @{name='report.txt';directory=$false;size=3;path="$batch\report.txt"}
    $incoming = @{id=$id;attachments=@($folder,$file)}
    Check ((Get-ChatReceivedItemPath $incoming 0) -ceq $folder.path) 'Valid directory rejected'
    Check ((Get-ChatReceivedItemPath $incoming 1) -ceq $file.path) 'Valid file rejected'
    $file.name = 'FOLDER.EXT'
    Check (!(Get-ChatReceivedItemPath $incoming 0)) 'Case-insensitive duplicate accepted'
    $file.name = 'report.txt'
    $file.path = "$batch\..\report.txt"
    Check (!(Get-ChatReceivedItemPath $incoming 1)) 'Traversal accepted'
    $file.path = "$batch\report.txt"
    $folder.path = "$chat\.lf-$id\Folder.ext"
    Check (!(Get-ChatReceivedItemPath $incoming 0)) 'Private partial tree accepted'
    $single = @{id=$id;attachments=@(@{name='Folder.ext';directory=$true;size=0;path="$chat\Folder.ext (1)"})}
    $null = [IO.Directory]::CreateDirectory($single.attachments[0].path)
    Check ((Get-ChatReceivedItemPath $single 0) -ceq $single.attachments[0].path) 'Directory collision suffix rejected'
    $link = "$chat\linked"
    $null = New-Item -ItemType Junction -Path $link -Target $tree
    try {
        $single.attachments[0].name = 'linked'
        $single.attachments[0].path = $link
        Check (!(Get-ChatReceivedItemPath $single 0)) 'Reparse directory accepted'
    } finally { [IO.Directory]::Delete($link) }
    'PASS durable references, bounded concurrent tasks, cancellation/retry, untouched originals and secure folder actions'
} finally {
    $full = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($full) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -cmatch '^file2-ipc-[0-9a-f]{32}$' -and [IO.Directory]::Exists($full)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
