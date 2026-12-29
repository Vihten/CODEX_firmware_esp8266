# Remote packages can replace only this fixed code set. Keys and state never enter it.
function Get-AgentCodeFiles {
    @('codex_lan_agent.ps1', 'start_agent_supervisor.ps1', 'agent_metadata.ps1',
      'weekly_tokens.ps1', 'agent_chat_ipc.ps1', 'agent_chat_ui.ps1',
      'agent_update.ps1', 'agent_update_download.ps1', 'agent_update_restart.ps1', 'agent-version.txt')
}

function Test-AgentUpdateReady([string]$Root) {
    try { [void](Get-AgentHubBinding $Root) } catch { return $false }
    foreach ($name in @('agent_update.ps1', 'agent_update_download.ps1', 'agent_update_restart.ps1', 'agent-update-public.xml', 'agent-version.txt')) {
        $path = Join-Path $Root $name
        Assert-AgentPlainPath $path
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    }
    $true
}

function Get-AgentSupervisorArguments($Parameters, [string]$Root) {
    $expected = @('CollectorHost', 'Port', 'DirectHost', 'DirectPort', 'DirectHttpPort', 'LogPath', 'InstanceName')
    if (@($Parameters.PSObject.Properties.Name | Where-Object { $_ -notin $expected }).Count -or $Parameters.PSObject.Properties.Count -eq 0) { throw 'Invalid supervisor parameters' }
    foreach ($name in @('CollectorHost', 'DirectHost', 'InstanceName')) {
        if ([string]$Parameters.$name -cnotmatch '\A[a-zA-Z0-9._:-]+\z') { throw 'Invalid supervisor identity/host' }
    }
    foreach ($name in @('Port', 'DirectPort', 'DirectHttpPort')) {
        if ([string]$Parameters.$name -cnotmatch '\A[0-9]+\z' -or $Parameters.$name -lt 1 -or $Parameters.$name -gt 65535) { throw 'Invalid supervisor port' }
    }
    if ([string]$Parameters.InstanceName -cnotmatch '\A[a-zA-Z0-9_-]+\z') { throw 'Invalid supervisor mutex name' }
    $logPath = [IO.Path]::GetFullPath([string]$Parameters.LogPath)
    $supervisor = Join-Path $Root 'start_agent_supervisor.ps1'
    foreach ($value in @($logPath, $supervisor)) {
        if ($value.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0 -or $value.EndsWith('\') -or $value.Contains('"')) { throw 'Invalid launch path' }
    }
    # -File receives literal arguments; no interpolated PowerShell command is evaluated.
    "-NoProfile -ExecutionPolicy Bypass -File `"$supervisor`" -CollectorHost $($Parameters.CollectorHost) -Port $($Parameters.Port) -DirectHost $($Parameters.DirectHost) -DirectPort $($Parameters.DirectPort) -DirectHttpPort $($Parameters.DirectHttpPort) -LogPath `"$logPath`" -InstanceName $($Parameters.InstanceName)"
}

function Assert-AgentPlainPath([string]$Path) {
    $item = [IO.Path]::GetFullPath($Path)
    while ($item) {
        if (Test-Path -LiteralPath $item) {
            if ((Get-Item -LiteralPath $item -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Reparse path rejected' }
        }
        $parent = [IO.Path]::GetDirectoryName($item)
        if ($parent -eq $item) { break }
        $item = $parent
    }
}

function Write-AgentDurable([string]$Path, [byte[]]$Bytes) {
    Assert-AgentPlainPath $Path
    $temp = "$Path.new"
    Assert-AgentPlainPath $temp
    $stream = [IO.FileStream]::new($temp, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None, 4096, [IO.FileOptions]::WriteThrough)
    try { $stream.Write($Bytes, 0, $Bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [System.Management.Automation.Language.NullString]::Value) }
    else { [IO.File]::Move($temp, $Path) }
}

function ConvertTo-AgentVersion($Value) {
    if ($null -eq $Value -or $Value -is [string] -or $Value -is [bool] -or
        [string]$Value -cnotmatch '\A[0-9]+\z') { throw 'Invalid integer' }
    $number = [decimal]$Value
    if ($number -lt 1 -or $number -gt 9007199254740991) { throw 'Unsafe version' }
    [long]$number
}

function Get-AgentInstalledVersion([string]$Root) {
    Assert-AgentPlainPath (Join-Path $Root 'agent-version.txt')
    $raw = [IO.File]::ReadAllText((Join-Path $Root 'agent-version.txt')).Trim()
    if ($raw -cnotmatch '\A[0-9]+\z') { throw 'Invalid installed version' }
    ConvertTo-AgentVersion ([decimal]$raw)
}

function Get-AgentFailedVersion([string]$Root) {
    $path = Join-Path $Root '.agent-update-failed-version.txt'
    Assert-AgentPlainPath $path
    if (-not [IO.File]::Exists($path)) { return 0L }
    $raw = [IO.File]::ReadAllText($path).Trim()
    if ($raw -cnotmatch '\A[0-9]+\z') { throw 'Invalid failed release state' }
    ConvertTo-AgentVersion ([decimal]$raw)
}

function Read-AgentSignedManifest([string]$Root, [byte[]]$Bytes) {
    if ($Bytes.Length -gt 8192) { throw 'Manifest too large' }
    Assert-AgentPlainPath (Join-Path $Root 'agent-update-public.xml')
    $m = [Text.Encoding]::UTF8.GetString($Bytes) | ConvertFrom-Json
    if (($m.schema -isnot [int] -and $m.schema -isnot [long]) -or $m.schema -ne 1 -or (($m.PSObject.Properties.Name | Sort-Object) -join ',') -cne 'schema,sha256,signature,size,version') { throw 'Manifest schema' }
    if ($m.version -isnot [int] -and $m.version -isnot [long]) { throw 'Manifest version' }
    $version = ConvertTo-AgentVersion $m.version
    if (($m.size -isnot [int] -and $m.size -isnot [long]) -or $m.size -lt 1 -or $m.size -gt 48MB) { throw 'Package size bound' }
    if ($m.signature -isnot [string] -or $m.sha256 -isnot [string] -or $m.sha256 -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Invalid digest' }
    $rsa = [Security.Cryptography.RSACryptoServiceProvider]::new()
    $rsa.PersistKeyInCsp = $false
    try {
        $rsa.FromXmlString([IO.File]::ReadAllText((Join-Path $Root 'agent-update-public.xml')))
        if ($rsa.KeySize -lt 2048 -or -not $rsa.PublicOnly) { throw 'Invalid public key' }
        $signed = [Text.Encoding]::UTF8.GetBytes("LFAU1`n$version`n$($m.size)`n$($m.sha256)`n")
        if (-not $rsa.VerifyData($signed, 'SHA256', [Convert]::FromBase64String($m.signature))) { throw 'Invalid signature' }
    } finally { $rsa.Dispose() }
    return $m
}

function Test-AgentPackage([string]$Root, [string]$Stage, [long]$InstalledVersion) {
    foreach ($path in @($Root, $Stage, (Join-Path $Root 'agent-update-public.xml'), (Join-Path $Stage 'manifest.json'), (Join-Path $Stage 'package.zip'))) { Assert-AgentPlainPath $path }
    $manifestPath = Join-Path $Stage 'manifest.json'
    if ((Get-Item -LiteralPath $manifestPath).Length -gt 8192) { throw 'Manifest too large' }
    $m = Read-AgentSignedManifest $Root ([IO.File]::ReadAllBytes($manifestPath))
    $version = $m.version
    if ($version -le $InstalledVersion) { throw 'Downgrade or replay' }
    $zipPath = Join-Path $Stage 'package.zip'
    if ((Get-Item -LiteralPath $zipPath).Length -ne $m.size -or (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne $m.sha256) { throw 'Package digest/size mismatch' }
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        $seen = @{}
        $files = @{}
        $total = 0L
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName
            if ($name -notin (Get-AgentCodeFiles) -or $seen.ContainsKey($name) -or
                $name -match '[/\\:]' -or (($entry.ExternalAttributes -shr 16) -band 0xF000) -notin @(0, 0x8000) -or
                ($entry.ExternalAttributes -band 0x410) -ne 0) { throw 'ZIP entry rejected' }
            $seen[$name] = $true
            $total += $entry.Length
            if ($entry.Length -lt 1 -or $total -gt 72MB) { throw 'Expanded bound' }
            $inputStream = $entry.Open()
            $memory = [IO.MemoryStream]::new()
            try {
                $buffer = [byte[]]::new(8192)
                while (($count = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    if ($memory.Length + $count -gt $entry.Length) { throw 'ZIP length mismatch' }
                    $memory.Write($buffer, 0, $count)
                }
                if ($memory.Length -ne $entry.Length) { throw 'Truncated ZIP' }
                $files[$name.ToLowerInvariant()] = $memory.ToArray()
            } finally { $inputStream.Dispose(); $memory.Dispose() }
        }
        if ($seen.Count -ne (Get-AgentCodeFiles).Count) { throw 'Missing ZIP entry' }
        $packagedVersion = [Text.Encoding]::UTF8.GetString($files['agent-version.txt']).Trim()
        if ($packagedVersion -cne [string]$version) { throw 'Package version mismatch' }
        [pscustomobject]@{ Version = $version; Files = $files }
    } finally { $zip.Dispose() }
}

function Restore-AgentUpdate([string]$Root) {
    $journal = Join-Path $Root '.agent-update-journal.json'
    Assert-AgentPlainPath $journal
    if (-not (Test-Path -LiteralPath $journal)) { return }
    # Journal contents never choose paths: recovery always restores the complete fixed set.
    foreach ($name in Get-AgentCodeFiles) {
        $backup = Join-Path $Root ".agent-update-backup/$name"
        Assert-AgentPlainPath $backup
        if (-not (Test-Path -LiteralPath $backup -PathType Leaf)) { throw "Missing recovery backup: $name" }
    }
    foreach ($name in Get-AgentCodeFiles) {
        Write-AgentDurable (Join-Path $Root $name) ([IO.File]::ReadAllBytes((Join-Path $Root ".agent-update-backup/$name")))
    }
    [IO.File]::Delete($journal)
}

function Install-AgentStagedUpdate([string]$Root, [string]$Stage) {
    if (Test-Path -LiteralPath (Join-Path $Root '.agent-update-journal.json')) { throw 'Recovery required' }
    $floor = [Math]::Max((Get-AgentInstalledVersion $Root), (Get-AgentFailedVersion $Root))
    $package = Test-AgentPackage $Root $Stage $floor
    $backup = Join-Path $Root '.agent-update-backup'
    Assert-AgentPlainPath $backup
    [void][IO.Directory]::CreateDirectory($backup)
    foreach ($name in Get-AgentCodeFiles) {
        Assert-AgentPlainPath (Join-Path $Root $name)
        Write-AgentDurable (Join-Path $backup $name) ([IO.File]::ReadAllBytes((Join-Path $Root $name)))
    }
    Write-AgentDurable (Join-Path $Root '.agent-update-journal.json') ([Text.Encoding]::UTF8.GetBytes('{"pending":true}'))
    try {
        # From here a rollback may be needed. Preflight, backup and worker-stop failures remain retryable.
        Write-AgentDurable (Join-Path $Root '.agent-update-failed-version.txt') ([Text.Encoding]::ASCII.GetBytes([string]$package.Version))
        foreach ($name in Get-AgentCodeFiles) { Write-AgentDurable (Join-Path $Root $name) $package.Files[$name] }
    } catch { Restore-AgentUpdate $Root; throw }
}

function Complete-AgentUpdate([string]$Root) {
    $path = Join-Path $Root '.agent-update-journal.json'
    Assert-AgentPlainPath $path
    [IO.File]::Delete($path)
}

function Invoke-AgentUpdateRequest([uri]$Uri, [string]$Body, [int]$Maximum) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $request = [Net.HttpWebRequest]::Create($Uri)
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $bulk = $Maximum -gt 512KB
    $deadlineSeconds = if ($bulk) { 180 } else { 10 }
    $request.Timeout = if ($bulk) { 15000 } else { 4000 }
    $request.ReadWriteTimeout = $request.Timeout
    $request.KeepAlive = $false
    if ($Body) {
        $request.Method = 'POST'
        $request.ContentType = 'application/x-www-form-urlencoded'
        $bytes = [Text.Encoding]::ASCII.GetBytes($Body)
        $request.ContentLength = $bytes.Length
        $stream = $request.GetRequestStream()
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
    }
    try {
        $response = $request.GetResponse()
        try {
            if ([int]$response.StatusCode -ne 200 -or $response.ContentLength -gt $Maximum) { throw 'HTTP response rejected' }
            $stream = $response.GetResponseStream()
            $memory = [IO.MemoryStream]::new()
            try {
                $buffer = [byte[]]::new(8192)
                while (($count = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    if ($timer.Elapsed.TotalSeconds -gt $deadlineSeconds) { throw 'HTTP deadline exceeded' }
                    if ($memory.Length + $count -gt $Maximum) { throw 'HTTP response too large' }
                    $memory.Write($buffer, 0, $count)
                }
                return ,$memory.ToArray()
            } finally { $memory.Dispose(); $stream.Dispose() }
        } finally { $response.Dispose() }
    } catch [Net.WebException] {
        $httpError = $_.Exception
        while ($httpError -isnot [Net.WebException] -and $null -ne $httpError.InnerException) { $httpError = $httpError.InnerException }
        if ($null -ne $httpError.Response) {
            $failure = [InvalidOperationException]::new('Agent update HTTP request failed', $httpError)
            try { $failure.Data['AgentUpdateHttpStatus'] = [int]$httpError.Response.StatusCode }
            finally { $httpError.Response.Dispose() }
            throw $failure
        }
        throw
    } finally { $request.Abort() }
}

function Get-AgentUpdateIdentity([string]$Root, [string]$Base, [string]$Device, [string]$Client, [switch]$Refresh) {
    $path = Join-Path $Root 'agent-update-identity.json'
    Assert-AgentPlainPath $path
    if (-not $Refresh -and (Test-Path -LiteralPath $path -PathType Leaf)) {
        try {
            $cached = [IO.File]::ReadAllText($path) | ConvertFrom-Json
            if ($cached.device -ieq $Device -and $cached.secret -cmatch '\A[0-9a-f]{64}\z') { return $cached }
        } catch { }
    }
    $bytes = Invoke-AgentUpdateRequest "$Base/agent-update-enroll" "client=$Client&account=53197668" 4096
    $identity = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
    if ($identity.device -ine $Device -or $identity.secret -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Enrollment rejected: identity mismatch' }
    # Restrict inheritance before writing either the secret or its atomic-write sibling.
    $acl = [IO.Directory]::GetAccessControl($Root, [Security.AccessControl.AccessControlSections]::Access)
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($access in @($acl.Access)) { [void]$acl.RemoveAccessRuleAll($access) }
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
    [IO.Directory]::SetAccessControl($Root, $acl)
    Write-AgentDurable $path ([Text.Encoding]::UTF8.GetBytes((@{ device = $Device.ToUpperInvariant(); secret = $identity.secret } | ConvertTo-Json -Compress)))
    $identity
}

function Get-AgentManagementClient {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$env:COMPUTERNAME-$env:USERNAME")),0,4).Replace('-','') }
    finally { $sha.Dispose() }
}

function Get-AgentHubBinding([string]$Root) {
    $path = Join-Path $Root 'hub-management.json'
    Assert-AgentPlainPath $path
    if (-not (Test-Path -LiteralPath $path)) {
        if (Test-Path -LiteralPath (Join-Path $Root '.hub-management-required')) { throw 'Pinned hub binding is missing. Import the invitation again.' }
        return
    }
    try {
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl = [IO.File]::GetAccessControl($path)
        if (-not $acl.AreAccessRulesProtected -or -not $acl.GetOwner([Security.Principal.SecurityIdentifier]).Equals($sid) -or
            @($acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]) | Where-Object { -not $_.IdentityReference.Equals($sid) }).Count) { throw 'ACL' }
        if ((Get-Item -LiteralPath $path).Length -gt 4096) { throw 'Size' }
        $b = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
        $ip = $null
        if (($b.PSObject.Properties.Name | Sort-Object) -join ',' -cne 'Account,client,Device,Host,HttpPort,secret' -or
            $b.Host -isnot [string] -or -not [Net.IPAddress]::TryParse($b.Host,[ref]$ip) -or $ip.AddressFamily -ne 'InterNetwork' -or
            $ip.ToString() -cne $b.Host -or $b.Host -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|127\.)' -or
            ($b.HttpPort -isnot [int] -and $b.HttpPort -isnot [long]) -or $b.HttpPort -lt 1 -or $b.HttpPort -gt 65535 -or
            $b.Device -isnot [string] -or $b.Device -cnotmatch '\A[0-9A-Fa-f]{6}\z' -or
            $b.Account -isnot [string] -or $b.Account -cne '53197668' -or $b.secret -isnot [string] -or $b.secret -cnotmatch '\A[0-9a-f]{64}\z' -or
            $b.client -isnot [string] -or $b.client -cne (Get-AgentManagementClient)) { throw 'Fields' }
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $scope = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes(
            "$($b.Host):$($b.HttpPort)/$($b.Device.ToUpperInvariant())/$($b.client)/$($b.secret)"))).Replace('-','') }
        finally { $sha.Dispose() }
        $b | Add-Member NoteProperty Scope $scope
        return $b
    } catch { throw 'Invalid private hub-management.json binding.' }
}

