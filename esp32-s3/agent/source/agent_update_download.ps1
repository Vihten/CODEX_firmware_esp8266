param([Parameter(Mandatory = $true)][string]$Root)
$ErrorActionPreference = 'Stop'
. (Join-Path $Root 'agent_update.ps1')
try {
    $stage = Join-Path $Root '.agent-update-stage'
    $requested = $false
    if (Save-AgentRemoteUpdate $Root $stage -CheckRequested ([ref]$requested)) { exit 42 }
    if ($requested -and (Save-AgentRemoteUpdate $Root $stage -Direct)) { exit 42 }
    exit 0
} catch { Write-Error $_ -ErrorAction Continue; exit 1 }
