# Offline worker regression. Use this script as an immutable digest fixture.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'weekly_tokens.ps1')

if ($MyInvocation.InvocationName -eq '.') {
    # The worker dot-sources this test as its helper. No checkpoint or log writes.
    function Read-WeeklyTokenState($Path, $Week) {
        $state = New-WeeklyTokenState $Week
        $state.DailyLedger = New-DailyTokenState
        $state.LifetimeTotal = 40L
        return $state
    }
    function Get-ChildItem {
        [pscustomobject]@{ FullName = 'log'; Length = 12L; LastWriteTimeUtc = [datetime]::MinValue }
    }
    function Update-WeeklyTokenState($State, $Root, $At) {
        $State.LifetimeTotal++
        $State.Week = Get-TokenWeek $At
        $State.Files.log = @{ Offset = 12L; Deferred = $false }
    }
    function Update-DailyTokenState($State, $Root, $At, $Identity) {
        $day = Get-TokenDay $At
        $State.Files.log = @{ Signature = '12:0' }
        $State.Days[$day] = @{ Day = $day; Tokens = 7L; Revision = 1L }
    }
    function Save-WeeklyTokenState($State, $Path, $Cache) {
        if ($State.ReportIdentity -eq 'fail') { throw 'simulated write failure' }
        $State.Revision++
        $Cache.Hash = Get-TokenCheckpointHash ([IO.File]::ReadAllBytes($Path))
    }
    return
}

$scanner = New-WeeklyTokenScanner
$fixture = $PSCommandPath
$time = [DateTimeOffset]::Parse('2026-12-20T21:59:00Z')
function Invoke-TestScan($Identity, $Expected, $At = $time) {
    if (-not (Start-WeeklyTokenScan $scanner $fixture $PSScriptRoot $fixture $At $Identity)) { throw 'Busy' }
    if (-not $scanner.Pending.AsyncWaitHandle.WaitOne(10000)) { throw 'Timeout' }
    $result = Receive-WeeklyTokenScan $scanner
    if ($result.LifetimeTotal -ne $Expected -or $result.Total -ne 7 -or $result.ReportIdentity -cne $Identity) {
        throw "Unexpected scan for $Identity at $At, expected $Expected, got $result"
    }
    return $result
}
try {
    $cold = Invoke-TestScan A 41
    $cold.Daily[0].Tokens = 999
    $idle = Invoke-TestScan A 41
    if ($idle.Daily[0].Tokens -ne 7 -or $idle.Revision -ne 1) { throw 'Idle snapshot changed' }
    [void](Invoke-TestScan B 42)
    $scanner.Cache.State.Files.log.Deferred = $true
    [void](Invoke-TestScan B 43)
    $scanner.Cache.State.DailyLedger.Files.log.Signature = '12:1'
    [void](Invoke-TestScan B 44)
    $scanner.Cache.State.Files.log.Offset = 11L
    [void](Invoke-TestScan B 45)
    $monday = Invoke-TestScan B 46 ($time.AddMinutes(2))
    if ($monday.Week -ne '20261221') { throw 'Missed Kyiv rollover' }
    $scanner.Cache.Hash = 'external edit'
    [void](Invoke-TestScan B 41)
    try { [void](Invoke-TestScan fail 42); throw 'Expected save failure' }
    catch { if ($_.Exception.Message -notmatch 'simulated write failure') { throw } }
    if ($scanner.Cache.Count) { throw 'Uncommitted state retained' }
    [void](Invoke-TestScan A 41)
    'Token scanner cache tests passed'
} finally { Stop-WeeklyTokenScanner $scanner }

# Verify the on-disk contract independently of the scanner's simulated saves.
$checkpoint = Join-Path $env:TEMP ('token-codec-'+[guid]::NewGuid()+'.json')
try {
    if ($PSVersionTable.PSEdition -eq 'Desktop' -and !(Enable-TokenCheckpointCodec)) { throw 'Codec missing' }
    $state = New-WeeklyTokenState '20261214'
    $state.ReportIdentity = "test ' & < > `"n"
    $state.Events['test-key'] = $true
    $state.Snapshots['1:2'] = @{ Source = 'C:\test\код.jsonl'; Family = 'x'; Ticks = 638123456789012345L }
    $state.Files['file'] = @{ Offset = 4294967297L; Remainder = "a`nb"; Deferred = $false }
    $state.DailyLedger = New-DailyTokenState
    $cache = @{}
    Save-WeeklyTokenState $state $checkpoint $cache
    $legacy = Get-Content $checkpoint -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($legacy.Snapshots.'1:2'.Ticks -ne 638123456789012345L -or $legacy.ReportIdentity -cne $state.ReportIdentity) {
        throw 'Legacy reader lost checkpoint precision or string escapes'
    }
    if ($cache.Hash -cne (Get-TokenCheckpointHash ([IO.File]::ReadAllBytes($checkpoint)))) { throw 'Wrong streamed digest' }
    $round = Read-WeeklyTokenState $checkpoint '20261214'
    if (!$round.Events.ContainsKey('test-key') -or $round.Files.file.Offset -ne 4294967297L -or
        $round.Files.file.Remainder -cne "a`nb" -or $round.Snapshots['1:2'].Source -cne $state.Snapshots['1:2'].Source) {
        throw 'Checkpoint round trip failed'
    }
    $round.Metadata = @{legacy=@('x','y')}
    Save-WeeklyTokenState $round $checkpoint $cache
    if ((Get-Content $checkpoint -Raw -Encoding UTF8 | ConvertFrom-Json).Metadata.legacy[1] -cne 'y') { throw 'Legacy metadata lost' }
    'Checkpoint compatibility tests passed'
} finally { [IO.File]::Delete($checkpoint) }