function Open-AgentManagementGuard([string]$Root) {
    $path = Join-Path $Root '.management-binding.lock'
    Assert-AgentPlainPath $path
    [IO.File]::Open($path,'OpenOrCreate','ReadWrite','ReadWrite')
}

function Open-AgentPollLock([string]$Root) {
    $path = Join-Path $Root '.management-poll.lock'
    Assert-AgentPlainPath $path
    [IO.File]::Open($path,'OpenOrCreate','ReadWrite','None')
}

function Get-AgentManagementEndpoint([string]$Root) {
    $binding = Get-AgentHubBinding $Root
    if ($binding) { return $binding }
    $path = Join-Path $Root 'controller-endpoint.json'
    Assert-AgentPlainPath $path
    [IO.File]::ReadAllText($path) | ConvertFrom-Json
}

function Get-AgentRemovalContext([string]$Root,$State) {
    $endpoint = Get-AgentManagementEndpoint $Root
    if ($State.device -ine $endpoint.Device -or "$($State.scope)" -cne "$($endpoint.Scope)") { throw 'Management binding changed' }
    $identity = if ($endpoint.Scope) { $endpoint } else {
        $path = Join-Path $Root 'agent-update-identity.json'
        Assert-AgentPlainPath $path
        [IO.File]::ReadAllText($path) | ConvertFrom-Json
    }
    $version = if ($State.PSObject.Properties['version']) { $State.version } else { Get-AgentInstalledVersion $Root }
    [pscustomobject]@{Version=$version;Endpoint=$endpoint;Identity=$identity}
}

