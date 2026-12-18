#requires -Version 5.1
# Offline regression for dated scan cursors, append, replacement and partial writes.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'weekly_tokens.ps1')
$path = [IO.Path]::GetTempFileName()
$now = [DateTimeOffset]::Parse('2026-12-18T14:00:00Z')
function New-TestUsage([int]$Minute,[int]$Count) {
    $usage = @{input_tokens=$Count;output_tokens=0}
    $info = @{total_token_usage=$usage;last_token_usage=@{input_tokens=1;output_tokens=0}}
    $record = @{type='event_msg';timestamp=$now.AddMinutes($Minute-60).ToString('o');payload=@{type='token_count';info=$info}}
    return ($record | ConvertTo-Json -Compress -Depth 6) + "`n"
}
function Compare-DailyScan($Old) {
    $fast = Read-DailyTokenFile $path $now '20260101' $Old
    $full = Read-DailyTokenFile $path $now '20260101'
    if (!$full.Events.Count -or $fast.Events.Count -ne $full.Events.Count) {throw 'Missing daily events'}
    foreach ($key in $full.Events.Keys) {
        if ($fast.Events[$key].Tokens -ne $full.Events[$key].Tokens -or
            $fast.Events[$key].Day -ne $full.Events[$key].Day) {throw 'Different incremental daily result'}
    }
    $fast.Signature='stable'
    return $fast
}
try {
    [IO.File]::WriteAllText($path,(New-TestUsage 0 50))
    $state = Compare-DailyScan $null
    if (!$state.Cursor.Digest) {throw 'Missing digest'}
    foreach ($i in 1..12) {
        [IO.File]::AppendAllText($path,(New-TestUsage $i (50+2*$i)))
        $state = Compare-DailyScan $state
    }
    $rewritten = (New-TestUsage 0 100) + (New-TestUsage 1 19) + (' ' * 8192) + "`n"
    [IO.File]::WriteAllText($path,$rewritten)
    $state = Compare-DailyScan $state
    $partial = New-TestUsage 2 29
    [IO.File]::AppendAllText($path,$partial.Substring(0,16))
    $state = Compare-DailyScan $state
    if ($state.Cursor) {throw 'Incomplete line cached'}
    [IO.File]::AppendAllText($path,$partial.Substring(16))
    $state = Compare-DailyScan $state
    if ($state.Events.Count -ne 3) {throw 'Bad replay after partial record'}
    'PASS incremental and full scans agree on append, rewrite, reset and split records'
} finally { [IO.File]::Delete($path) }
