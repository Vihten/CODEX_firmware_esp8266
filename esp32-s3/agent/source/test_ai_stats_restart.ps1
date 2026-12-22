#requires -Version 5.1
$ErrorActionPreference='Stop'
. "$PSScriptRoot/agent_update.ps1"
. "$PSScriptRoot/agent_chat_ipc.ps1"
function Check($ok,$why) { if (!$ok) {throw $why} }
$previous='20261214,10,20,300,400,51,52,1797607761'
$current='20261221,0,-1,299,-1,61,-1,1797923615'
$pin='A'*64
$identity='B'*64
$peer='12345678'
$self='ABCDEF01'
$root=Join-Path $env:TEMP ('stats-'+[guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($root)
try {
    $row=@{id=$peer;name='Peer';trusted=$true;fingerprint=$pin;ai_stats=$previous}
    $snapshot=@{self_id=$self;self_fingerprint=$identity;agents=@($row)}
    $binding=@{name='Peer';fingerprint=$pin}
    $ctx=@{Client=$self;Name='Self';Peer=[pscustomobject]@{Pin=$identity};Transport=@{PreviousRoster=$snapshot};Applied=@{$peer=$binding}}
    $remote=[pscustomobject]@{id=$peer;name='Peer';pin=$pin;online=$false;ai_stats=''}
    function Get-ChatPeerRoster { $remote }
    function Get-ChatPeerCandidates { }
    function Read-Published {
        Publish-ChatRoster $root $ctx "$root/no-endpoint.json"
        (Read-ChatObject "$root/roster.json").agents[1]
    }
    $first=Read-Published
    Check ($first.ai_stats -ceq $previous -and !$first.online) 'Lost offline counters on restart'
    $remote.ai_stats=$current
    $new=Read-Published
    Check ($new.ai_stats -ceq '20261221,0,-1,299,400,61,-1,1797923615') 'Mixed weeks, quotas or genuine zero'
    Check ($new.ai_token_at.Split(',')[3] -eq '1797607761') 'Old total gained fresh timestamp'
    $ctx.Remove('StatsCache');$ctx.Remove('StatsLoaded');$remote.ai_stats=''
    $restored=Read-Published
    Check ($restored.ai_stats -ceq $new.ai_stats -and $restored.ai_token_at -ceq $new.ai_token_at) 'Second restart changed data'
    $remote.ai_stats='20261221,-1,8,-1,408,-1,54,1797923630'
    Check ((Read-Published).ai_stats -ceq '20261221,0,8,299,408,-1,54,1797923630') 'Same-week merge failed'
    $binding.fingerprint='D'*64
    $remote.pin=$binding.fingerprint
    $remote.ai_stats=''
    Check (!(Read-Published).ai_stats) 'Old counters crossed certificate change'
    $other=@{}
    Import-ChatStats $other $snapshot $self ('E'*64)
    Check (!$other.Count) 'Different local identity accepted'
    'PASS restart, offline, missing values, week change, corrections, timestamps, trust'
} finally {
    foreach ($name in 'roster.json','ai-history.json') { [IO.File]::Delete((Join-Path $root $name)) }
    [IO.Directory]::Delete($root)
}