function Save-AgentReleaseFiles([string]$Root, [string]$Stage, [string]$Base, [long]$Version,
    [long]$Target, [string]$Scope, [string]$Receipt) {
    $bytes = Invoke-AgentUpdateRequest "$Base/manifest.json" '' 8192
    $manifest = Read-AgentSignedManifest $Root $bytes
    if ($Target -and $Target -ne $manifest.version) { throw 'Target version mismatch' }
    if ($manifest.version -le [Math]::Max($Version, (Get-AgentFailedVersion $Root))) { return $false }
    $zip = Invoke-AgentUpdateRequest "$Base/package.zip" '' $manifest.size
    Assert-AgentPlainPath $Stage
    [void][IO.Directory]::CreateDirectory($Stage)
    $stamp = Join-Path $Stage '.poll-receipt'
    Assert-AgentPlainPath $stamp
    [IO.File]::Delete($stamp)
    Write-AgentDurable (Join-Path $Stage 'manifest.json') $bytes
    Write-AgentDurable (Join-Path $Stage 'package.zip') $zip
    [void](Test-AgentPackage $Root $Stage $Version)
    Write-AgentDurable (Join-Path $Stage '.management-scope') ([Text.Encoding]::ASCII.GetBytes($Scope))
    Write-AgentDurable $stamp ([Text.Encoding]::ASCII.GetBytes($Receipt))
    return $true
}

function Save-AgentRemoteUpdate([string]$Root, [string]$Stage, $Context = $null,
    [switch]$Direct, [ref]$CheckRequested, [string]$Receipt = '') {
    if ($null -ne $CheckRequested) { $CheckRequested.Value = $false }
    $guard = Open-AgentManagementGuard $Root
    try {
        $pollLock = Open-AgentPollLock $Root
        try {
            if ($Direct) {
                if ($null -ne $Context -or (Get-AgentHubBinding $Root)) { return $false }
                $version = Get-AgentInstalledVersion $Root
                if ($version -lt 20261201130000) { return $false }
                $state = Read-AgentActionState $Root
                if (($state -and -not $state.confirmed) -or [IO.File]::Exists((Join-Path $Root '.agent-update-journal.json'))) { return $false }
                return Save-AgentReleaseFiles $Root $Stage 'https://raw.githubusercontent.com/Vihten/CODEX_firmware_esp8266/main/windows/agent-v2' $version 0 '' $Receipt
            }
            Invoke-AgentBoundPoll $Root $Stage $Context $CheckRequested $Receipt
        } finally { $pollLock.Dispose() }
    } finally { $guard.Dispose() }
}

