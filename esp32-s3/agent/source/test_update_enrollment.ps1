$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent_update.ps1')
function Assert($Value, [string]$Label) { if (-not $Value) { throw "FAIL: $Label" } }
function Reject([scriptblock]$Action, [string]$Label) {
    $rejected = $false
    try { & $Action | Out-Null } catch { $rejected = $true }
    Assert $rejected $Label
}
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('lfau-enroll-' + [guid]::NewGuid().ToString('N'))
$root = Join-Path $testRoot 'agent'
$stage = Join-Path $testRoot 'stage'
$script:secret = 'ab' * 32
$script:mode = 'valid'
$script:enrollments = 0
$script:challenges = 0
$script:polls = 0
$script:status = 403
$script:failAt = 'poll'
$script:rejectRemaining = 0
$transport = ${function:Invoke-AgentUpdateRequest}
try {
    [void][IO.Directory]::CreateDirectory($root)
    foreach ($name in Get-AgentCodeFiles) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $root }
    [IO.File]::WriteAllText((Join-Path $root 'agent-update-public.xml'), 'test presence only')
    [IO.File]::WriteAllText((Join-Path $root 'agent-version.txt'), '1')
    $endpointPath = Join-Path $root 'controller-endpoint.json'
    $endpoint = '{"Host":"10.0.0.1","HttpPort":80,"Device":"EB2198","Account":"53197668"}'
    [IO.File]::WriteAllText($endpointPath, $endpoint)
    $identityPath = Join-Path $root 'agent-update-identity.json'
    Assert (Test-AgentUpdateReady $root) 'Readiness without identity'
    [IO.File]::Delete((Join-Path $root 'agent-update-public.xml'))
    Assert (-not (Test-AgentUpdateReady $root)) 'Public pin still required'
    [IO.File]::WriteAllText((Join-Path $root 'agent-update-public.xml'), 'test presence only')
    function Invoke-AgentUpdateRequest([uri]$Uri, [string]$Body, [int]$Maximum) {
        Assert ($Uri.Host -ceq '10.0.0.1' -and $Uri.Port -eq 80 -and $Maximum -eq 4096) 'Pinned endpoint and response bound'
        if ($Uri.AbsolutePath -ceq '/agent-update-enroll') {
            $script:enrollments++
            Assert ($Body -cmatch '\Aclient=([0-9A-F]{8})&account=53197668\z') 'Exact no-key enrollment body'
            if ($mode -eq 'offline') { throw 'Known online agent required' }
            if ($mode -eq 'json') { return ,[Text.Encoding]::UTF8.GetBytes('{') }
            $device = if ($mode -eq 'device') { 'AABBCC' } else { 'EB2198' }
            $value = if ($mode -eq 'secret') { 'AB' * 32 } else { $secret }
            return ,[Text.Encoding]::UTF8.GetBytes((@{ device = $device; secret = $value } | ConvertTo-Json))
        }
        if ($Uri.AbsolutePath -ceq '/agent-update-challenge') {
            $script:challenges++
            Assert ($Body -cmatch '\Aclient=[0-9A-F]{8}&account=53197668\z') 'Unchanged challenge body'
            $point = 'challenge'
        } else {
            Assert ($Uri.AbsolutePath -ceq '/agent-update-poll') 'No download for authenticated no-op'
            $script:polls++
            $point = 'poll'
        }
        if ($rejectRemaining -gt 0 -and $point -eq $failAt) {
            $script:rejectRemaining--
            $failure = [InvalidOperationException]::new('Mock HTTP failure')
            $failure.Data['AgentUpdateHttpStatus'] = $status
            throw $failure
        }
        if ($point -eq 'challenge') {
            return ,[Text.Encoding]::UTF8.GetBytes((@{ device = 'EB2198'; nonce = '12' * 16 } | ConvertTo-Json))
        }
        Assert ($Body -cmatch '\Aclient=([0-9A-F]{8})&version=1&account=53197668&nonce=([0-9a-f]{64})&mac=([0-9a-f]{64})&manage=1\z') 'Management-capable nonce64 poll body'
        $client = $Matches[1]; $nonce = $Matches[2]; $mac = $Matches[3]
        $hmac = [Security.Cryptography.HMACSHA256]::new((ConvertFrom-AgentHex $secret))
        try {
            $expected = -join ($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes("LFAU1-POLL`nEB2198`n$client`n$nonce`n1`nMANAGE`n1`n")) | ForEach-Object { $_.ToString('x2') })
            Assert ($mac -ceq $expected) 'Poll uses enrolled secret'
            $replyMac = -join ($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes("LFAU1`nEB2198`n$client`n$nonce`n0`n")) | ForEach-Object { $_.ToString('x2') })
        } finally { $hmac.Dispose() }
        if ($mode -eq 'mac') { $replyMac = '00' * 32 }
        return ,[Text.Encoding]::UTF8.GetBytes((@{ device = 'EB2198'; version = 0; nonce = $nonce; mac = $replyMac } | ConvertTo-Json))
    }
    Assert (-not (Save-AgentRemoteUpdate $root $stage)) 'Missing identity automatically enrolls and polls'
    Assert ($enrollments -eq 1 -and $polls -eq 1) 'First poll enrollment count'
    $before = (Get-FileHash -LiteralPath $identityPath).Hash
    $identity = [IO.File]::ReadAllText($identityPath) | ConvertFrom-Json
    Assert ($identity.device -ceq 'EB2198' -and $identity.secret -ceq $secret) 'Cached identity'
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    foreach ($path in @($root, $identityPath)) {
        $acl = Get-Acl -LiteralPath $path
        Assert ($acl.AreAccessRulesProtected -or $path -eq $identityPath) 'Directory ACL protected'
        Assert (@($acl.Access).Count -eq 1 -and $acl.Access[0].IdentityReference.Translate([Security.Principal.SecurityIdentifier]) -eq $sid) 'Secret accessible only to current user'
    }
    Assert (-not (Save-AgentRemoteUpdate $root $stage)) 'Cached poll succeeds'
    Assert ($enrollments -eq 1 -and (Get-FileHash -LiteralPath $identityPath).Hash -ceq $before) 'Valid cache reused without rewriting'
    foreach ($script:failAt in @('poll', 'challenge')) {
        $script:secret = if ($failAt -eq 'poll') { 'cd' * 32 } else { 'ef' * 32 }
        $script:rejectRemaining = 1
        $oldEnrollments = $enrollments; $oldChallenges = $challenges
        Assert (-not (Save-AgentRemoteUpdate $root $stage)) 'Stale enrollment refreshed on 403'
        Assert ($enrollments -eq $oldEnrollments + 1 -and $challenges -eq $oldChallenges + 2) 'One refresh and fresh challenge'
    }
    $script:rejectRemaining = 2
    $oldEnrollments = $enrollments
    Reject { Save-AgentRemoteUpdate $root $stage } 'Repeated 403 stops'
    Assert ($enrollments -eq $oldEnrollments + 1 -and $rejectRemaining -eq 0) 'Refresh bounded to once'
    $before = (Get-FileHash -LiteralPath $identityPath).Hash
    foreach ($script:mode in @('device', 'secret', 'json', 'offline')) {
        $script:rejectRemaining = 1
        Reject { Save-AgentRemoteUpdate $root $stage } 'Bad enrollment rejected'
        Assert ((Get-FileHash -LiteralPath $identityPath).Hash -ceq $before) 'Rejected refresh preserves existing cache'
    }
    $script:mode = 'valid'; $script:status = 500; $script:rejectRemaining = 1
    $oldEnrollments = $enrollments
    Reject { Save-AgentRemoteUpdate $root $stage } 'Non-403 HTTP error propagated'
    $script:mode = 'mac'; $script:rejectRemaining = 0
    Reject { Save-AgentRemoteUpdate $root $stage } 'Bad poll MAC rejected'
    Assert ($enrollments -eq $oldEnrollments) 'No enrollment retry for HTTP 500 or bad MAC'
    $script:mode = 'valid'
    foreach ($bad in @($endpoint.Replace('EB2198', 'bad'), $endpoint.Replace('53197668', '00000000'), $endpoint.Replace('10.0.0.1', 'example.com'))) {
        [IO.File]::WriteAllText($endpointPath, $bad)
        Reject { Save-AgentRemoteUpdate $root $stage } 'Invalid endpoint rejected before network'
    }
    Assert ($enrollments -eq $oldEnrollments) 'Invalid pin never enrolls'
    [IO.File]::WriteAllText($endpointPath, $endpoint)
    foreach ($badCache in @('{', '{"device":"AABBCC","secret":"bad"}')) {
        [IO.File]::WriteAllText($identityPath, $badCache)
        Assert (-not (Save-AgentRemoteUpdate $root $stage)) 'Invalid local cache repaired automatically'
    }
    Assert (-not (Test-Path -LiteralPath $stage)) 'No package staged by enrollment'
    # Exercise real transport error classification against an isolated loopback socket.
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $server = [PowerShell]::Create()
    try {
        [void]$server.AddScript({ param($Listener)
            $peer = $Listener.AcceptTcpClient()
            try {
                $stream = $peer.GetStream()
                $buffer = [byte[]]::new(4096)
                [void]$stream.Read($buffer, 0, $buffer.Length)
                $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 403 Forbidden`r`nContent-Length: 0`r`nConnection: close`r`n`r`n")
                $stream.Write($bytes, 0, $bytes.Length)
            } finally { $peer.Dispose() }
        }).AddArgument($listener)
        $pending = $server.BeginInvoke()
        $caught = $false
        try { & $transport "http://127.0.0.1:$($listener.LocalEndpoint.Port)/" '' 4096 | Out-Null }
        catch { $caught = $_.Exception.Data['AgentUpdateHttpStatus'] -eq 403 }
        Assert $caught 'Real HTTP 403 classified for refresh'
        $server.EndInvoke($pending) | Out-Null
    } finally { $listener.Stop(); $server.Dispose() }
    Write-Host 'PASS: no-key automatic enrollment/cache, readiness without identity, private ACL, endpoint validation, nonce64/HMAC, bounded 403 refresh, invalid response/cache handling, real loopback 403. No LAN or installed-agent access.'
} finally {
    $full = [IO.Path]::GetFullPath($testRoot)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not $full.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe cleanup' }
    if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
}
