#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot agent_update.ps1)
. (Join-Path $PSScriptRoot agent_chat_ipc.ps1)
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot codex_lan_agent.ps1),[ref]$null,[ref]$errors)
if ($errors.Count) { throw $errors[0] }
foreach ($name in 'Apply-SessionLine','Get-CurrentActivity','Find-ClaudeActivityFiles','Get-ClaudeActivity','Read-ClaudeActivityFile','Apply-ClaudeActivityLine') {
    $node = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    . ([scriptblock]::Create($node.Extent.Text))
}
function Check($ok,$message) { if (!$ok) { throw $message } }
$root = Join-Path $env:TEMP ('comet-relay-' + [guid]::NewGuid())
$ClaudeRoot = Join-Path $root 'projects'
$null = [IO.Directory]::CreateDirectory($ClaudeRoot)
$transcript = Join-Path $ClaudeRoot 'session.jsonl'
$sessionActive = @{}
$sessionLastWrite = @{}
$boostUntil = [datetime]::MinValue
$boostActivity = 0
$claudeActivityState = @{}
$claudeDiscoveryStack = [Collections.Generic.List[object]]::new()
$nextClaudeActivityDiscovery = [datetime]::MinValue
$peer = [pscustomobject]@{id='BBBBBBBB';name='Desk';pin=('B'*64);online=$true;ai_working=$true}
$runtime = [pscustomobject]@{Pin=('A'*64);Working=$null}
$runtime | Add-Member ScriptMethod SetAiWorking { param([bool]$value) $this.Working=$value }
function Get-ChatPeerRoster { $peer }
function Get-ChatPeerCandidates { @{id='CCCCCCCC';name='Candidate';pin=('C'*64);ai_working=$true} }
$session = @{Transport=[hashtable]::Synchronized(@{})}
$ctx = @{Client='AAAAAAAA';Name='Self';Transport=$session.Transport;Peer=$runtime;Applied=@{BBBBBBBB=@{name='Desk';fingerprint=$peer.pin}}}
function Snapshot {
    Publish-ChatRoster $root $ctx ''
    Read-ChatObject (Join-Path $root 'roster.json')
}
function CheckActivity([bool]$expected) {
    Set-ChatCometActivity $session ((Get-CurrentActivity) -gt 0)
    $snap = Snapshot
    Check ($runtime.Working -is [bool] -and $runtime.Working -eq $expected) 'Unexpected SetAiWorking value'
    Check ($snap.self_ai_working -is [bool] -and $snap.self_ai_working -eq $expected) 'Unexpected self roster value'
}
try {
    [IO.File]::WriteAllText($transcript,'{"type":"user","message":{"content":"input"}}' + [Environment]::NewLine)
    CheckActivity $false
    Apply-SessionLine 'fixture' '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"output_tokens":12}}}}' $true
    CheckActivity $true
    $boostUntil = [datetime]::MinValue
    CheckActivity $false
    [IO.File]::AppendAllText($transcript,'{"type":"assistant","message":{"usage":{"output_tokens":12},"stop_reason":"tool_use"}}' + [Environment]::NewLine)
    CheckActivity $true
    $session.Transport.AiWorkingUntil = [Diagnostics.Stopwatch]::GetTimestamp()-1
    $snap = Snapshot
    Check (!$snap.self_ai_working -and !$runtime.Working) 'Stalled telemetry kept local activity alive'
    Check ($snap.agents[1].ai_working -is [bool] -and $snap.agents[1].ai_working) 'Trusted online activity lost'
    Check (!$snap.candidates[0].PSObject.Properties['ai_working']) 'Candidate exposed activity'
    $ctx.RosterClock = @{Elapsed=[timespan]::FromSeconds(9)}
    $null = Snapshot
    Check ($ctx.RosterClock -is [Diagnostics.Stopwatch]) 'Active snapshot refresh skipped'
    $peer.online = $false
    Check (!(Snapshot).agents[1].ai_working) 'Offline activity accepted'
    $peer.online = $true
    $peer.pin = 'D'*64
    Check (!(Snapshot).agents[1].ai_working) 'Wrong pin accepted'
    $peer.pin = $ctx.Applied.BBBBBBBB.fingerprint
    $peer.ai_working = 'true'
    Check (!(Snapshot).agents[1].ai_working) 'String coerced to activity'
    $peer.PSObject.Properties.Remove('ai_working')
    Check (!(Snapshot).agents[1].ai_working) 'Legacy peer advertised activity'
    foreach ($i in 1..10) {
        $path=Join-Path $ClaudeRoot "cold$i.jsonl"
        [IO.File]::WriteAllText($path,'{"type":"user"}'+[Environment]::NewLine)
    }
    $nextClaudeActivityDiscovery=[datetime]::MinValue
    $claudeDailyScanner=@{Watch=$true;Paths=@($path)}
    $null=Get-ClaudeActivity
    $cold=@($claudeActivityState.Values | Where-Object Offset -lt 0).Count
    Check ($cold -ge 6 -and $cold -lt 10) 'Unbounded cold batch or stalled'
    Check ($claudeActivityState[$path].Offset -gt 0) 'Changed transcript deferred'
    foreach ($i in 1..10) { $null=Get-ClaudeActivity }
    Check (@($claudeActivityState.Values | Where-Object Offset -lt 0).Count -eq 0) 'Deferred transcripts lost'
    'PASS background Codex/Claude comet signal, relay, freshness and trusted roster'
} finally {
    foreach ($iterator in $claudeDiscoveryStack) { $iterator.Dispose() }
    [IO.Directory]::Delete($root,$true)
}