function Invoke-AgentBoundPoll([string]$Root, [string]$Stage, $Context, $CheckRequested, [string]$Receipt) {
    $random = [byte[]]::new(16)
    $rng = [Security.Cryptography.RNGCryptoServiceProvider]::new()
    try { $rng.GetBytes($random) } finally { $rng.Dispose() }
    $clientNonce = -join ($random | ForEach-Object { $_.ToString('x2') })
    $version = if ($null -ne $Context) { $Context.Version } else { Get-AgentInstalledVersion $Root }
    $hub = Get-AgentHubBinding $Root
    if ($null -ne $Context -and "$($Context.Endpoint.Scope)" -cne "$($hub.Scope)") { throw 'Stale management context' }
    $endpoint = if ($hub) { $hub } elseif ($null -ne $Context) { $Context.Endpoint } else { Get-AgentManagementEndpoint $Root }
    $ip = $null
    if ($endpoint.Device -cnotmatch '\A[0-9A-Fa-f]{6}\z' -or $endpoint.Account -cne '53197668' -or
        -not [Net.IPAddress]::TryParse([string]$endpoint.Host, [ref]$ip) -or
        $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or
        [string]$endpoint.HttpPort -notmatch '\A[0-9]+\z' -or $endpoint.HttpPort -lt 1 -or $endpoint.HttpPort -gt 65535) { throw 'Pinned endpoint required' }
    $base = "http://$($ip.ToString()):$($endpoint.HttpPort)"
    $client = Get-AgentManagementClient
    $identity = if ($hub) { $hub } elseif ($null -ne $Context) { $Context.Identity } else { Get-AgentUpdateIdentity $Root $base $endpoint.Device $client }
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        try {
            $challengeBytes = Invoke-AgentUpdateRequest "$base/agent-update-challenge" "client=$client&account=53197668" 4096
            $challenge = [Text.Encoding]::UTF8.GetString($challengeBytes) | ConvertFrom-Json
            if ($challenge.device -ine $endpoint.Device -or $challenge.nonce -cnotmatch '\A[0-9a-f]{32}\z') { throw 'Controller challenge rejected' }
            $nonce = $challenge.nonce + $clientNonce
            $failed = Get-AgentFailedVersion $Root
            if ($failed -le $version) { $failed = 0L }
            $failureMessage = if ($failed -gt 0) { "FAILED`n$failed`n" } else { '' }
            $failureField = if ($failed -gt 0) { "&failed=$failed" } else { '' }
            $actionState = Read-AgentActionState $Root
            $ack = $null
            if ($null -ne $actionState -and -not $actionState.confirmed -and $actionState.device -ieq $endpoint.Device -and
                "$($actionState.scope)" -ceq "$($hub.Scope)" -and $actionState.result -in @('ok', 'failed')) { $ack = $actionState }
            $managementMessage = "MANAGE`n1`n"
            $managementFields = '&manage=1'
            if ($null -ne $ack) {
                $managementMessage += "ACK`n$($ack.action_id)`n$($ack.result)`n"
                $managementFields += "&ack=$($ack.action_id)&result=$($ack.result)"
            }
            $hmac = [Security.Cryptography.HMACSHA256]::new((ConvertFrom-AgentHex $identity.secret))
            try { $requestMac = -join ($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes("LFAU1-POLL`n$($endpoint.Device.ToUpperInvariant())`n$client`n$nonce`n$version`n$failureMessage$managementMessage")) | ForEach-Object { $_.ToString('x2') }) }
            finally { $hmac.Dispose() }
            $poll = Invoke-AgentUpdateRequest "$base/agent-update-poll" "client=$client&version=$version&account=53197668&nonce=$nonce&mac=$requestMac$failureField$managementFields" 4096
            $reply = [Text.Encoding]::UTF8.GetString($poll) | ConvertFrom-Json
            Test-AgentPollAuthentication $reply $endpoint.Device $client $nonce $identity.secret
            $active = Get-AgentHubBinding $Root
            if ("$($active.Scope)" -cne "$($hub.Scope)") { throw 'Management binding changed during poll' }
            if ($null -ne $ack) {
                $current = Read-AgentActionState $Root
                if ($null -eq $current -or $current.action_id -ne $ack.action_id -or $current.result -cne $ack.result) {
                    throw 'Management acknowledgment superseded'
                }
                $ack.confirmed = $true
                Write-AgentActionState $Root $ack
            }
            if ($null -ne $Context) { return $false }
            Save-AgentPollAction $Root $reply $endpoint.Device
            break
        } catch {
            if ($hub -or $null -ne $Context -or $attempt -ne 0 -or $_.Exception.Data['AgentUpdateHttpStatus'] -ne 403) { throw }
            $identity = Get-AgentUpdateIdentity $Root $base $endpoint.Device $client -Refresh
        }
    }
    $pendingAction = Read-AgentActionState $Root
    if ($null -ne $pendingAction -and -not $pendingAction.confirmed) { return $false }
    if ($reply.version -eq 0) { return $false }
    $target = ConvertTo-AgentVersion $reply.version
    if (-not $hub -and $version -ge 20261201130000) {
        if ($target -eq 1 -and $null -ne $CheckRequested) { $CheckRequested.Value = $true }
        return $false
    }
    if ($target -le $version -or $target -le $failed) { return $false }
    return Save-AgentReleaseFiles $Root $Stage "$base/agent-update" $version $target ([string]$hub.Scope) $Receipt
}

function ConvertFrom-AgentHex([string]$Hex) {
    if ($Hex -cnotmatch '\A(?:[0-9a-f]{2})+\z') { throw 'Invalid hex' }
    $bytes = [byte[]]::new($Hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($Hex.Substring($i * 2, 2), 16) }
    return ,$bytes
}

function Test-AgentPollAuthentication($Reply, [string]$Device, [string]$Client, [string]$Nonce, [string]$Secret) {
    if ($Reply.device -ine $Device -or $Reply.nonce -cne $Nonce -or $Reply.mac -cnotmatch '\A[0-9a-f]{64}\z' -or
        ($Reply.version -isnot [int] -and $Reply.version -isnot [long]) -or [string]$Reply.version -cnotmatch '\A[0-9]+\z' -or
        [decimal]$Reply.version -gt 9007199254740991) { throw 'Unauthenticated poll response' }
    $hmac = [Security.Cryptography.HMACSHA256]::new((ConvertFrom-AgentHex $Secret))
    $actionMessage = Get-AgentActionMessage $Reply
    try { $expected = $hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes("LFAU1`n$($Device.ToUpperInvariant())`n$($Client.ToUpperInvariant())`n$Nonce`n$($Reply.version)`n$actionMessage")) }
    finally { $hmac.Dispose() }
    $actual = ConvertFrom-AgentHex $Reply.mac
    $difference = 0
    for ($i = 0; $i -lt 32; $i++) { $difference = $difference -bor ($expected[$i] -bxor $actual[$i]) }
    if ($difference -ne 0) { throw 'Unauthenticated poll MAC' }
}

function Get-AgentActionMessage($Reply) {
    $fields = @($Reply.PSObject.Properties.Name | Where-Object { $_ -in @('action', 'action_id', 'name_hex') })
    if ($fields.Count -eq 0) { return '' }
    if ($fields.Count -ne 3 -or $Reply.action -cnotin @('rename', 'uninstall') -or $Reply.name_hex -isnot [string]) { throw 'Invalid action fields' }
    $id = ConvertTo-AgentVersion $Reply.action_id
    if ($Reply.action -ceq 'uninstall') {
        if ($Reply.name_hex -cne '') { throw 'Uninstall name must be empty' }
    } else {
        if ($Reply.name_hex -cnotmatch '\A(?:[0-9a-f]{2}){1,48}\z') { throw 'Invalid name hex' }
        $name = [Text.UTF8Encoding]::new($false, $true).GetString((ConvertFrom-AgentHex $Reply.name_hex))
        if ([string]::IsNullOrWhiteSpace($name)) { throw 'Empty name' }
        foreach ($character in $name.ToCharArray()) { if ([char]::IsControl($character)) { throw 'Control character in name' } }
    }
    "ACTION`n$id`n$($Reply.action)`n$($Reply.name_hex)`n"
}

function Get-AgentActionPath([string]$Root) {
    $b = Get-AgentHubBinding $Root
    if ($b) { return (Join-Path $Root ('.hub-action-' + $b.Scope + '.json')) }
    Join-Path $Root '.agent-action.json'
}
function Read-AgentActionState([string]$Root) {
    try { $path = Get-AgentActionPath $Root } catch { return }
    Assert-AgentPlainPath $path
    if (-not [IO.File]::Exists($path)) { return $null }
    if ((Get-Item -LiteralPath $path).Length -gt 4096) { throw 'Action state too large' }
    $state = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    [void](Get-AgentActionMessage $state)
    if ($state.device -cnotmatch '\A[0-9A-Fa-f]{6}\z' -or $state.result -cnotin @('pending', 'ok', 'failed') -or $state.confirmed -isnot [bool]) { throw 'Invalid action state' }
    $state
}

function Write-AgentActionState([string]$Root, $State) {
    $active = Get-AgentHubBinding $Root
    if ("$($State.scope)" -cne "$($active.Scope)") { throw 'Stale management action' }
    Write-AgentDurable (Get-AgentActionPath $Root) ([Text.Encoding]::UTF8.GetBytes(($State | ConvertTo-Json -Compress)))
}

function Reset-AgentActionForReinstall([string]$Root) {
    $state = Read-AgentActionState $Root
    if ($null -eq $state -or $state.action -ne 'uninstall' -or $state.result -ne 'ok') { return }
    $path = Get-AgentActionPath $Root
    Assert-AgentPlainPath "$path.new"
    [IO.File]::Delete($path)
    [IO.File]::Delete("$path.new")
}

