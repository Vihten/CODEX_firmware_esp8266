#requires -Version 5.1
# Synthetic clocks and trusted transport snapshots only. No live requests.
$ErrorActionPreference='Stop'
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'codex_lan_agent.ps1'),[ref]$null,[ref]$null)
foreach ($name in 'Get-AccountFingerprint','Test-ClaudeQuotaFresh','New-ClaudeQuotaPoller','Update-ClaudeElection','Sync-ClaudeElection','Update-ClaudeQuotaPoller') {
    $fn=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Write-AgentStatus($message) {}
function Check($ok,$label) { if (!$ok) {throw $label} }
function Node {
    $state=New-ClaudeQuotaPoller
    $state.Configured=$true
    $wire=[pscustomobject]@{Received=@();Published=''}
    $wire | Add-Member ScriptMethod ClaudeStates { $this.Received }
    $wire | Add-Member ScriptMethod SetClaudeState {param($v) $this.Published=$v}
    @{State=$state; Wire=$wire}
}
$account=Get-AccountFingerprint 'marketing@tiras.ua'
$now=[DateTimeOffset]::UtcNow
$epoch=$now.ToUnixTimeSeconds()
$ids='11111111','22222222','33333333'
$nodes=@{}
foreach($id in $ids) { $nodes[$id]=Node }
function Step($id,$at) {
    $node=$nodes[$id]
    Update-ClaudeElection $node.State $node.Wire $id $account $at
}
function Round($live,$at) {
    foreach($id in $live) {
        $nodes[$id].Wire.Received=@(foreach($other in $live) {
            if ($other -ne $id -and $nodes[$other].Wire.Published) { "$other,$($nodes[$other].Wire.Published)" }
        })
    }
    foreach($id in $live) { Step $id $at }
}
Round $ids $now
foreach($id in $ids){Check $nodes[$id].State.Passive 'Startup grace missing'}
Round $ids ($now.AddSeconds(25))
$a=$nodes[$ids[0]].State
$b=$nodes[$ids[1]].State
$c=$nodes[$ids[2]].State
Check (!$a.Passive -and $b.Passive -and $c.Passive) 'Not exactly one poller'
$a.Quota=@{Fingerprint=$account;FetchedAt=$now.AddSeconds(24);ResetAt=$now.AddDays(3);Remaining=0}
Round $ids ($now.AddSeconds(26))
Round $ids ($now.AddSeconds(27))
Update-ClaudeQuotaPoller $b ($now.AddSeconds(27))
Check (!$b.Worker -and !$b.Quota -and $null -ne $b.Remote -and $b.Remote.Remaining -eq 0) 'Passive agent polled, or lost zero'
Check ($b.Remote.FetchedAt.ToUnixTimeSeconds() -eq $epoch+24 -and $b.Remote.ResetAt.ToUnixTimeSeconds() -eq $a.Quota.ResetAt.ToUnixTimeSeconds()) 'Observation was re-stamped'
Check ($nodes[$ids[1]].Wire.Published -like '*,1,-1,0,0,0,*,11111111') 'Follower advertised a measurement'
Step $ids[1] ($now.AddSeconds(115))
Check (!$b.Remote) 'Old sample served as fresh'
$a.HttpStatus=429; $a.NextPoll=$now.AddSeconds(600)
Round $ids ($now.AddSeconds(116))
Round $ids ($now.AddSeconds(117))
Round $ids[1..2] ($now.AddSeconds(170))
Check (!$b.Passive -and $c.Passive -and $b.NextPoll.ToUnixTimeSeconds() -eq $epoch+600) 'Lost cooldown on failover'
Check ($nodes[$ids[1]].Wire.Published.Split(',')[5] -eq [string]($epoch+600)) 'Replacement lost retry advertisement'
$late=Node
$late.State.EventMode=$true
$late.Wire.Received=@("$($ids[1]),$($nodes[$ids[1]].Wire.Published)")
foreach ($tick in 171,180) { Update-ClaudeElection $late.State $late.Wire '44444444' $account $now.AddSeconds($tick) }
$late.Wire.Received=@()
Update-ClaudeElection $late.State $late.Wire '44444444' $account $now.AddSeconds(230)
Check (!$late.State.Passive -and $late.State.NextPoll.ToUnixTimeSeconds() -eq $epoch+600) 'Second failover shifted deadline'
Update-ClaudeElection $late.State $late.Wire '44444444' $account $now.AddSeconds(601)
Check ($late.Wire.Published.Split(',')[5] -eq '0') 'Expired cooldown relayed'
$a.HttpStatus=0; $a.Leader=''; $a.DiscoverUntil=$epoch+215
$nodes[$ids[0]].Wire.Published=''
Round $ids ($now.AddSeconds(191))
Round $ids ($now.AddSeconds(220))
Check ($a.Passive -and !$b.Passive -and $c.Passive) 'Returning node preempted healthy leader'
$b.LastFailure='identity';$b.HttpStatus=401
Round $ids ($now.AddSeconds(221))
Round $ids ($now.AddSeconds(222))
Check (!$a.Passive -and $b.Passive -and $c.Passive) 'Failed identity retained leadership'
$nodes[$ids[2]].Wire.Received=@("00000000,00000000,2,80,$epoch,$($epoch+600),0,$epoch,00000000")
Step $ids[2] ($now.AddSeconds(225))
Check (!$c.Passive -and !$c.Remote) 'Foreign account accepted'
Round $ids ($now.AddSeconds(226))
Check (!$a.Passive -and $c.Passive) 'Two leaders after partition healed'
$c.Configured=$false
$nodes[$ids[2]].Wire.Received=@()
Step $ids[2] ($now.AddSeconds(227))
Check ($c.Passive -and !$c.Leader) 'Unconfigured client became leader'
$solo=Node
Sync-ClaudeElection $solo.State @{Transport=@{Peer=$solo.Wire}} $ids[0] $account
Check (!$solo.State.ElectionError -and $solo.Wire.Published) 'Transport bridge failed'
"PASS $account discovery, election, passive worker, reset and TTL, failover, cooldown, merge and identity"
