#requires -Version 5.1
# Synthetic clock, no credentials, logs or network.
$ErrorActionPreference='Stop'
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'codex_lan_agent.ps1'),[ref]$null,[ref]$null)
foreach($n in 'Get-CodexLogSample','Receive-CodexLogSample','ConvertTo-ClaudeQuota','Update-QuotaSchedule','Update-CodexEventQuota','Publish-QuotaEvents','Update-AccountRemaining','Apply-SessionLine','Apply-ClaudeActivityLine','New-ClaudeQuotaPacket','Test-ClaudeQuotaFresh','Get-AccountFingerprint','New-ClaudeQuotaPoller') {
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
$c.NextPoll=$start.AddSeconds(1800);$c.LastRead=$ts+780
Step 904
Check ($calls -eq 2 -and $c.Dirty) 'spacing'
Step 915
Check ($calls -eq 3 -and $c.NextPoll -eq $start.AddSeconds(1800)) 'Codex event'
Step 959
Check ($c.NextPoll -eq $start.AddSeconds(1800)) 'Claude usage burst not coalesced'
Step 960
Check ($calls -eq 3 -and $c.NextPoll -eq $start.AddSeconds(960)) 'Claude event'
$c.NextPoll=$start.AddSeconds(1800)
$c.RateLimitUntil=$start.AddHours(1)
Step 960
Check ($c.NextPoll -eq $start.AddSeconds(1800)) 'Claude throttled spacing'
$c.Dirty=$false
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

# A change in a live session is useful only in a verified matching window.
function Read-QuotaAccountFingerprint($process){$script:accountReads++;return $script:who}
$script:accountReads=0
$script:who=$AccountFingerprint=$script:quotaFingerprint=$account
$script:limitServer=@{HasExited=$false}
$now=[DateTimeOffset]::UtcNow
$script:quotaWatchStart=$now.AddMinutes(-1)
$sampledPaths=@{}
$stamp=$now.AddSeconds(-1)
$expires=$now.AddDays(3).ToUnixTimeSeconds()
$script:codexStatsQuota=@{FetchedAt=$now.AddSeconds(-20);Minutes=10080;ResetEpoch=$expires}
$script:codexResetQuota=@{FetchedAt=$now.AddSeconds(-20);ResetEpoch=$expires}
$state=@{Ready=$true;Leader=$clientHash;Next=$ts+900;Last=$ts-20}
$script:remainingPercent=48
$script:codexSignal=0L
$window=@{used_percent=53;window_minutes=10080;resets_at=$expires}
$log=@{type='event_msg';timestamp=$stamp.ToString('o');payload=@{type='token_count';rate_limits=@{limit_id='codex';primary=$window}}}
Apply-SessionLine a ($log|ConvertTo-Json -Depth 6 -Compress) $false
Check ($pendingCodexSample.Remaining -eq 47) 'missing journal sample'
Receive-CodexLogSample $state $pendingCodexSample $now
Check ($remainingPercent -eq 47 -and !$codexSignal -and $accountReads -eq 1) 'direct update'
$pendingCodexSample.FetchedAt=$now
Receive-CodexLogSample $state $pendingCodexSample $now
Check ($accountReads -eq 1 -and $codexStatsQuota.FetchedAt -lt $now) 'duplicate renewed the sample'
$pendingCodexSample.Remaining=46
$script:who='FFFFFFFF'
Receive-CodexLogSample $state $pendingCodexSample $now
Check ($remainingPercent -eq 47 -and $codexSignal) 'account mismatch'
$script:codexSignal=0L
$state.Passive=$true
$state.Remote=@{Remaining=46;ResetEpoch=$expires}
Receive-CodexLogSample $state $pendingCodexSample $now
Check (!$codexSignal) 'unchanged follower triggered a request'
$pendingCodexSample.Remaining=45
Receive-CodexLogSample $state $pendingCodexSample $now
Check ($codexSignal -and $remainingPercent -eq 47) 'follower must only signal'
$log.payload.rate_limits.limit_id='model'
Check ($null -eq (Get-CodexLogSample $log $now)) 'model-specific bucket'
$log.payload.rate_limits.limit_id='codex'
$window.used_percent=110
Check ($null -eq (Get-CodexLogSample $log $now)) 'invalid percent'
$window.used_percent=52
Check ($null -eq (Get-CodexLogSample $log $now.AddMinutes(3))) 'replayed sample'
$claudePoller=@{Passive=$true;Remote=@{Remaining=48;ResetAt=[DateTimeOffset]::FromUnixTimeSeconds($expires)}}
$meter=@{kind='weekly_all';percent=52;resets_at=$claudePoller.Remote.ResetAt.ToString('o')}
$report=@{timestamp=$stamp.ToString('o');type='assistant';usage_report=@{rate_limits=@{limits=@($meter)}}}
$script:claudeSignal=0L
Apply-ClaudeActivityLine @{} ($report|ConvertTo-Json -Depth 7) $stamp.UtcDateTime
Check (!$claudeSignal) 'unnecessary Claude refresh'
$meter.percent=53
Apply-ClaudeActivityLine @{} ($report|ConvertTo-Json -Depth 7) $stamp.UtcDateTime
Check ($claudeSignal) 'Claude weekly change missed'
'PASS journal updates, ownership, replay, Claude reports, follower hints'