function Save-AgentPollAction([string]$Root, $Reply, [string]$Device) {
    if (-not (Get-AgentActionMessage $Reply)) { return }
    if ($Reply.version -ne 0) { throw 'Action concurrent with update' }
    $previous = Read-AgentActionState $Root
    if ($null -ne $previous -and $previous.device -ieq $Device) {
        if ($previous.action_id -eq $Reply.action_id) {
            if ($previous.action -cne $Reply.action -or $previous.name_hex -cne $Reply.name_hex) { throw 'Action ID reused with different content' }
            return
        }
        # IDs have a random boot prefix: ordering across controller boots is undefined.
        if (-not $previous.confirmed -or ($previous.action -eq 'uninstall' -and $previous.result -eq 'ok')) { return }
    }
    $received = [DateTime]::UtcNow
    $binding = Get-AgentHubBinding $Root
    Write-AgentActionState $Root ([pscustomobject]@{ scope = [string]$binding.Scope; device = $Device; action_id = $Reply.action_id; action = $Reply.action; name_hex = $Reply.name_hex; result = 'pending'; confirmed = $false; received_utc = $received.ToString('o'); expires_utc = $received.AddMinutes(10).ToString('o') })
}

function Rename-AgentMetadata([string]$Root, $Action) {
    [void](Get-AgentActionMessage $Action)
    $path = Join-Path $Root 'agent-metadata.json'
    Assert-AgentPlainPath $path
    if (-not [IO.File]::Exists($path)) { throw 'Missing metadata' }
    if ((Get-Item -LiteralPath $path).Length -gt 65536) { throw 'Metadata too large' }
    # The dictionary serializer retains unknown fields, nested objects and integer values on PS 5.1.
    Add-Type -AssemblyName System.Web.Extensions
    $serializer = [Web.Script.Serialization.JavaScriptSerializer]::new()
    $serializer.MaxJsonLength = 65536
    $serializer.RecursionLimit = 100
    $metadata = $serializer.DeserializeObject([IO.File]::ReadAllText($path))
    if ($metadata -isnot [Collections.Generic.Dictionary[string,object]]) { throw 'Metadata must be an object' }
    $name = [Text.UTF8Encoding]::new($false, $true).GetString((ConvertFrom-AgentHex $Action.name_hex))
    $metadata['Name'] = $name
    Write-AgentDurable $path ([Text.Encoding]::UTF8.GetBytes($serializer.Serialize($metadata)))
}

