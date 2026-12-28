#requires -Version 5.1
# Synthetic clock, no credentials, logs or network.
$ErrorActionPreference='Stop'
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'codex_lan_agent.ps1'),[ref]$null,[ref]$null)
foreach($n in 'Update-QuotaSchedule','Update-CodexEventQuota','Publish-QuotaEvents','Update-AccountRemaining','Apply-SessionLine','Apply-ClaudeActivityLine','New-ClaudeQuotaPacket','Test-ClaudeQuotaFresh','Get-AccountFingerprint','New-ClaudeQuotaPoller') {
    $fn=$ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $n},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Check($ok,$message){if(!$ok){throw $message}}
function Write-AgentStatus($msg){}
function Get-RemainingPercent {
    $script:calls++
    $script:codexStatsQuota=$script:codexResetQuota=@{FetchedAt=$time;ResetEpoch=$time.AddHours(2).ToUnixTimeSeconds()}
    48
}
$peer=[pscustomobject]@{Records=@();Out=''}
$peer|Add-Member ScriptMethod UsageStates { $this.Records }
$peer|Add-Member ScriptMethod SetUsageState {param($s) $this.Out=$s}
$session=@{Transport=@{Peer=$peer}}
$clientHash='AAAAAAAA'; $account='53197668'; $LimitPollSeconds=15
$start=[DateTimeOffset]::UtcNow; $ts=$start.ToUnixTimeSeconds()
$codexSignal=$claudeSignal=0L; $calls=0
$c=New-ClaudeQuotaPoller
$c.EventMode=$true
$c.NextPoll=$start.AddMinutes(15)
$c.LastRead=$ts
$c.Quota=@{FetchedAt=$start;Remaining=47;ResetAt=$start.AddHours(1);Fingerprint=$account}
$x=@{Ready=$false;Leader='';Last=0L;Next=0L;Retry=0L}
function Step($seconds){
    $time=$start.AddSeconds($seconds)
    Update-QuotaSchedule $c $x $peer $clientHash $account $time
    Update-CodexEventQuota $x $time
    Publish-QuotaEvents $session $c $x
}
Step 0
Check ($calls -eq 1 -and $peer.Out -eq "0,0,1,AAAAAAAA,$ts,$($ts+7200),48,$ts") "startup: $($peer.Out)"
Step 899
Check ($calls -eq 1 -and $c.NextPoll -eq $start.AddSeconds(900)) 'idle request'
Check ((New-ClaudeQuotaPacket $c $account $clientHash $start.AddSeconds(899)) -like '*,47,*,1000') 'cache must expire'
Check ((New-ClaudeQuotaPacket $c $account $clientHash $start.AddSeconds(900)) -like '*,-1,00000000,0') 'cache renewed'
Step 900
Check ($calls -eq 2) 'idle fallback'
$peer.Records=@("BBBBBBBB,$account,$($ts+903),$($ts+903),0,AAAAAAAA,0,0,-1,0")
$c.NextPoll=$start.AddSeconds(1800);$c.LastRead=$ts+900
Step 904
Check ($calls -eq 2 -and $c.Dirty) 'spacing'
Step 915
Check ($calls -eq 3 -and $c.NextPoll -eq $start.AddSeconds(1800)) 'Codex event'
Step 960
Check ($calls -eq 3 -and $c.NextPoll -eq $start.AddSeconds(960)) 'Claude event'
$c.Dirty=$false;$c.NextPoll=$start.AddSeconds(1800)
Step 961
Check (!$c.Dirty -and $calls -eq 3) 'replayed event'
$c.ResetDue=$start.AddSeconds(962);$x.Reset=$ts+962
Step 962
Check ($calls -eq 4 -and $c.NextPoll -eq $start.AddSeconds(962)) 'reset before idle deadline'
$c.NextPoll=$c.BlockedUntil=$start.AddSeconds(1500)
$claudeSignal=$ts+963
Step 963
Check ($c.NextPoll -eq $start.AddSeconds(1500)) 'bypassed cooldown'
$peer.Records=@("11111111,$account,0,0,1,11111111,$($ts+960),$($ts+7200),45,0")
$peer.Records=@("00000001,$account,0,0,1,AAAAAAAA,0,0,-1,0")+$peer.Records
Step 970
Check ($x.Passive -and $x.Remote.Remaining -eq 45 -and $remainingPercent -eq -1) 'stale follower'
$peer.Records=@()
Step 980
Check (!$x.Passive -and $calls -eq 5) 'takeover'
$c.Leader='CCCCCCCC'
$lower="11111111,$account,0,0,1,11111111,$($ts+980),$($ts+7200),44,0"
$shared="CCCCCCCC,$account,0,0,1,CCCCCCCC,$($ts+980),$($ts+7200),43,0"
$peer.Records=@($lower,$shared)
Step 981
Check ($x.Leader -ceq $c.Leader -and $x.Remote.Remaining -eq 43) 'prefer shared leader'
$peer.Records=@($shared,$lower)
Step 982
Check ($x.Leader -ceq $c.Leader) 'leader depends on peer order'
$peer.Records=@($lower)
Step 983
Check ($x.Leader -ceq '11111111') 'fallback without shared reading'
$c.Leader=$clientHash
Step 984
Check (!$x.Passive -and $calls -eq 6) 'promote shared leader'
$x.Probed=$x.Ready=$false
Step 985
Check ($x.Probed -and $calls -eq 7) 'first shared probe'
$x.Ready=$false
Step 986
Check ($x.Passive -and $calls -eq 7) 'unavailable account must not keep probing'
$future=@{Fingerprint=$account;Remaining=41;FetchedAt=$start.AddSeconds(30);ResetAt=$start.AddDays(1)}
Check (!(Test-ClaudeQuotaFresh $future $start $true)) 'future local sample'
$future.FromPeer=$true
Check (Test-ClaudeQuotaFresh $future $start $true) 'LAN clock skew'
Check (!(Test-ClaudeQuotaFresh $future $start.AddSeconds(-31) $true)) 'excessive clock skew'
$codexSignal=$claudeSignal=0L
$sessionActive=@{}
Apply-SessionLine a '{"type":"event_msg","payload":{"type":"task_started"}}' $false
Check (!$codexSignal) 'historical log'
Apply-SessionLine a '{"type":"event_msg","payload":{"type":"task_complete"}}' $true
Check ($codexSignal -gt 0) 'Codex end'
$codexSignal=0L
$quotaWatchStart=$start.AddSeconds(-1)
Apply-SessionLine a ('{"timestamp":"'+$start.ToString('o')+'","type":"event_msg","payload":{"type":"task_complete"}}') $false
Check ($codexSignal -gt 0) 'short task in newly discovered file'
$event=@{type='user' ;timestamp=$start.AddMinutes(-4).ToString('o');message=@{content='test'}}
Apply-ClaudeActivityLine @{} ($event|ConvertTo-Json) $start.UtcDateTime
Check (!$claudeSignal) 'old Claude event'
$event.timestamp=[DateTimeOffset]::UtcNow.ToString('o')
Apply-ClaudeActivityLine @{} ($event|ConvertTo-Json) $start.UtcDateTime
Check ($claudeSignal -gt 0) 'Claude start'
'PASS local and remote usage, idle, cooldown, reset, takeover, cache and replay'
