#requires -Version 5.1
# Real Windows notifications; only synthetic records in an isolated directory.
$ErrorActionPreference='Stop'
. "$PSScriptRoot/weekly_tokens.ps1"
function Check($ok,$why) { if (!$ok) { throw $why } }
function WaitChange($scanner,$dir,$at) {
    $end=[DateTime]::UtcNow.AddSeconds(4)
    do {
        Update-TokenWatch $scanner $dir $at
        if ($scanner.Paths.Count) { return }
        Start-Sleep -Milliseconds 25
    } while ([DateTime]::UtcNow -lt $end)
    throw 'Missing change notification'
}
function Result($scanner) {
    Check ($null -ne $scanner.Pending) 'No scan'
    Check $scanner.Pending.AsyncWaitHandle.WaitOne(20000) 'Scan timeout'
    Receive-WeeklyTokenScan $scanner
}
$root=Join-Path ([IO.Path]::GetTempPath()) ('agent-watch-'+[Guid]::NewGuid().ToString('N'))
$cx=New-WeeklyTokenScanner
$cl=New-WeeklyTokenScanner
try {
    $dir="$root/sessions"
    $other="$root/projects"
    $at=[DateTimeOffset]::Parse('2026-12-28T08:00:00Z')
    $id='53197668,AAAAAAAA,FF0000,41'
    Update-TokenWatch $cx $dir $at
    Check $cx.Missing 'absent directory'
    [void][IO.Directory]::CreateDirectory("$dir/2026/12/28")
    [void][IO.Directory]::CreateDirectory("$other/demo")
    $at=$at.AddSeconds(16)
    Update-TokenWatch $cx $dir $at
    Update-TokenWatch $cl $other $at
    Check ($cx.Watch -and $cl.Watch) 'no watcher'
    $file="$dir/2026/12/28/log.jsonl"
    $line='{"type":"event_msg","timestamp":"2026-12-28T07:59:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":12,"output_tokens":3},"last_token_usage":{"input_tokens":12,"output_tokens":3}}}}'
    [IO.File]::WriteAllText($file,$line+[Environment]::NewLine)
    WaitChange $cx $dir $at
    Request-TokenScan $cx $dir "$root/cx.json" $id $at
    $snap=Result $cx
    Check ($snap.Total -eq 15) "first count $($snap.Total)"
    $line=$line.Replace('07:59:00','07:59:10').Replace('"input_tokens":12','"input_tokens":24')
    [IO.File]::AppendAllText($file,$line+[Environment]::NewLine)
    WaitChange $cx $dir $at
    Request-TokenScan $cx $dir "$root/cx.json" $id $at
    Check (!$cx.Pending -and $cx.Dirty) 'burst cooldown'
    Request-TokenScan $cx $dir "$root/cx.json" $id $at.AddSeconds(11)
    [IO.File]::AppendAllText($file,$line+[Environment]::NewLine)
    WaitChange $cx $dir $at
    $snap=Result $cx
    Check ($cx.Dirty) 'lost concurrent write'
    Request-TokenScan $cx $dir "$root/cx.json" $id $at.AddSeconds(22)
    $snap=Result $cx
    Check ($snap.Total -eq 27) "duplicate or missed Codex tokens: $($snap.Total)"
    Request-TokenScan $cx $dir "$root/cx.json" $id $at.AddSeconds(120)
    Check (!$cx.Pending) 'idle polling'
    Request-TokenScan $cx $dir "$root/cx.json" $id $at.AddSeconds(325)
    $snap=Result $cx
    Check ($snap.Total -eq 27) 'reconciliation changed count'
    $cx.Day='20261227'
    Request-TokenScan $cx $dir "$root/cx.json" $id $at.AddSeconds(340)
    $snap=Result $cx
    Check ($cx.Day -eq '20261228') 'Kyiv rollover'
    $cf="$other/demo/test.jsonl"
    $clLine='{"type":"assistant","timestamp":"2026-12-28T07:59:00Z","message":{"model":"test","id":"msg_a","usage":{"input_tokens":2,"output_tokens":3,"cache_read_input_tokens":4,"cache_creation_input_tokens":5}}}'
    [IO.File]::WriteAllText($cf,('x' * 1100000)+[Environment]::NewLine+$clLine+[Environment]::NewLine)
    WaitChange $cl $other $at
    Request-TokenScan $cl $other "$root/cl.json" $id $at -ClaudeDaily
    $snap=Result $cl
    Check ($cl.Dirty -and $snap.MoreWork) 'incomplete slice'
    Request-TokenScan $cl $other "$root/cl.json" $id $at.AddSeconds(12) -ClaudeDaily
    $snap=Result $cl
    Check ($snap.Total -eq 14 -and !$snap.MoreWork) "Claude backlog $($snap.Total)"
    $cl.Watch.Dispose();$cl.Watch=$null
    $cl.CheckRoot=$at.AddHours(2)
    $cl.Dirty=$true
    Request-TokenScan $cl $other "$root/cl.json" $id $at.AddSeconds(24) -ClaudeDaily
    $snap=Result $cl
    Check ($cl.Due -eq $at.AddSeconds(39)) 'fallback'
    $cl.Missing=$true
    $cl.Dirty=$true
    Request-TokenScan $cl "$root/absent" "$root/cl.json" $id $at.AddSeconds(40) -ClaudeDaily
    $snap=Result $cl
    Check ($snap.Total -eq 14) 'missing directory lost Claude checkpoint'
    $cx.Cache.State.Files["$root/removed.jsonl"]=@{Deferred=$true}
    $cx.Cache.State.DailyLedger.Files["$root/removed.jsonl"]=@{Signature=''}
    $cx.Dirty=$true
    Request-TokenScan $cx $dir "$root/cx.json" $id $at.AddSeconds(360)
    $snap=Result $cx
    Check (!$snap.MoreWork) 'deleted deferred file kept waking scanner'
    'PASS independent watchers, coalescing, pending writes, dedup, idle, rollover, reconciliation, backlog, fallback'
} finally {
    Stop-WeeklyTokenScanner $cx
    Stop-WeeklyTokenScanner $cl
    if ((Split-Path $root -Leaf) -match '^agent-watch-[a-f0-9]{32}$' -and (Test-Path -LiteralPath $root)) {
        Remove-Item -LiteralPath $root -Force -Recurse
    }
}