function Assert-AgentUninstallRoot([string]$Root) {
    $expected = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'LED Forge/Codex LAN Agent'))
    if (-not [string]::Equals([IO.Path]::GetFullPath($Root).TrimEnd('\'), $expected.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { throw 'Uninstall requires exact installed root' }
    Assert-AgentPlainPath $Root
}

function Assert-AgentSupervisorLaunchArguments([string]$Root, [string]$Arguments) {
    $scriptPath = Join-Path $Root 'start_agent_supervisor.ps1'
    if ($Arguments.Contains('%') -or $Arguments -match '[\r\n]') { throw 'Invalid supervisor launch arguments' }
    $matches = [regex]::Matches($Arguments, '"[^"\r\n]*"|[^\s"]+')
    $tokens = @(); $end = 0
    foreach ($match in $matches) {
        if ($end -gt 0 -and $match.Index -eq $end) { throw 'Adjacent launch tokens require whitespace' }
        if ($Arguments.Substring($end, $match.Index - $end).Trim()) { throw 'Invalid launch quoting' }
        $tokens += $match.Value.Trim('"'); $end = $match.Index + $match.Length
    }
    if ($Arguments.Substring($end).Trim()) { throw 'Invalid launch quoting' }
    $seen = @{}; $index = 0; $fileFound = $false
    while ($index -lt $tokens.Count) {
        $name = $tokens[$index++].ToLowerInvariant()
        if ($seen.ContainsKey($name)) { throw 'Duplicate launch argument' }
        $seen[$name] = $true
        if ($name -eq '-file') {
            if ($index -ge $tokens.Count -or $tokens[$index++] -ine $scriptPath) { throw 'Foreign supervisor script' }
            $fileFound = $true; break
        }
        if ($name -in @('-noprofile', '-noninteractive')) { continue }
        if ($name -eq '-executionpolicy' -and $index -lt $tokens.Count -and $tokens[$index++] -ieq 'Bypass') { continue }
        if ($name -eq '-windowstyle' -and $index -lt $tokens.Count -and $tokens[$index++] -ieq 'Hidden') { continue }
        throw 'Unknown PowerShell launch argument'
    }
    if (-not $fileFound) { throw 'Missing fixed supervisor script' }
    while ($index -lt $tokens.Count) {
        $name = $tokens[$index++].ToLowerInvariant()
        if ($seen.ContainsKey($name) -or $index -ge $tokens.Count) { throw 'Invalid supervisor argument' }
        $seen[$name] = $true; $value = $tokens[$index++]
        switch ($name) {
            { $_ -in @('-collectorhost', '-directhost') } {
                if ($value -cnotmatch '\A[a-zA-Z0-9._:-]+\z') { throw 'Invalid launch host' }
            }
            { $_ -in @('-port', '-directport', '-directhttpport') } {
                if ($value -cnotmatch '\A[0-9]{1,5}\z' -or [int]$value -lt 1 -or [int]$value -gt 65535) { throw 'Invalid launch port' }
            }
            '-instancename' { if ($value -cnotmatch '\A[a-zA-Z0-9_-]+\z') { throw 'Invalid launch instance' } }
            '-logpath' {
                if (-not [IO.Path]::IsPathRooted($value) -or $value.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0 -or $value.EndsWith('\')) { throw 'Invalid launch log path' }
            }
            default { throw 'Unknown supervisor launch argument' }
        }
    }
}

function Get-AgentGuiLauncherContent([string]$Root, [string]$Arguments) {
    Assert-AgentSupervisorLaunchArguments $Root $Arguments
    if ($Root.Contains('"') -or $Root.Contains('%') -or $Root -match '[\r\n]') { throw 'Invalid launcher root' }
    $exe = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $command = ('"' + $exe + '" ' + $Arguments).Replace('"', '""')
    $directory = $Root.Replace('"', '""')
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Arguments))
    # This fixed wrapper is derived from signed code, never an arbitrary script.
    @(
        'Option Explicit'
        ("' AgentArguments=" + $encoded)
        'If WScript.Arguments.Count <> 0 Then WScript.Quit 64'
        'Dim shell, code'
        'Set shell = CreateObject("WScript.Shell")'
        ('shell.CurrentDirectory = "' + $directory + '"')
        ('code = shell.Run("' + $command + '", 0, True)')
        'WScript.Quit code'
    ) -join "`r`n"
}

function Get-AgentGuiLauncherArguments([string]$Root) {
    '//B //Nologo "' + (Join-Path $Root 'start_agent_hidden.vbs') + '"'
}

function Assert-AgentGuiLauncher([string]$Root) {
    $path = Join-Path $Root 'start_agent_hidden.vbs'
    Assert-AgentPlainPath $path
    $content = [IO.File]::ReadAllText($path)
    $match = [regex]::Match($content, "(?m)^' AgentArguments=([A-Za-z0-9+/=]+)\r?$")
    if (-not $match.Success) { throw 'Unknown GUI launcher content' }
    $arguments = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($match.Groups[1].Value))
    if ($content -cne (Get-AgentGuiLauncherContent $Root $arguments)) { throw 'Unknown GUI launcher content' }
}

function Write-AgentGuiLauncher([string]$Root, [string]$Arguments) {
    $content = Get-AgentGuiLauncherContent $Root $Arguments
    # UTF-16LE is understood by WSH on Windows, including Unicode user paths.
    $encoding = [Text.UnicodeEncoding]::new($false, $true)
    $bytes = $encoding.GetPreamble() + $encoding.GetBytes($content)
    Write-AgentDurable (Join-Path $Root 'start_agent_hidden.vbs') $bytes
}

function Assert-AgentAutostartOwner([string]$Root, $Shortcut) {
    if (-not [string]::Equals(([string]$Shortcut.WorkingDirectory).TrimEnd('\'), $Root.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { throw 'Autostart belongs to another installation' }
    $legacy = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $gui = Join-Path $env:SystemRoot 'System32/wscript.exe'
    if ([string]::Equals($Shortcut.TargetPath, $legacy, [StringComparison]::OrdinalIgnoreCase)) {
        Assert-AgentSupervisorLaunchArguments $Root ([string]$Shortcut.Arguments)
        return
    }
    if (-not [string]::Equals($Shortcut.TargetPath, $gui, [StringComparison]::OrdinalIgnoreCase) -or
        $Shortcut.Arguments -cne (Get-AgentGuiLauncherArguments $Root)) { throw 'Autostart belongs to another installation' }
    Assert-AgentGuiLauncher $Root
}

function Assert-AgentStartupShortcutOwner([string]$Root, [string]$Path) {
    Assert-AgentPlainPath $Path
    if (-not [IO.File]::Exists($Path)) { return }
    $shell = New-Object -ComObject WScript.Shell
    try {
        $shortcut = $shell.CreateShortcut($Path)
        try { Assert-AgentAutostartOwner $Root $shortcut }
        finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shortcut) }
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
}

function Repair-AgentGuiRecoveryTask([string]$Root) {
    # Development/test copies and unrelated installations must never query tasks.
    $installed = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'LED Forge/Codex LAN Agent')).TrimEnd('\')
    if (-not [string]::Equals([IO.Path]::GetFullPath($Root).TrimEnd('\'), $installed, [StringComparison]::OrdinalIgnoreCase)) { return }
    $task = Get-AgentRecoveryTask
    if ($null -eq $task) { return }
    Assert-AgentRecoveryTaskOwner $Root $task
    $legacy = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    if ([string]::Equals($task.Actions[0].Execute, $legacy, [StringComparison]::OrdinalIgnoreCase)) {
        Register-AgentRecoveryTask $Root ([string]$task.Actions[0].Arguments)
    }
}

function Get-AgentRecoveryTaskName {
    'Codex LAN Agent Recovery-' + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

function Get-AgentRecoveryTask {
    $name = Get-AgentRecoveryTaskName
    Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -eq $name
}

function Assert-AgentRecoveryTaskOwner([string]$Root, $Task) {
    if ($Task.TaskName -ne (Get-AgentRecoveryTaskName) -or $Task.TaskPath -ne '\') { throw 'Unexpected recovery task identity' }
    $actions = @($Task.Actions)
    if ($actions.Count -ne 1) { throw 'Recovery task has unexpected actions' }
    $action = $actions[0]
    Assert-AgentAutostartOwner $Root ([pscustomobject]@{
        TargetPath = $action.Execute; Arguments = $action.Arguments; WorkingDirectory = $action.WorkingDirectory
    })
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $user = [string]$Task.Principal.UserId
    if ($user -ne $sid) {
        try { $user = ([Security.Principal.NTAccount]::new($user)).Translate([Security.Principal.SecurityIdentifier]).Value }
        catch { throw 'Cannot verify recovery task owner' }
    }
    if ($user -ne $sid) { throw 'Recovery task belongs to another user' }
}

function Register-AgentRecoveryTask([string]$Root, [string]$Arguments) {
    Assert-AgentUninstallRoot $Root
    $exe = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    Assert-AgentAutostartOwner $Root ([pscustomobject]@{
        TargetPath = $exe; Arguments = $Arguments; WorkingDirectory = $Root
    })
    $existing = Get-AgentRecoveryTask
    if ($null -ne $existing) { Assert-AgentRecoveryTaskOwner $Root $existing }
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    Write-AgentGuiLauncher $Root $Arguments
    $guiExe = Join-Path $env:SystemRoot 'System32/wscript.exe'
    $action = New-ScheduledTaskAction -Execute $guiExe -Argument (Get-AgentGuiLauncherArguments $Root) -WorkingDirectory $Root
    $triggers = @(
        New-ScheduledTaskTrigger -AtLogOn -User $sid
        New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
    )
    # IgnoreNew plus the supervisor mutex prevent duplicate workers, including update handoffs.
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $principal = New-ScheduledTaskPrincipal -UserId $sid -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName (Get-AgentRecoveryTaskName) -TaskPath '\' -Action $action -Trigger $triggers -Settings $settings -Principal $principal -Description 'Restore the local Codex agent within one minute while its Windows user is signed in.' -Force -ErrorAction Stop | Out-Null
}

function Remove-AgentRecoveryTask([string]$Root) {
    Assert-AgentUninstallRoot $Root
    $task = Get-AgentRecoveryTask
    if ($null -eq $task) { return }
    Assert-AgentRecoveryTaskOwner $Root $task
    Unregister-ScheduledTask -TaskName $task.TaskName -TaskPath '\' -Confirm:$false -ErrorAction Stop
}

function Remove-AgentStartupShortcut([string]$Root) {
    Assert-AgentUninstallRoot $Root
    $path = Join-Path ([Environment]::GetFolderPath('Startup')) 'LED Forge Codex LAN Agent.lnk'
    Assert-AgentPlainPath $path
    if (-not [IO.File]::Exists($path)) { return }
    $shell = New-Object -ComObject WScript.Shell
    try {
        $shortcut = $shell.CreateShortcut($path)
        try { Assert-AgentAutostartOwner $Root $shortcut
        } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shortcut) }
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
    [IO.File]::Delete($path)
}

function Get-AgentChatLauncherContent([string]$Root) {
    if ($Root -match '["%\r\n]') { throw 'Invalid launcher root' }
    $exe = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $script = Join-Path $Root 'start_agent_supervisor.ps1'
    $command = ('"' + $exe + '" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $script + '" -OpenOfficeChat').Replace('"', '""')
    @('Option Explicit', 'If WScript.Arguments.Count <> 0 Then WScript.Quit 64',
      ('WScript.Quit CreateObject("WScript.Shell").Run("' + $command + '", 0, True)')) -join "`r`n"
}

function Get-AgentChatShortcutPath {
    Join-Path ([Environment]::GetFolderPath('Programs')) 'Офісний чат.lnk'
}

# Multi-resolution Office Chat artwork shared by the WPF executable, tray and shell.
# Kept in the signed helper so existing ten-file update clients receive it.
function Get-AgentChatIconBytes {
    return ,([Convert]::FromBase64String(@'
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
RK5CYII=
'@))
}

function Initialize-AgentChatTaskbar {
    if ('LedForge.OfficeChatTaskbar' -as [type]) { return }
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace LedForge {
    public static class OfficeChatTaskbar {
        public const string AppId = "LEDForge.OfficeChat";
        static readonly Guid group = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
        [StructLayout(LayoutKind.Sequential)]
        struct Key {
            public Guid group;
            public uint id;
            public Key(uint id) { this.group = OfficeChatTaskbar.group; this.id = id; }
        }
        // PROPVARIANT reserves two pointer widths for the largest union member.
        [StructLayout(LayoutKind.Sequential)]
        struct Value {
            public ushort type, reserved1, reserved2, reserved3;
            public IntPtr data, padding;
        }
        [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IPropertyStore {
            void GetCount(out uint count);
            void GetAt(uint index, out Key key);
            void GetValue(ref Key key, out Value value);
            void SetValue(ref Key key, ref Value value);
            void Commit();
        }
        [DllImport("shell32.dll", PreserveSig=false)]
        static extern void SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, out IPropertyStore store);
        [DllImport("shell32.dll", CharSet=CharSet.Unicode, PreserveSig=false)]
        static extern void SHGetPropertyStoreFromParsingName(string path, IntPtr bind, uint flags, ref Guid iid, out IPropertyStore store);
        [DllImport("ole32.dll")]
        static extern int PropVariantClear(ref Value value);
        static IPropertyStore Window(IntPtr hwnd) {
            var iid = typeof(IPropertyStore).GUID;
            IPropertyStore store;
            SHGetPropertyStoreForWindow(hwnd, ref iid, out store);
            return store;
        }
        static string Read(IPropertyStore store, uint id) {
            var key = new Key(id);
            Value value;
            store.GetValue(ref key, out value);
            try { return value.type == 31 ? Marshal.PtrToStringUni(value.data) : null; }
            finally { PropVariantClear(ref value); }
        }
        static void Write(IPropertyStore store, uint id, string text) {
            var key = new Key(id);
            var value = new Value();
            if (text != null) {
                value.type = 31; // VT_LPWSTR
                value.data = Marshal.StringToCoTaskMemUni(text);
            }
            try { store.SetValue(ref key, ref value); }
            finally { PropVariantClear(ref value); }
        }
        [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
        static extern void SHChangeNotify(uint change, uint flags, string path, IntPtr unused);
        public static void SetLinkId(string path) {
            var iid = typeof(IPropertyStore).GUID;
            IPropertyStore store;
            SHGetPropertyStoreFromParsingName(path, IntPtr.Zero, 2, ref iid, out store); // GPS_READWRITE
            try {
                if (Read(store, 5) != AppId) {
                    Write(store, 5, AppId);
                    store.Commit();
                    SHChangeNotify(0x2000, 5, path, IntPtr.Zero); // SHCNE_UPDATEITEM, SHCNF_PATHW
                }
            } finally { Marshal.ReleaseComObject(store); }
        }
        public static string ReadWindow(IntPtr hwnd, uint id) {
            var store = Window(hwnd);
            try { return Read(store, id); }
            finally { Marshal.ReleaseComObject(store); }
        }
        public static Action<IntPtr, bool> WindowHandler(string command, string icon, string name) {
            return delegate(IntPtr hwnd, bool created) {
                try { SetWindow(hwnd, created ? command : null, created ? icon : null, created ? name : null); }
                catch (COMException) { } // Shell integration is optional for the chat UI.
            };
        }
        static void SetWindow(IntPtr hwnd, string command, string icon, string name) {
            var store = Window(hwnd);
            try {
                Write(store, 2, command);
                Write(store, 3, icon);
                Write(store, 4, name);
                Write(store, 5, command == null ? null : AppId); // Publish identity last.
            } finally { Marshal.ReleaseComObject(store); }
        }
    }
}
"@
}

function Get-AgentChatPinsDirectory {
    Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
}

function Set-AgentChatShortcutIdentity($Shell, [string]$Path, [string]$Target, [string]$Arguments, [string]$Root) {
    Initialize-AgentChatTaskbar
    [LedForge.OfficeChatTaskbar]::SetLinkId($Path)
    $directory = Get-AgentChatPinsDirectory
    if (-not [IO.Directory]::Exists($directory)) { return }
    try {
        Assert-AgentPlainPath $directory
        $shortcuts = Get-ChildItem -LiteralPath $directory -File -Filter '*.lnk' -ErrorAction Stop
    } catch { Write-Verbose "Taskbar shortcuts unavailable: $_"; return }
    foreach ($pin in $shortcuts) {
        try {
            Assert-AgentPlainPath $pin.FullName
            $candidate = $Shell.CreateShortcut($pin.FullName)
            try {
                if ($candidate.TargetPath -ine $Target -or $candidate.Arguments -cne $Arguments -or
                    $candidate.WorkingDirectory -ine $Root) { continue }
                $icon = (Join-Path $Root 'office-chat.ico') + ',0'
                if (($candidate.IconLocation -replace ',\s*0$',',0') -ine $icon) {
                    $candidate.IconLocation = $icon
                    $candidate.Save()
                }
            } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($candidate) }
            [LedForge.OfficeChatTaskbar]::SetLinkId($pin.FullName)
        } catch { Write-Verbose "Skipped taskbar shortcut '$($pin.Name)': $_" }
    }
}

function Sync-AgentChatShortcut([string]$Root, [switch]$Remove) {
    Assert-AgentUninstallRoot $Root
    $path = Get-AgentChatShortcutPath
    $iconPath = Join-Path $Root 'office-chat.ico'
    Assert-AgentPlainPath $iconPath
    $iconBytes = Get-AgentChatIconBytes
    $hasIcon = [IO.File]::Exists($iconPath)
    $ownedIcon = $hasIcon -and ([IO.FileInfo]$iconPath).Length -eq $iconBytes.Length -and
        [System.Collections.StructuralComparisons]::StructuralEqualityComparer.Equals([IO.File]::ReadAllBytes($iconPath), $iconBytes)
    # Migrate only the exact ICO shipped by the previous installer.
    $previousIcon = $hasIcon -and -not $ownedIcon -and ([IO.FileInfo]$iconPath).Length -eq 6915 -and
        (Get-FileHash -LiteralPath $iconPath -Algorithm SHA256).Hash -eq '488E289B3A69F07497E03DD585CF090EFF0CE872B23777AC58E438247C47D404'
    $launcher = Join-Path $Root 'open_office_chat.vbs'
    Assert-AgentPlainPath $path
    Assert-AgentPlainPath $launcher
    $content = Get-AgentChatLauncherContent $Root
    $hasLauncher = [IO.File]::Exists($launcher)
    $ownedLauncher = $hasLauncher -and [IO.File]::ReadAllText($launcher) -ceq $content
    $shell = New-Object -ComObject WScript.Shell
    try {
        $link = $shell.CreateShortcut($path)
        try {
            $target = Join-Path $env:SystemRoot 'System32/wscript.exe'
            $arguments = '//B //Nologo "' + $launcher + '"'
            $hasLink = [IO.File]::Exists($path)
            $ownedLink = $hasLink -and $link.TargetPath -ieq $target -and
                $link.Arguments -ceq $arguments -and $link.WorkingDirectory -ieq $Root
            if ($Remove) {
                if ($ownedLink) { [IO.File]::Delete($path) }
                if ($ownedIcon -or $previousIcon) { [IO.File]::Delete($iconPath) }
                if ($ownedLauncher) { [IO.File]::Delete($launcher) }
                return
            }
            if (($hasLink -and -not $ownedLink) -or ($hasLauncher -and -not $ownedLauncher)) {
                throw 'Office chat launcher name already in use'
            }
            if ($hasIcon -and -not ($ownedIcon -or $previousIcon)) { throw 'Office chat icon name already in use' }
            if (-not $ownedIcon) { Write-AgentDurable $iconPath $iconBytes }
            if (-not $hasLauncher) {
                $encoding = [Text.Encoding]::Unicode
                $bytes = $encoding.GetPreamble() + $encoding.GetBytes($content)
                $stream = [IO.File]::Open($launcher, 'CreateNew', 'Write', 'None')
                try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
            }
            $iconLocation = "$iconPath,0"
            if ($previousIcon -or -not $hasLink -or ($link.IconLocation -replace ',\s*0$', ',0') -ine $iconLocation) {
                $link.TargetPath = $target
                $link.Arguments = $arguments
                $link.WorkingDirectory = $Root
                $link.IconLocation = $iconLocation
                $link.Save()
            }
        } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($link) }
        Set-AgentChatShortcutIdentity $shell $path $target $arguments $Root
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
}

function Test-AgentChatSingleton {
    foreach ($name in @('Local\LEDForgeCodexLanAgentSupervisor', 'Local\LEDForgeCodexLanAgent')) {
        $handle = $null
        if ([Threading.Mutex]::TryOpenExisting($name, [ref]$handle)) {
            $handle.Dispose()
            return $true
        }
    }
    return $false
}

function Start-AgentInstalledChatRoute([string]$Root) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    if ([IO.File]::Exists((Join-Path $Root 'start_agent_hidden.vbs'))) {
        Assert-AgentGuiLauncher $Root
        $info.FileName = Join-Path $env:SystemRoot 'System32/wscript.exe'
        $info.Arguments = Get-AgentGuiLauncherArguments $Root
    } else {
        $path = Join-Path ([Environment]::GetFolderPath('Startup')) 'LED Forge Codex LAN Agent.lnk'
        Assert-AgentPlainPath $path
        if (-not [IO.File]::Exists($path)) { throw 'Missing installed startup route' }
        $shell = New-Object -ComObject WScript.Shell
        try {
            $link = $shell.CreateShortcut($path)
            try {
                Assert-AgentAutostartOwner $Root $link
                $info.FileName = $link.TargetPath
                $info.Arguments = $link.Arguments
            } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($link) }
        } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
    }
    $info.WorkingDirectory = $Root
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    [Diagnostics.Process]::Start($info).Dispose()
}

# Only manual setup opens the window. A worker heartbeat or a live tray event
# alone does not mean that WPF has rendered a usable chat.
function Confirm-AgentChatWindow([string]$Mailbox,[string]$EventName,[datetime]$Since,[int]$TimeoutMs=60000) {
    Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $prefix = [IO.Path]::GetFullPath((Join-Path $Mailbox 'wpf')).TrimEnd('\') + '\'
    $button = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,'NewBroadcast')
    $activated = 0
    $state = 'no OfficeChat process'
    do {
        foreach ($app in Get-Process OfficeChat -ErrorAction SilentlyContinue) {
            try {
                if ($app.SessionId -ne $session -or !$app.Path -or !$app.Path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or
                    $app.StartTime.ToUniversalTime() -lt $Since.ToUniversalTime()) { continue }
                if ($activated -ne $app.Id) {
                    $state = 'tray not ready'
                    $event = $null
                    if (![Threading.EventWaitHandle]::TryOpenExisting($EventName,[Security.AccessControl.EventWaitHandleRights]::Modify,[ref]$event)) { continue }
                    try { [void]$event.Set() } finally { $event.Dispose() }
                    $activated = $app.Id
                }
                $state = 'chat window not visible'
                $pidFilter = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,$app.Id)
                foreach ($win in [Windows.Automation.AutomationElement]::RootElement.FindAll('Children',$pidFilter)) {
                    $item = $win.FindFirst('Subtree',$button)
                    if ($item -and !$item.Current.IsOffscreen) { return }
                }
            } catch [Windows.Automation.ElementNotAvailableException] {
                # The window can be recreated during a launch retry.
            } catch [InvalidOperationException] {
                if (!$app.HasExited) { throw }
            } finally { $app.Dispose() }
        }
        Start-Sleep -Milliseconds 400
    } while ($clock.ElapsedMilliseconds -lt $TimeoutMs)
    throw "Office Chat could not be confirmed ($state). Check agent.log and $Mailbox\office-chat-error.log."
}

function Open-AgentOfficeChat([string]$Root) {
    Assert-AgentUninstallRoot $Root
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    # Two clicks can arrive before the supervisor has created its singleton.
    # Keep one startup owner until the worker is ready or the retry budget ends.
    $gate = [Threading.Mutex]::new($false, "Local\LedForgeChatStart-$sid")
    $owner = $false
    $started = $false
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $timeoutMs = 90000
    try {
        do {
            $event = $null
            if ([Threading.EventWaitHandle]::TryOpenExisting("Local\LedForgeChatOpen-$sid",
                [Security.AccessControl.EventWaitHandleRights]::Modify, [ref]$event)) {
                try { return $event.Set() } finally { $event.Dispose() }
            }
            if (-not $owner) {
                try { $owner = $gate.WaitOne(0) }
                catch [Threading.AbandonedMutexException] { $owner = $true }
            }
            if ($owner -and -not $started -and -not (Test-AgentChatSingleton)) {
                Start-AgentInstalledChatRoute $Root
                $started = $true
            }
            $remaining = $timeoutMs - $clock.ElapsedMilliseconds
            if ($remaining -le 0) { break }
            Start-Sleep -Milliseconds ([int][Math]::Min(500, $remaining))
        } while ($clock.ElapsedMilliseconds -lt $timeoutMs)
        return $false
    } finally {
        if ($owner) { $gate.ReleaseMutex() }
        $gate.Dispose()
    }
}

function Remove-AgentAutostart([string]$Root) {
    Sync-AgentChatShortcut $Root -Remove
    Remove-AgentRecoveryTask $Root
    Remove-AgentStartupShortcut $Root
}

function Remove-AgentFixedCode([string]$Root) {
    Assert-AgentUninstallRoot $Root
    $paths = @(@(Get-AgentCodeFiles) + @('start_agent_hidden.vbs') | ForEach-Object { Join-Path $Root $_ })
    # Preflight the complete set before touching any file; never enumerate or recurse into state.
    foreach ($path in $paths) { Assert-AgentPlainPath $path; Assert-AgentPlainPath "$path.new" }
    foreach ($path in $paths) { [IO.File]::Delete($path); [IO.File]::Delete("$path.new") }
}

function Stop-AgentManagedWorker($Worker, [string]$Control) {
    if ($null -eq $Worker -or $Worker.HasExited) { return }
    Write-AgentDurable "$Control.stop" ([byte[]]@(1))
    if (-not $Worker.WaitForExit(15000)) { throw 'Worker did not stop gracefully; action deferred' }
}

function Invoke-AgentPendingAction([string]$Root, $Worker, [string]$Control) {
    $guard = Open-AgentManagementGuard $Root
    try {
        $pollLock = Open-AgentPollLock $Root
        try { Invoke-AgentBoundAction $Root $Worker $Control } finally { $pollLock.Dispose() }
    } finally { $guard.Dispose() }
}

function Invoke-AgentBoundAction([string]$Root, $Worker, [string]$Control) {
    $state = Read-AgentActionState $Root
    if ($null -eq $state) { return '' }
    $endpoint = Get-AgentManagementEndpoint $Root
    if ($state.device -ine $endpoint.Device -or "$($state.scope)" -cne "$($endpoint.Scope)") { return '' }
    if ($state.action -eq 'uninstall' -and ($state.result -eq 'ok' -or ($state.result -eq 'failed' -and $state.removal_started))) { return 'uninstall' }
    if ($state.result -ne 'pending') { return '' }
    try {
        $received = [DateTime]::Parse([string]$state.received_utc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        $expires = [DateTime]::Parse([string]$state.expires_utc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        $now = [DateTime]::UtcNow
        $expired = $now -ge $expires -or $now -lt $received -or $expires -gt $received.AddMinutes(10)
    } catch { $expired = $true }
    if ($expired) {
        $state.result = 'failed'
        Write-AgentActionState $Root $state
        return ''
    }
    # A timed-out stop remains pending: never modify code or metadata while the worker writes state.
    Stop-AgentManagedWorker $Worker $Control
    if ([DateTime]::UtcNow -ge $expires) {
        $state.result = 'failed'
        Write-AgentActionState $Root $state
        return ''
    }
    try {
        if ($state.action -eq 'rename') { Rename-AgentMetadata $Root $state }
        else {
            $state | Add-Member NoteProperty removal_started $true -Force
            Write-AgentActionState $Root $state
            Remove-AgentAutostart $Root; Remove-AgentFixedCode $Root
        }
        $state.result = 'ok'
    } catch { $state.result = 'failed' }
    Write-AgentActionState $Root $state
    if ($state.action -eq 'uninstall') { return 'uninstall' }
    'restart'
}

function Wait-AgentUninstallAck([string]$Root, $Context, [string]$LoadedHelper,
    [ValidateRange(100, 60000)][int]$TimeoutMilliseconds = 60000) {
    # Functions and pinned context remain in memory after their fixed source files are removed.
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $workBudget = $TimeoutMilliseconds - [Math]::Min(5000, [int]($TimeoutMilliseconds / 2))
    while (-not (Read-AgentActionState $Root).confirmed -and $timer.ElapsedMilliseconds -lt $workBudget) {
        $job = [PowerShell]::Create()
        try {
            [void]$job.AddScript($LoadedHelper)
            [void]$job.AddScript('param($r,$c) $ErrorActionPreference="Stop"; Save-AgentRemoteUpdate $r "" $c').AddArgument($Root).AddArgument($Context)
            $async = $job.BeginInvoke()
            # Reserve five seconds for cancellation of the bounded four-second HTTP I/O.
            $budget = [int][Math]::Min(30000, [Math]::Max(1, $workBudget - $timer.ElapsedMilliseconds))
            if (-not $async.AsyncWaitHandle.WaitOne($budget)) { $job.Stop() }
            else { try { [void]$job.EndInvoke($async) } catch { } }
        } finally { $job.Dispose() }
        if (-not (Read-AgentActionState $Root).confirmed) {
            $delay = [int][Math]::Min(15000, [Math]::Max(0, $workBudget - $timer.ElapsedMilliseconds))
            if ($delay -gt 0) { Start-Sleep -Milliseconds $delay }
        }
    }
}
