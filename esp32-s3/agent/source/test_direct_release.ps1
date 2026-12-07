# Exercise the release and management transports with a disposable publisher.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/agent_update.ps1"
function Check($value, $message) { if (-not $value) { throw $message } }
function Reject([scriptblock]$operation) {
    try { & $operation | Out-Null } catch { return }
    throw 'Operation unexpectedly succeeded'
}
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('direct-release-' + [guid]::NewGuid().ToString('N'))
$oldProfile = $env:LOCALAPPDATA
try {
    $env:LOCALAPPDATA = $tmp
    $root = Join-Path $tmp 'agent'
    $stage = Join-Path $root '.agent-update-stage'
    $release = Join-Path $tmp 'release'
    $first = 20261201130000L
    [void][IO.Directory]::CreateDirectory($root)
    $builder = Join-Path $PSScriptRoot '../../tool/build_agent_release.ps1'
    if (-not [IO.File]::Exists($builder)) { $builder = Join-Path $PSScriptRoot 'tool/build_agent_release.ps1' }
    & $builder -Version ($first + 1) -OutputDirectory $release
    Copy-Item "$release/agent-update-public.xml" $root
    foreach ($file in Get-AgentCodeFiles) { Copy-Item (Join-Path $PSScriptRoot $file) $root }
    [IO.File]::WriteAllText("$root/agent-version.txt", "$first")
    Check (Test-AgentUpdateReady $root) 'Readiness required board discovery'
    $expectedReleaseBase = 'https://raw.githubusercontent.com/Vihten/CODEX_firmware_esp8266/main/windows/agent-v2'
    $mode = 'valid'
    $requests = [Collections.Generic.List[string]]::new()
    $secret = 'ab' * 32
    $target = 1
    function Invoke-AgentUpdateRequest([uri]$Uri, [string]$Body, [int]$Maximum) {
        $requests.Add($Uri.AbsoluteUri)
        if ($Uri.AbsoluteUri -ceq "$expectedReleaseBase/manifest.json") {
            Check (!$Body -and $Maximum -eq 8192) 'Manifest request cap or method'
            $manifest = [IO.File]::ReadAllText("$release/manifest.json") | ConvertFrom-Json
            if ($mode -eq 'signature') { $manifest.version++ }
            if ($mode -eq 'oversize') { $manifest.size = 48MB + 1 }
            return ,[Text.Encoding]::UTF8.GetBytes(($manifest | ConvertTo-Json))
        }
        if ($Uri.AbsoluteUri -ceq "$expectedReleaseBase/package.zip") {
            $bytes = [IO.File]::ReadAllBytes("$release/package.zip")
            Check (!$Body -and $Maximum -eq $bytes.Length) 'Package cap must equal signed size'
            if ($mode -eq 'hash') { $bytes[0] = $bytes[0] -bxor 1 }
            return ,$bytes
        }
        if ($Uri.AbsoluteUri -ceq 'http://127.0.0.1/agent-update-challenge') {
            return ,[Text.Encoding]::ASCII.GetBytes(('{"device":"ABCDEF","nonce":"' + ('12'*16) + '"}'))
        }
        Check ($Uri.AbsoluteUri -ceq 'http://127.0.0.1/agent-update-poll') "Unexpected URL $Uri"
        Check ($Body -match 'client=([0-9A-F]+).*nonce=([0-9a-f]+)&mac=') 'Invalid poll'
        $client = $Matches[1]; $nonce = $Matches[2]
        $hmac = [Security.Cryptography.HMACSHA256]::new((ConvertFrom-AgentHex $secret))
        try { $mac = [BitConverter]::ToString($hmac.ComputeHash([Text.Encoding]::ASCII.GetBytes("LFAU1`nABCDEF`n$client`n$nonce`n$target`n"))).Replace('-','').ToLowerInvariant() }
        finally { $hmac.Dispose() }
        if ($mode -eq 'tamper') { $mac = '00'*32 }
        return ,[Text.Encoding]::ASCII.GetBytes((@{device='ABCDEF';version=$target;nonce=$nonce;mac=$mac} | ConvertTo-Json))
    }
    Check (Save-AgentRemoteUpdate $root $stage -Direct -Receipt 'test') 'Offline signed release not staged'
    Check ([IO.File]::ReadAllText("$stage/.poll-receipt") -ceq 'test') 'Missing validated receipt'
    foreach ($mode in @('signature','oversize','hash')) {
        $requests.Clear()
        Reject { Save-AgentRemoteUpdate $root $stage -Direct }
        Check ($requests.Count -eq (1 + [int]($mode -eq 'hash'))) 'Invalid manifest fetched package'
    }
    Check (![IO.File]::Exists("$stage/.poll-receipt")) 'Invalid stage retained a ready receipt'
    $mode = 'valid'
    foreach ($path in @("$root/.agent-update-failed-version.txt", "$root/agent-version.txt")) {
        [IO.File]::WriteAllText($path, [string]($first + 1))
        $requests.Clear()
        Check (!(Save-AgentRemoteUpdate $root $stage -Direct) -and $requests.Count -eq 1) 'Fetched suppressed version'
        [IO.File]::Delete($path)
    }
    [IO.File]::WriteAllText("$root/agent-version.txt", "$first")
    $requests.Clear()
    $lock = Open-AgentPollLock $root
    try { Reject { Save-AgentRemoteUpdate $root $stage -Direct } } finally { $lock.Dispose() }
    [IO.File]::WriteAllText("$root/.hub-management-required",'')
    Reject { Save-AgentRemoteUpdate $root $stage -Direct }
    [IO.File]::Delete("$root/.hub-management-required")
    $offer = [pscustomobject]@{version=0;action='rename';action_id=2;name_hex='6465736b'}
    Save-AgentPollAction $root $offer 'ABCDEF'
    Check (!(Save-AgentRemoteUpdate $root $stage -Direct)) 'Pending action lost priority'
    Check ($requests.Count -eq 0) 'Binding, lock, or action allowed release traffic'
    [IO.File]::Delete((Get-AgentActionPath $root))
    [IO.File]::WriteAllText("$root/controller-endpoint.json",'{"Host":"127.0.0.1","HttpPort":80,"Device":"ABCDEF","Account":"53197668"}')
    [IO.File]::WriteAllText("$root/agent-update-identity.json",(@{device='ABCDEF';secret=$secret} | ConvertTo-Json))
    foreach ($version in @(($first - 1),$first)) {
        [IO.File]::WriteAllText("$root/agent-version.txt", "$version")
        $requested = $false
        Check (!(Save-AgentRemoteUpdate $root $stage -CheckRequested ([ref]$requested))) 'Trigger reported staged'
        Check ($requested -eq ($version -eq $first)) 'Wrong trigger capability boundary'
    }
    $requested = $false
    $mode = 'tamper'
    Reject { Save-AgentRemoteUpdate $root $stage -CheckRequested ([ref]$requested) }
    Check (!$requested) 'Unauthenticated trigger accepted'
    $mode = 'valid'
    $ctx = Get-AgentRemovalContext $root ([pscustomobject]@{device='ABCDEF'})
    Check (!(Save-AgentRemoteUpdate $root $stage $ctx -CheckRequested ([ref]$requested)) -and !$requested) 'Removal ACK scheduled release'
    $target = $first + 1
    Check (!(Save-AgentRemoteUpdate $root $stage -CheckRequested ([ref]$requested)) -and !$requested) 'Embedded offer bypassed new source policy'
    [IO.File]::WriteAllText("$root/agent-version.txt", [string]($first - 1))
    $expectedReleaseBase = 'http://127.0.0.1/agent-update'
    Check (Save-AgentRemoteUpdate $root $stage) 'Older client lost its explicit embedded release offer'
    'PASS: offline signed release, fixed URLs and bounds, version floor, stage receipt, queue, lock, pin and authenticated capability boundary.'
} finally {
    $env:LOCALAPPDATA = $oldProfile
    if ([IO.Path]::GetDirectoryName($tmp) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($tmp) -cmatch '^direct-release-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $tmp -Recurse -Force
    }
}
