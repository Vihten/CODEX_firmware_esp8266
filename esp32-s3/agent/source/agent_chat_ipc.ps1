# Windows PowerShell 5.1. Dot-source agent_update.ps1 for durable file operations.
. (Join-Path $PSScriptRoot 'agent_chat_peer.ps1')
. (Join-Path $PSScriptRoot 'agent_chat_audio.ps1')
$chatUtf8 = [Text.UTF8Encoding]::new($false, $true)
$chatUuid = '\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z'

function Request-LocalAgentRestart {
    $name = $env:LED_FORGE_TRAY_RESTART
    if ($name -cnotmatch '\ALocal\\LEDForgeTrayRestart-[0-9a-f]{32}\z') { return $false }
    try {
        $event = [Threading.EventWaitHandle]::OpenExisting($name,[Security.AccessControl.EventWaitHandleRights]::Modify)
        try { return $event.Set() } finally { $event.Dispose() }
    } catch [Threading.WaitHandleCannotBeOpenedException] { return $false }
}

# The supervisor owns a fresh, current-user-only four-byte mapping per worker.
# 1=requested, 2=checking, 3=no eligible update, 4=error, 5=staged,
# 6=hub-managed, 7=rate limited, 8=deferred. The tray only writes 1.
function Get-LocalAgentUpdateStatus([switch]$Request) {
    $name = $env:LED_FORGE_TRAY_UPDATE
    if ($name -cnotmatch '\ALocal\\LEDForgeTrayUpdate-[0-9a-f]{32}\z') { return -1 }
    try {
        $map = [IO.MemoryMappedFiles.MemoryMappedFile]::OpenExisting($name, 'ReadWrite')
        try {
            $view = $map.CreateViewAccessor(0,4,'ReadWrite')
            try {
                $status = $view.ReadInt32(0)
                if ($Request -and $status -notin @(1,2)) {
                    $view.Write(0,[int]1)
                    return 1
                }
                return $status
            } finally { $view.Dispose() }
        } finally { $map.Dispose() }
    } catch { return -1 }
}

# ReplaceFile can briefly deny opens even when readers share deletion.
function Wait-ChatFileLock([Exception]$Failure,[int]$Attempt) {
    $cause = $Failure.GetBaseException()
    if ($Attempt -ge 5 -or $cause -isnot [IO.IOException] -or
        $cause.HResult.ToString('X8') -notin '80070020','80070021') { return $false }
    Start-Sleep -Milliseconds (10 -shl $Attempt)
    return $true
}

function Read-ChatObject([string]$Path,[int]$MaximumBytes=16384) {
    Assert-AgentPlainPath $Path
    for ($attempt=0; ; $attempt++) {
        try {
            $stream = [IO.File]::Open($Path,'Open','Read',[IO.FileShare]'Read,Delete')
            break
        } catch {
            if (!(Wait-ChatFileLock $_.Exception $attempt)) { throw }
        }
    }
    try {
        if ($stream.Length -gt $MaximumBytes) { throw 'Mailbox record too large' }
        $length = [int]$stream.Length
        $reader = [IO.BinaryReader]::new($stream)
        $bytes = $reader.ReadBytes($length)
        $chatUtf8.GetString($bytes).TrimStart([char]0xfeff) | ConvertFrom-Json -ErrorAction Stop
    } finally { $stream.Dispose() }
}

function Write-ChatObject($Path,$Value) {
    $bytes = $chatUtf8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 5 -Compress))
    for ($attempt=0; ; $attempt++) {
        try {
            Write-AgentDurable $Path $bytes
            return
        } catch {
            if (!(Wait-ChatFileLock $_.Exception $attempt)) { throw }
        }
    }
}

$script:ChatGiphyOwnerId = '5708924E'
$script:ChatGiphyOwnerPin = '8A142280E4B952A39934B0F131D52BD5F6AE3D4744601DF8CC3990ED3755DDCE'

function Test-ChatGiphyKey($Key) {
    $Key -is [string] -and $Key -cmatch '\A[A-Za-z0-9_-]{12,128}\z'
}

function Read-ChatGiphyConfig($Root) {
    $path = Join-Path $Root 'giphy-managed.bin'
    Assert-AgentPlainPath $path
    $file = [IO.FileInfo]::new($path)
    if (!$file.Exists -or $file.Length -gt 16384) { return }
    Add-Type -AssemblyName System.Security
    $entropy = $chatUtf8.GetBytes('OfficeChat GIPHY LAN v1')
    $bytes = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($path),$entropy,'CurrentUser')
    try { return ($chatUtf8.GetString($bytes) | ConvertFrom-Json -ErrorAction Stop) }
    finally { [Array]::Clear($bytes,0,$bytes.Length) }
}

function Write-ChatGiphyConfig($Root,[string]$Key,[string[]]$Recipients=@(),[switch]$Personal,
                               [string]$Revision=[guid]::NewGuid().ToString('N')) {
    if ($Key.Length -and !(Test-ChatGiphyKey $Key)) { throw 'Некоректний формат ключа GIPHY.' }
    $path = Join-Path $Root $(if ($Personal) { 'giphy-personal.bin' } else { 'giphy-managed.bin' })
    Assert-AgentPlainPath $path
    Add-Type -AssemblyName System.Security
    $entropy = $chatUtf8.GetBytes('OfficeChat GIPHY LAN v1')
    $bytes = $chatUtf8.GetBytes((ConvertTo-Json -InputObject @{key=$Key;recipients=$Recipients;revision=$Revision} -Compress))
    try {
        Write-AgentDurable $path ([Security.Cryptography.ProtectedData]::Protect($bytes,$entropy,'CurrentUser'))
    } finally { [Array]::Clear($bytes,0,$bytes.Length) }
}

function Update-ChatSharedGiphy($Root,$Context,[switch]$SkipSearchValidation) {
    if (!$Context.Peer.PSObject.Methods['SetSharedGiphy']) { return }
    if ($Context.Client -ceq $script:ChatGiphyOwnerId -and $Context.Peer.Pin -ceq $script:ChatGiphyOwnerPin) {
        if ($Context.GiphyClock -and $Context.GiphyClock.Elapsed.TotalSeconds -lt 5) { return }
        $Context.GiphyClock = [Diagnostics.Stopwatch]::StartNew()
        try { $config = Read-ChatGiphyConfig $Root } catch { $config = $null }
        if (!$config -or ($config.key -cne '' -and !(Test-ChatGiphyKey $config.key))) {
            $Context.Peer.SetSharedGiphy([NullString]::Value,[string[]]@(),'')
            return
        }
        $recipients = [string[]]@($config.recipients | Where-Object { $_ -is [string] -and $_ -cmatch '\A[0-9A-F]{8}/[0-9A-F]{64}\z' })
        if ($config.revision -cnotmatch '\A[0-9a-f]{32}\z') {
            $revision = [guid]::NewGuid().ToString('N')
            Write-ChatGiphyConfig $Root $config.key $recipients -Revision $revision
        } else { $revision = $config.revision }
        $Context.Peer.SetSharedGiphy([string]$config.key,$recipients,$revision)
        $statusJson = ConvertTo-Json -InputObject @{revision=$revision;peers=@($Context.Peer.SharedGiphyStatus())} -Depth 4 -Compress
        if ($statusJson -cne $Context.GiphyStatusJson) {
            Write-AgentDurable (Join-Path $Root 'giphy-status.json') ($chatUtf8.GetBytes($statusJson))
            $Context.GiphyStatusJson = $statusJson
        }
        return
    }
    if ($Context.GiphyTest -and $Context.GiphyTest.IsCompleted) {
        $Context.GiphyStatus = $Context.GiphyTest.GetAwaiter().GetResult()
        $Context.GiphyTest = $null
        $Context.GiphyClock = $null
    }
    if ($Context.GiphyTask) {
        if (!$Context.GiphyTask.IsCompleted) { return }
        try {
            $reply = $Context.GiphyTask.GetAwaiter().GetResult().Split([char[]]'|',2)
            $revision = $reply[0]
            $key = $reply[1]
            $owner = $Context.Bindings[$script:ChatGiphyOwnerId]
            if ($owner.fingerprint -ceq $script:ChatGiphyOwnerPin -and $revision -cmatch '\A[0-9a-f]{32}\z' -and
                ($key -ceq '' -or (Test-ChatGiphyKey $key))) {
                try { $current = Read-ChatGiphyConfig $Root } catch { $current = $null }
                if (!$current -or $current.key -cne $key -or $current.revision -cne $revision) {
                    Write-ChatGiphyConfig $Root $key -Revision $revision
                }
                if ($Context.GiphyRevision -cne $revision) {
                    $Context.GiphyRevision = $revision
                    $Context.GiphyStatus = if (!$key) { 'off' } else { 'saved' }
                    if ($key -and !$SkipSearchValidation) { $Context.GiphyTest = [CodexLan.PeerWireV1]::CheckSharedGiphy($key) }
                    else { $Context.GiphyClock = $null }
                }
            }
        } catch { } finally { $Context.GiphyTask = $null }
        return
    }
    if ($Context.GiphyClock -and $Context.GiphyClock.Elapsed.TotalSeconds -lt 45) { return }
    $owner = $Context.Bindings[$script:ChatGiphyOwnerId]
    if ($owner.fingerprint -cne $script:ChatGiphyOwnerPin -or !$Context.Online[$script:ChatGiphyOwnerId]) { return }
    $Context.GiphyClock = [Diagnostics.Stopwatch]::StartNew()
    $Context.GiphyTask = $Context.Peer.RequestSharedGiphyStatus($script:ChatGiphyOwnerId,$script:ChatGiphyOwnerPin,
        [string]$Context.GiphyRevision,[string]$Context.GiphyStatus)
}

function Initialize-ChatMailbox($Root) {
    Assert-AgentPlainPath $Root
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $private = [Security.AccessControl.DirectorySecurity]::new()
    $private.SetOwner($sid)
    $private.SetAccessRuleProtection($true,$false)
    $private.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    # Elevated Windows tokens can default to group ownership. Specify the user
    # atomically on creation; never take ownership of an existing mailbox.
    if ([IO.Directory]::Exists($Root)) {
        $owner = [IO.Directory]::GetAccessControl($Root).GetOwner([Security.Principal.SecurityIdentifier])
        if (!$owner.Equals($sid)) {
            $local = [Environment]::GetFolderPath('LocalApplicationData','DoNotVerify')
            if (!$local -or [IO.Path]::GetFullPath($Root).TrimEnd('\') -ine (Join-Path $local 'CodexLanAgent\chat') -or
                !$owner.IsWellKnown([Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid) -or
                [IO.Directory]::GetFileSystemEntries($Root).Length -ne 0) { throw 'Foreign mailbox' }
            # Preserve an empty directory left behind by a failed first run.
            [IO.Directory]::Move($Root, (Join-Path $local ('CodexLanAgent\chat.empty-' + [guid]::NewGuid().ToString('N'))))
        }
    }
    [void][IO.Directory]::CreateDirectory($Root,$private)
    Assert-AgentPlainPath $Root
    $acl = [IO.Directory]::GetAccessControl($Root)
    if (!$acl.GetOwner([Security.Principal.SecurityIdentifier]).Equals($sid)) { throw 'Foreign mailbox' }
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($rule in @($acl.Access)) { [void]$acl.RemoveAccessRuleAll($rule) }
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    [IO.Directory]::SetAccessControl($Root,$acl)
    foreach ($name in 'inbox','outbox','seen','attempts','failed','outgoing-attachments','deliveries','board-attempts','trusted','routes') {
        $path = Join-Path $Root $name
        Assert-AgentPlainPath $path
        [void][IO.Directory]::CreateDirectory($path)
    }
}

function Get-ChatEndpoint($Path) {
    $ep = Read-ChatObject $Path
    $ip = $null
    if ($ep.Device -cnotmatch '\A[0-9A-Fa-f]{6}\z' -or $ep.Account -cne '53197668' -or
        -not [Net.IPAddress]::TryParse([string]$ep.Host,[ref]$ip) -or $ip.AddressFamily -ne 'InterNetwork' -or
        $ip.ToString() -cne $ep.Host -or [string]$ep.HttpPort -notmatch '\A[0-9]{1,5}\z' -or
        [int]$ep.HttpPort -lt 1 -or [int]$ep.HttpPort -gt 65535) { throw 'Invalid controller endpoint' }
    @{ Base="http://$($ip.ToString()):$($ep.HttpPort)"; Device=$ep.Device.ToUpperInvariant() }
}

function Get-ChatSecret($Root,$Device,$Client,[switch]$Create) {
    if ($Device -cnotmatch '\A[0-9A-F]{6}\z' -or $Client -cnotmatch '\A[0-9A-F]{8}\z') { throw 'Invalid pairing identity' }
    Add-Type -AssemblyName System.Security
    $path = Join-Path $Root "chat-key-$Device-$Client.bin"
    Assert-AgentPlainPath $path
    $entropy = $chatUtf8.GetBytes("LFCHAT1/$Device/$Client")
    if (-not [IO.File]::Exists($path)) {
        if (-not $Create) { throw 'Pairing required' }
        $key = [byte[]]::new(32)
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($key) } finally { $rng.Dispose() }
        $blob = [Security.Cryptography.ProtectedData]::Protect($key,$entropy,'CurrentUser')
        Write-AgentDurable $path $blob
    }
    if ((Get-Item -LiteralPath $path).Length -gt 4096) { throw 'Invalid protected key' }
    $key = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($path),$entropy,'CurrentUser')
    if ($key.Length -ne 32) { throw 'Invalid chat key' }
    return ,$key
}

function Save-ChatSecret($Root,$Device,$Client,[byte[]]$Key) {
    if ($Device -cnotmatch '\A[0-9A-F]{6}\z' -or $Client -cnotmatch '\A[0-9A-F]{8}\z' -or $Key.Length -ne 32) { throw 'Invalid pairing identity' }
    Add-Type -AssemblyName System.Security
    $path = Join-Path $Root "chat-key-$Device-$Client.bin"
    Assert-AgentPlainPath $path
    $entropy = $chatUtf8.GetBytes("LFCHAT1/$Device/$Client")
    Write-AgentDurable $path ([Security.Cryptography.ProtectedData]::Protect($Key,$entropy,'CurrentUser'))
}

# Board chat key derived from the per-agent update secret, matching the firmware:
# HMAC-SHA256(secret, "LFCHAT1-KEY\n<ID>\n").
function Get-ChatDerivedKey([string]$SecretHex,[string]$Client) {
    if ($SecretHex -cnotmatch '\A[0-9a-f]{64}\z' -or $Client -cnotmatch '\A[0-9A-F]{8}\z') { throw 'Invalid update identity' }
    $secret = [byte[]]::new(32)
    for ($i = 0; $i -lt 32; $i++) { $secret[$i] = [Convert]::ToByte($SecretHex.Substring(2*$i,2),16) }
    $h = [Security.Cryptography.HMACSHA256]::new($secret)
    try { return ,$h.ComputeHash($chatUtf8.GetBytes("LFCHAT1-KEY`n$Client`n")) }
    finally { $h.Dispose(); [Array]::Clear($secret,0,$secret.Length) }
}

function Get-ChatSecretPresent($Root,$Device,$Client) {
    [IO.File]::Exists((Join-Path $Root "chat-key-$Device-$Client.bin"))
}

function Invoke-ChatAutoEnroll($Base,[string]$Client,[byte[]]$Key,[string]$Boot) {
    $mac = Get-ChatMac $Key ("LFCHAT1-AUTO",$Boot,$Client -join [char]10)
    $request = [Net.HttpWebRequest]::Create("$Base/chat/auto-enroll")
    $request.Proxy = $null; $request.AllowAutoRedirect = $false; $request.Method = 'POST'
    $request.Timeout = 2500; $request.ReadWriteTimeout = 2000; $request.KeepAlive = $false
    $request.ContentType = 'application/x-www-form-urlencoded'
    $bytes = $chatUtf8.GetBytes("client=$Client&mac=$mac")
    $request.ContentLength = $bytes.Length
    try {
        $s = $request.GetRequestStream(); try { $s.Write($bytes,0,$bytes.Length) } finally { $s.Dispose() }
        $response = $request.GetResponse()
        try {
            $status = [int]$response.StatusCode
            if ($response.ContentLength -gt 512) { throw 'Invalid auto-pairing response' }
            $reader = [IO.StreamReader]::new($response.GetResponseStream(),$chatUtf8)
            try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
            $expected = Get-ChatMac $Key ("LFCHAT1-AUTO-REPLY",$Boot,$Client,$body -join [char]10)
            $actual = [string]$response.Headers['X-Chat-Reply']
            $diff = $actual.Length -bxor 64
            for ($i = 0; $i -lt [Math]::Min(64,$actual.Length); $i++) { $diff = $diff -bor ([int]$actual[$i] -bxor [int]$expected[$i]) }
            if ($diff) { throw 'Unsigned auto-pairing response' }
            $state = ($body | ConvertFrom-Json).state
            [pscustomobject]@{Status=$status;State=[string]$state}
        } finally { $response.Dispose() }
    } catch [Net.WebException] {
        $errorResponse = $_.Exception.Response
        if ($errorResponse) { $code = [int]$errorResponse.StatusCode; $errorResponse.Dispose(); return [pscustomobject]@{Status=$code;State='rejected'} }
        throw
    } finally { $request.Abort() }
}

# Pairs this PC with the board without the manual form. Runs only while the PC has
# no board key, or after the board rejected the stored key (403); it never replaces
# a key until the board confirms the derived one as durably saved.
function Update-ChatBoardAutoPair($Root,$EndpointPath,$Context,$Directory) {
    $now = [DateTime]::UtcNow
    if ($Context.AutoPairNext -and $now -lt $Context.AutoPairNext) { return }
    $ep = $null
    try { $ep = Get-ChatEndpoint $EndpointPath } catch { $Context.AutoPairNext = $now.AddMinutes(1); return }
    $present = Get-ChatSecretPresent $Root $ep.Device $Context.Client
    if ($present -and (-not $Context.BoardRejected -or $Context.Device -cne $ep.Device)) { return }
    $state = [ordered]@{checked_utc=$now.ToString('o');device=$ep.Device;state='';detail=$null}
    $retry = 10
    try {
        $identityPath = Join-Path $Directory 'agent-update-identity.json'
        $identity = $null
        if ([IO.File]::Exists($identityPath)) { $identity = [IO.File]::ReadAllText($identityPath) | ConvertFrom-Json }
        if (-not $identity -or [string]$identity.device -ine $ep.Device -or [string]$identity.secret -cnotmatch '\A[0-9a-f]{64}\z') {
            $state.state = 'no-update-identity'
            $state.detail = 'Агент ще не отримав ключ каналу оновлень від цього табло.'
        } else {
            $key = Get-ChatDerivedKey ([string]$identity.secret) $Context.Client
            $probe = @{Base=$ep.Base;Stop=$Context.Stop}
            $boot = (Invoke-ChatRest $probe state).boot
            if ($boot -isnot [string] -or $boot -cnotmatch '\A[0-9a-f]{16}\z') { throw 'Invalid board boot' }
            $result = Invoke-ChatAutoEnroll $ep.Base $Context.Client $key $boot
            switch ($result.Status) {
                200 {
                    if ($result.State -cne 'enrolled') { throw 'Board did not confirm durable enrollment' }
                    Save-ChatSecret $Root $ep.Device $Context.Client $key
                    $Context.Key = $null; $Context.Device = $null; $Context.Seq = 0L; $Context.SequenceLimit = 0L
                    $Context.BoardRejected = $false
                    $state.state = 'enrolled'; $retry = 0
                    if (-not $Context.AutoPairLogged) { Write-ChatDiagnosticLog $Context "board $($ep.Device) paired automatically"; $Context.AutoPairLogged = $true }
                }
                202 { $state.state = 'pending'; $retry = 0.5 }
                409 {
                    # Firmware also returns 409 until the first telemetry heartbeat arrives.
                    $state.state = 'waiting-for-telemetry-or-binding'
                    $state.detail = 'Очікуємо телеметрію ПК. Якщо стан повторюється, перевірте реєстрацію ключа на табло.'
                    $retry = 1
                }
                403 { $state.state = 'identity-mismatch'; $state.detail = 'Табло не прийняло підтвердження: ключ оновлень застарів.'; $retry = 60 }
                { $_ -in 400,404 } { $state.state = 'unsupported'; $state.detail = 'Прошивка табло ще не підтримує автоматичне підключення.'; $retry = 360 }
                default { $state.state = "http-$($result.Status)"; $retry = 5 }
            }
        }
    } catch {
        $state.state = 'unreachable'; $state.detail = $_.Exception.Message; $retry = 5
    }
    $Context.AutoPairNext = if ($retry -gt 0) { $now.AddMinutes($retry) } else { $null }
    if ($state.state -cne 'enrolled' -and $Context.AutoPairState -cne $state.state) {
        Write-ChatDiagnosticLog $Context "board auto-pairing: $($state.state) $($state.detail)"
    }
    $Context.AutoPairState = $state.state
    try { Write-ChatObject (Join-Path $Root 'board-auto.json') $state } catch { }
}

function Get-ChatMac([byte[]]$Key,[string]$Value) {
    $h = [Security.Cryptography.HMACSHA256]::new($Key)
    try { [BitConverter]::ToString($h.ComputeHash($chatUtf8.GetBytes($Value))).Replace('-','').ToLowerInvariant() }
    finally { $h.Dispose() }
}

function Get-ChatSequence($Context) {
    if ($Context.Seq -ge $Context.SequenceLimit) {
        $path = Join-Path $Context.Root ("sequence-" + $Context.Device + "-" + $Context.Client + ".json")
        Assert-AgentPlainPath $path
        $last = if ([IO.File]::Exists($path)) { (Read-ChatObject $path).limit } else { 0L }
        if ([string]$last -cnotmatch '\A[0-9]{1,16}\z' -or [long]$last -gt 9007199254736895L) { throw 'Invalid sequence state' }
        $start = [Math]::Max([long]$last,[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
        $limit = $start + 4096L
        Write-ChatObject $path @{limit=$limit}
        $Context.Seq = $start
        $Context.SequenceLimit = $limit
    }
    $Context.Seq = 1L + $Context.Seq
    $Context.Seq
}

function Invoke-ChatRest($Context,[ValidateSet('state','send','roster')]$Operation,
        [string]$Id='', [string]$To='', [string]$Body='') {
    if ($Context.Stop -and $Context.Stop.WaitOne(0)) { throw 'Chat session stopping' }
    $path = "/chat/$Operation"
    $request = [Net.HttpWebRequest]::Create($Context.Base + $path)
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.Method = 'POST'
    $request.Timeout = 2500
    $request.ReadWriteTimeout = 2000
    $request.MaximumResponseHeadersLength = 8
    $request.KeepAlive = $false
    $request.ContentType = 'text/plain; charset=utf-8'
    $bytes = $chatUtf8.GetBytes($Body)
    if ($bytes.Length -gt 512) { throw 'Oversize chat body' }
    $request.ContentLength = $bytes.Length
    if ($Operation -ne 'state') {
        $seq = Get-ChatSequence $Context
        $client = $Context.Client
        $boot = $Context.Boot
        $request.Headers['X-Chat-Client'] = $client
        $request.Headers['X-Chat-Seq'] = [string]$seq
        $request.Headers['X-Chat-Mac'] = Get-ChatMac $Context.Key ("LFCHAT1",$boot,$client,$seq,$path,$Id,$To,$Body -join [char]10)
        if ($Id) { $request.Headers['X-Chat-Id'] = $Id }
        if ($To) { $request.Headers['X-Chat-To'] = $To }
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        if ($bytes.Length) {
            $s = $request.GetRequestStream()
            try { $s.Write($bytes,0,$bytes.Length) } finally { $s.Dispose() }
        }
        $response = $request.GetResponse()
        try {
            if ([int]$response.StatusCode -ne 200 -or $response.ContentLength -gt 8192) { throw 'Invalid chat response' }
            $stream = $response.GetResponseStream()
            $memory = [IO.MemoryStream]::new()
            try {
                $buffer = [byte[]]::new(1024)
                while (($count = $stream.Read($buffer,0,$buffer.Length)) -gt 0) {
                    if ($timer.ElapsedMilliseconds -gt 4500 -or $memory.Length + $count -gt 8192) { throw 'Chat response limit' }
                    $memory.Write($buffer,0,$count)
                }
                $json = $chatUtf8.GetString($memory.ToArray())
            } finally { $memory.Dispose(); $stream.Dispose() }
            if ($Operation -ne 'state') {
                $mac = Get-ChatMac $Context.Key ("LFCHAT1-REPLY",$boot,$client,$seq,$json -join [char]10)
                $actual = $response.Headers['X-Chat-Reply']
                if ($actual -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Unsigned chat response' }
                $diff = 0
                for ($i=0; $i -lt 64; $i++) { $diff = $diff -bor ([int]$actual[$i] -bxor [int]$mac[$i]) }
                if ($diff) { throw 'Invalid chat response signature' }
            }
            ConvertFrom-Json -InputObject $json -ErrorAction Stop
        } finally { $response.Dispose() }
    } catch [Net.WebException] {
        $errorResponse = $_.Exception.Response
        if ($errorResponse) {
            $failure = [InvalidOperationException]::new('Chat request rejected')
            $failure.Data['Status'] = [int]$errorResponse.StatusCode
            # The board does not know this PC's key: let automatic pairing try once.
            if ($failure.Data['Status'] -eq 403 -and $Operation -ne 'state' -and -not $Context.BoardRejected) {
                $Context.BoardRejected = $true
                $Context.AutoPairNext = $null
            }
            $errorResponse.Dispose()
            throw $failure
        }
        throw
    } finally { $request.Abort() }
}

function Test-ChatText($Value) {
    $Value -is [string] -and $Value.Length -gt 0 -and $Value -notmatch '[\x00-\x09\x0b-\x1f\x7f]' -and $chatUtf8.GetByteCount($Value) -le 512
}

function Test-ChatPeerFields($id,$name,$pin) {
    $id -is [string] -and $id -cmatch '\A[0-9A-F]{8}\z' -and
        $pin -is [string] -and $pin -cmatch '\A[0-9A-F]{64}\z' -and
        $name -is [string] -and -not [string]::IsNullOrWhiteSpace($name) -and
        $name.Length -le 128 -and $name -notmatch '[\p{Cc}]'
}

function New-ChatTrustBinding($directory,$row) {
    $path = Join-Path $directory ($row.id + '.json')
    Assert-AgentPlainPath $path
    $temporary = Join-Path $directory ([guid]::NewGuid().ToString('N') + '.tmp')
    $bytes = $chatUtf8.GetBytes((ConvertTo-Json -InputObject $row -Compress))
    $stream = [IO.File]::Open($temporary,'CreateNew','Write','None')
    try {
        try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        # Same-volume, no-overwrite publication also arbitrates with the manual UI.
        # Operators revoke by renaming the binding. A later manual approval writes
        # a new .json binding independently and remains authoritative.
        if ([IO.File]::Exists($path) -or (Test-Path -LiteralPath "$path.revoked" -ErrorAction Stop)) { return }
        try { [IO.File]::Move($temporary,$path) } catch [IO.IOException] {
            if (-not [IO.File]::Exists($path)) { throw }
        }
    } finally { [IO.File]::Delete($temporary) }
}

function Get-ChatTrustState($directory,$Context) {
    $bindings = @{}
    $readErrors = @{}
    $pins = @{}
    $files = 0
    foreach ($file in [IO.Directory]::EnumerateFiles($directory,'*.json')) {
        $files++
        $id = [IO.Path]::GetFileNameWithoutExtension($file)
        try { $row = Read-ChatObject $file } catch {
            # An unreadable file grants no trust. Only an I/O failure on an
            # existing binding can pause a pinned delivery for another scan.
            $cause = $_.Exception.GetBaseException()
            if ($cause -is [IO.IOException] -and $cause -isnot [IO.FileNotFoundException] -and
                $cause -isnot [IO.DirectoryNotFoundException] -and $id -cmatch '\A[0-9A-F]{8}\z' -and
                [IO.File]::Exists($file)) { $readErrors[$id] = $true }
            continue
        }
        if ($row.fingerprint -is [string] -and $row.fingerprint -cmatch '\A[0-9A-F]{64}\z') {
            $pins[$row.fingerprint] = 1 + [int]$pins[$row.fingerprint]
        }
        if ($row.id -cne $id -or $id -ceq $Context.Client -or $row.fingerprint -ceq $Context.Peer.Pin -or
            -not (Test-ChatPeerFields $row.id $row.name $row.fingerprint)) { continue }
        if ($bindings.Count -lt 64) { $bindings[$id] = $row }
    }
    foreach ($id in @($bindings.Keys)) {
        if ($pins[$bindings[$id].fingerprint] -ne 1) { $bindings.Remove($id) }
    }
    @{Bindings=$bindings;Pins=$pins;Count=$files;ReadErrors=$readErrors}
}

function Sync-ChatTrust($Root,$Context) {
    $directory = Join-Path $Root 'trusted'
    $state = Get-ChatTrustState $directory $Context
    # The worker lock serializes automatic writers. Only the live runtime can attest
    # that its signed discovery candidates are restricted to the physical LAN.
    $knownOnly = [IO.Path]::Combine($Root,'airdrop-known-only')
    if (![IO.File]::Exists($knownOnly) -and
        $Context.Peer.PhysicalLanCandidatesOnly -is [bool] -and $Context.Peer.PhysicalLanCandidatesOnly -and
        $Context.Peer.Pin -cmatch '\A[0-9A-F]{64}\z' -and $state.Count -lt 64) {
        $candidates = @(Get-ChatPeerCandidates $Context.Peer)
        $ids = @{}
        $pins = @{}
        foreach ($peer in $candidates) {
            if ($peer.id -is [string]) { $ids[$peer.id] = 1 + [int]$ids[$peer.id] }
            if ($peer.pin -is [string]) { $pins[$peer.pin] = 1 + [int]$pins[$peer.pin] }
        }
        $attempted = $false
        foreach ($peer in $candidates) {
            if (-not (Test-ChatPeerFields $peer.id $peer.name $peer.pin) -or
                $peer.id -ceq $Context.Client -or $peer.pin -ceq $Context.Peer.Pin -or
                $ids[$peer.id] -ne 1 -or $pins[$peer.pin] -ne 1 -or
                $state.Pins.ContainsKey($peer.pin) -or $state.Bindings.ContainsKey($peer.id)) { continue }
            if (Test-Path -LiteralPath (Join-Path $directory ($peer.id + '.json.revoked')) -ErrorAction Stop) { continue }
            if ([IO.File]::Exists($knownOnly)) { break }
            $attempted = $true
            New-ChatTrustBinding $directory ([ordered]@{id=$peer.id;name=$peer.name;fingerprint=$peer.pin})
            $state.Count++
            if ($state.Count -ge 64) { break }
        }
        # Reload the actual winner, including concurrent manual approvals and pin collisions.
        if ($attempted) { $state = Get-ChatTrustState $directory $Context }
    }
    $bindings = $state.Bindings
    if (-not $Context.Applied) { $Context.Applied = @{} }
    foreach ($id in @($Context.Applied.Keys)) {
        $old = $Context.Applied[$id]
        $new = $bindings[$id]
        if (-not $new -or $old.fingerprint -cne $new.fingerprint -or $old.name -cne $new.name) {
            Remove-ChatPeerTrust $Context.Peer $id
            $Context.Applied.Remove($id)
        }
    }
    if ($Context.Peer) {
        foreach ($id in $bindings.Keys) {
            if (-not $Context.Applied.ContainsKey($id)) {
                $row = $bindings[$id]
                try { Set-ChatPeerTrust $Context.Peer $id $row.name $row.fingerprint } catch { continue }
                $Context.Applied[$id] = $row
                try {
                    $hint = Read-ChatObject (Join-Path $Root "routes/$id.json")
                    if ($hint.pin -ceq $row.fingerprint) {
                        $port = 4215
                        if ($hint.port -is [int] -and $hint.port -ge 1 -and $hint.port -le 65535) { $port = $hint.port }
                        $Context.Peer.RestoreRoute($id,$row.fingerprint,[string]$hint.address,$port)
                        $row | Add-Member NoteProperty savedRoute $hint.address -Force
                        $row | Add-Member NoteProperty savedPort $port -Force
                    }
                } catch { }
            }
        }
    }
    $Context.Bindings = $bindings
    $Context.TrustReadErrors = $state.ReadErrors
}

function Update-ChatCertificateContinuity($Root,$Context) {
    if (!$Context.Peer.PSObject.Methods['Observations']) { return }
    $changes = @($Context.Peer.Observations() | Where-Object { $_.reason -ceq 'key-changed' -and $_.age_ms -lt 16000 })
    $proofs = @()
    if ($Context.Peer.PSObject.Methods['RecoveryProofs']) {
        $proofs = @($Context.Peer.RecoveryProofs() | Where-Object { $_.age_ms -lt 16000 })
    }
    foreach ($peer in (Get-ChatPeerRoster $Context.Peer)) {
        $binding = $Context.Bindings[$peer.id]
        if (!$binding -or $binding.fingerprint -cne $peer.pin) { continue }
        $newPin = $binding.fingerprint
        $key = $binding.certificate_key
        $expires = $binding.certificate_expires
        $recoveryKey = $binding.recovery_key
        $peerProofs = @($proofs | Where-Object { $_.id -ceq $peer.id -and $_.name -ceq $binding.name })
        if ($peer.online -and !$recoveryKey) {
            $enrollment = @($peerProofs | Where-Object {
                $_.replacement_pin -ceq $binding.fingerprint -and $_.certificate_key -cmatch '\A[0-9a-f]{64}\z'
            } | Group-Object certificate_key)
            if ($enrollment.Count -eq 1) {
                $recoveryKey = $enrollment[0].Name
                if (!$expires) { $expires = $enrollment[0].Group[0].certificate_expires }
            }
        }
        if ($peer.online -and $peer.certificate_key -cmatch '\A[0-9a-fA-F]{64}\z' -and !$key) {
            $key = $peer.certificate_key
            $expires = $peer.certificate_expires
        } elseif (!$peer.online -and $expires -is [long]) {
            $sameKey = @($changes | Where-Object {
                $_.id -ceq $peer.id -and $_.name -ceq $binding.name -and $key -and $_.certificate_key -ceq $key
            })
            $recovered = @($peerProofs | Where-Object { $recoveryKey -and $_.certificate_key -ceq $recoveryKey })
            $offers = @(($sameKey + $recovered) | Where-Object {
                $_.certificate_expires -gt $expires -and $_.replacement_pin -cne $Context.Peer.Pin -and
                $_.replacement_pin -cne $binding.fingerprint -and
                (Test-ChatPeerFields $_.id $_.name $_.replacement_pin)
            } | Group-Object replacement_pin)
            if ($offers.Count -eq 1) {
                $offer = $offers[0].Group[0]
                $newPin = $offer.replacement_pin
                $expires = $offer.certificate_expires
                if ($offer.reason -ceq 'recovery-proof') { $key = $null }
            }
        }
        if ($newPin -ceq $binding.fingerprint -and $key -ceq $binding.certificate_key -and $recoveryKey -ceq $binding.recovery_key) { continue }
        $stage = Join-Path $Root 'wpf-pending'
        $lockPath = Join-Path $stage 'writer.lock'
        $lock = $null
        try {
            Assert-AgentPlainPath $lockPath
            [void][IO.Directory]::CreateDirectory($stage)
            $lock = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
            $state = Get-ChatTrustState (Join-Path $Root 'trusted') $Context
            $current = $state.Bindings[$peer.id]
            if (!$current -or $current.name -cne $binding.name -or $current.fingerprint -cne $binding.fingerprint -or
                $current.certificate_key -cne $binding.certificate_key -or $current.certificate_expires -ne $binding.certificate_expires -or
                $current.recovery_key -cne $binding.recovery_key -or
                ($newPin -cne $current.fingerprint -and $state.Pins.ContainsKey($newPin))) { continue }
            if ($newPin -cne $current.fingerprint -and @(Get-ChatPeerRoster $Context.Peer |
                Where-Object { $_.id -ceq $peer.id -and $_.online }).Count) { continue }
            Write-ChatObject (Join-Path $Root "trusted/$($peer.id).json") @{id=$peer.id;name=$binding.name;
                fingerprint=$newPin;certificate_key=$key;certificate_expires=$expires;recovery_key=$recoveryKey}
        } catch [IO.IOException] {
            # A local confirmation may hold the writer lock. Retry next cycle.
        } finally { if ($lock) { $lock.Dispose() } }
    }
}

# A stalled telemetry loop must stop advertising work. Only a monotonic deadline
# crosses runspaces; the transport never reads a session transcript.
function Set-ChatCometActivity($Session,[bool]$Working) {
    $Session.Transport.AiWorkingUntil = if ($Working) {
        [Diagnostics.Stopwatch]::GetTimestamp() + 15L * [Diagnostics.Stopwatch]::Frequency
    } else { 0L }
}

# Only aggregate counters and quota percentages cross the worker boundary.
function Set-ChatAiStats($Session,[string]$Payload) {
    if (!$Session -or !$Session.Transport) { return }
    $Session.Transport.AiStats = $Payload
    $peer=$Session.Transport.Peer
    if ($peer -and $peer.PSObject.Methods['SetAiStats']) {
        # Publish directly; an older roster cycle must never overwrite this payload.
        if (Test-ChatStatsFormat $Payload) { $peer.SetAiStats($Payload) }
        else { $peer.SetAiStats('') }
    }
}

function Test-ChatStatsFormat($Value) {
    return ($Value -is [string] -and $Value.Length -le 136 -and
        $Value -cmatch '\A[0-9]{8}(?:,(?:-1|[0-9]{1,16})){4}(?:,(?:-1|[0-9]{1,2}|100)){2},[0-9]{10}\z')
}

# Merge only counters from the same pinned agent. Missing is -1; zero
# and downward corrections are real measurements. Never refresh a cached quota.
function Merge-ChatStats($Cache,$Id,$Pin,$Data,$Times='') {
    $old = $Cache[$Id]
    if ($old -and $old.pin -cne $Pin) { $Cache.Remove($Id); $old=$null }
    if (!(Test-ChatStatsFormat $Data)) { return $old }
    if ($old -and $old.raw -ceq $Data) { return $old }
    $v=$Data.Split(',')
    $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if ([long]$v[7] -gt $now+120) { return $old }
    if ($old) {
        $prior=$old.data.Split(',')
        if ([long]$prior[7] -gt [long]$v[7]) { return $old }
        $previousTimes=$old.times.Split(',')
    }
    $at=@($v[7],$v[7],$v[7],$v[7])
    if ($Times -cmatch '^\d{10}(,\d{10}){3}$') { $at=$Times.Split(',') }
    for ($i=1;$i -le 4;$i++) {
        if ($old -and $v[$i] -eq '-1' -and ($i -gt 2 -or $prior[0] -ceq $v[0])) {
            $v[$i]=$prior[$i]
            $at[$i-1]=$previousTimes[$i-1]
        }
    }
    $record=@{pin=$Pin;raw=$Data;data=($v -join ',');times=($at -join ',')}
    $Cache[$Id]=$record
    return $record
}

function Import-ChatStats($Cache,$Snapshot,$Client,$Pin) {
    if (!$Pin -or $Snapshot.self_id -cne $Client -or $Snapshot.self_fingerprint -cne $Pin) { return }
    foreach ($entry in $Snapshot.agents) {
        if ($entry.id -ceq $Client) { $key=$Pin }
        elseif ($entry.trusted -eq $true -and !$entry.key_changed -and
            (Test-ChatPeerFields $entry.id $entry.name $entry.fingerprint)) { $key=$entry.fingerprint }
        else { continue }
        [void](Merge-ChatStats $Cache $entry.id $key $entry.ai_stats $entry.ai_token_at)
    }
}

function Publish-ChatRoster($Root,$Context,$EndpointPath) {
    $Context.Online = @{}
    $working = [long]$Context.Transport.AiWorkingUntil -gt [Diagnostics.Stopwatch]::GetTimestamp()
    $rows = @([ordered]@{id=$Context.Client;name=$Context.Name;online=$true})
    # Current decisions only. Do not persist these in ai-history or use them for elections.
    $choices=@{}
    $eventReports=@{}
    if ($Context.Transport.QuotaEvents) { $rows[0].quota_events=$Context.Transport.QuotaEvents }
    if ($Context.Peer -and $Context.Peer.PSObject.Methods['UsageStates']) {
        foreach ($report in $Context.Peer.UsageStates()) {
            $eventParts=$report.Split(',',3)
            if ($eventParts.Count -eq 3) { $eventReports[$eventParts[0]]=$eventParts[2] }
        }
    }
    if ($Context.Transport.ClaudeLeader) { $rows[0].claude_leader=$Context.Transport.ClaudeLeader }
    if ($Context.Peer -and $Context.Peer.PSObject.Methods['ClaudeStates']) {
        foreach ($report in $Context.Peer.ClaudeStates()) {
            $fields=$report.Split(',')
            if ($fields.Count -eq 9) { $choices[$fields[0]]=$fields }
        }
    }
    $stats = $Context.Transport.AiStats
    if (!(Test-ChatStatsFormat $stats)) { $stats = '' }
    if ($null -eq $Context.StatsCache) { $Context.StatsCache=@{} }
    if ($Context.Peer.Pin -and !$Context.StatsLoaded) {
        foreach ($file in 'ai-history.json','roster.json') {
            try {
                $previous=Read-ChatObject (Join-Path $Root $file) 65536
                Import-ChatStats $Context.StatsCache $previous $Context.Client $Context.Peer.Pin
            } catch { }
        }
        Import-ChatStats $Context.StatsCache $Context.Transport.PreviousRoster $Context.Client $Context.Peer.Pin
        if ($Context.Transport.PreviousRoster) { $Context.Transport.PreviousRoster=$null }
        $Context.StatsLoaded=$true
    }
    if ($Context.Peer.Pin) {
        $mine=Merge-ChatStats $Context.StatsCache $Context.Client $Context.Peer.Pin $stats
        if ($mine) { $rows[0].ai_stats=$mine.data; $rows[0].ai_token_at=$mine.times }
    } elseif ($stats) { $rows[0].ai_stats=$stats }
    $candidates = @()
    $replacements = @()
    if ($Context.Peer) {
        if ($Context.Peer.PSObject.Methods['SetAiWorking']) { $Context.Peer.SetAiWorking($working) }
        if ($Context.Peer.PSObject.Methods['SetAvatar']) {
            $profile = $null
            try { $profile = Read-ChatObject (Join-Path $Root 'profile.json') 1024 } catch {}
            if ($profile.style -is [string] -and $profile.palette -is [string]) {
                $Context.Peer.SetAvatar($profile.style,$profile.palette)
            } else { $Context.Peer.SetAvatar('','') }
        }
        $changedKeys = @{}
        if ($Context.Peer.PSObject.Methods['Observations']) {
            foreach ($observation in $Context.Peer.Observations()) {
                if ($observation.reason -ceq 'key-changed' -and $observation.age_ms -lt 60000) {
                    if (!$changedKeys.ContainsKey($observation.id)) { $changedKeys[$observation.id] = @() }
                    $changedKeys[$observation.id] += $observation
                }
            }
        }
        foreach ($peer in (Get-ChatPeerRoster $Context.Peer | Sort-Object id)) {
            $binding = $Context.Applied[$peer.id]
            if ($binding) {
                if ($peer.address -and $peer.online -and ($binding.savedRoute -cne $peer.address -or $binding.savedPort -ne $peer.port)) {
                    try {
                        Write-ChatObject (Join-Path $Root "routes/$($peer.id).json") @{pin=$binding.fingerprint;address=$peer.address;port=$peer.port}
                        $binding | Add-Member NoteProperty savedRoute $peer.address -Force
                        $binding | Add-Member NoteProperty savedPort $peer.port -Force
                    } catch { }
                }
                if ($peer.online) { $Context.Online[$peer.id] = $true }
                $row = [ordered]@{id=$peer.id;name=$binding.name;online=[bool]$peer.online;trusted=$true;fingerprint=$binding.fingerprint}
                if ($peer.online -and $peer.PSObject.Properties['widget'] -and $peer.widget) { $row.widget=$peer.widget }
                if ($peer.online -and $peer.PSObject.Properties['stats_ack_ms'] -and $peer.stats_ack_ms -ge 0) {
                    $row.stats_ack_ms=$peer.stats_ack_ms
                    $row.stats_queue_ms=$peer.stats_queue_ms
                }
                if ($peer.online -and $peer.PSObject.Properties['stats_links_ms'] -and $peer.stats_links_ms) {
                    $row.stats_links_ms=$peer.stats_links_ms
                }
                if ($peer.online -and $eventReports.ContainsKey($peer.id)) { $row.quota_events=$eventReports[$peer.id] }
                if ($peer.online -and $choices.ContainsKey($peer.id)) {
                    $choice=$choices[$peer.id]
                    $row.claude_leader=$choice[8]
                    $row.claude_reported=[long]$choice[7]
                    $row.claude_polling=$choice[2] -eq '2'
                    $row.claude_observed=[long]$choice[4]
                    $row.claude_retry_at=[long]$choice[6]
                }
                if (!$peer.online -and $changedKeys.ContainsKey($peer.id)) {
                    $row.key_changed = $true
                    $offers = @($changedKeys[$peer.id] | Group-Object replacement_pin)
                    if ($offers.Count -eq 1) {
                        $offer = $offers[0].Group[0]
                        if ($offer.name -ceq $binding.name -and (Test-ChatPeerFields $peer.id $offer.name $offer.replacement_pin)) {
                            $replacements += @{id=$peer.id;name=$offer.name;fingerprint=$offer.replacement_pin;old_fingerprint=$binding.fingerprint}
                        }
                    }
                }
                $sameIdentity = $peer.pin -ceq $binding.fingerprint -and $peer.name -ceq $binding.name
                # Presence alone does not prove a working file route. Reuse the
                # wire's authenticated observations without probing on each poll.
                $row.transfer_status = if ($peer.online) { 'unknown' } else { 'offline' }
                if ($sameIdentity -and !$row.key_changed) {
                    if ($peer.transfer_status -is [string] -and $peer.transfer_status -cin 'ready','blocked','offline','unknown') {
                        $row.transfer_status = $peer.transfer_status
                    }
                    $lastStats=Merge-ChatStats $Context.StatsCache $peer.id $peer.pin $peer.ai_stats
                    if ($lastStats) { $row.ai_stats=$lastStats.data; $row.ai_token_at=$lastStats.times }
                } else { $Context.StatsCache.Remove($peer.id) }
                $row.ai_working = $sameIdentity -and $peer.online -is [bool] -and $peer.online -and
                    $peer.ai_working -is [bool] -and $peer.ai_working
                if ($sameIdentity -and $peer.avatar_style -is [string]) {
                    $row.avatar_style = $peer.avatar_style
                    $row.avatar_palette = $peer.avatar_palette
                }
                $rows += $row
            }
        }
        $candidates = @(foreach ($peer in (Get-ChatPeerCandidates $Context.Peer | Sort-Object id,pin,address)) {
            [ordered]@{id=$peer.id;name=$peer.name;fingerprint=$peer.pin;address=[string]$peer.address}
        })
    }
    # Board availability is a local hint. Credentials are opened only for an explicitly queued board send.
    $ep = $null
    try { $ep = Get-ChatEndpoint $EndpointPath } catch {}
    $Context.Endpoint = $ep
    $boardReady = $ep -and [IO.File]::Exists((Join-Path $Root "chat-key-$($ep.Device)-$($Context.Client).bin"))
    $rows += [ordered]@{id='board';name='Табло';online=[bool]$boardReady}
    $snapshot = [ordered]@{self_id=$Context.Client;self_ai_working=$working;self_fingerprint=$Context.Peer.Pin;agents=$rows;candidates=$candidates;replacements=$replacements}
    $json = ConvertTo-Json -InputObject $snapshot -Depth 5 -Compress
    $active = $working -or ($rows.ai_working -contains $true)
    $refresh = $active -and (!$Context.RosterClock -or $Context.RosterClock.Elapsed.TotalSeconds -ge 8)
    # Idle rosters also serve as the live selection lease for board notices.
    $refresh = $refresh -or ($Context.RosterClock -and $Context.RosterClock.Elapsed.TotalSeconds -ge 20)
    if ($json -cne $Context.LastSnapshot -or $refresh) {
        Write-AgentDurable (Join-Path $Root 'roster.json') ($chatUtf8.GetBytes($json))
        # Keep a separate bounded restart snapshot, never replaying presence.
        if ($Context.StatsLoaded -and (!$Context.StatsClock -or $Context.StatsClock.Elapsed.TotalMinutes -ge 2)) {
            try {
                $history=@($rows | Where-Object { $_.ai_stats } | Select-Object id,name,trusted,fingerprint,ai_stats,ai_token_at)
                if ($history.Count) {
                    Write-ChatObject (Join-Path $Root 'ai-history.json') @{self_id=$Context.Client;self_fingerprint=$Context.Peer.Pin;agents=$history}
                    $Context.StatsClock=[Diagnostics.Stopwatch]::StartNew()
                }
            } catch { }
        }
        $Context.LastSnapshot = $json
        $Context.RosterClock = [Diagnostics.Stopwatch]::StartNew()
    }
}

# ---- Connectivity diagnostics -------------------------------------------------
# Diagnostics never change trust, routing or delivery. They explain why a PC is
# visible or not: worker files are network-check.json and board-roster.json (board
# runspace, slow checks) and diagnostics.json (transport runspace, merged report).

function Write-ChatDiagnosticLog($Context,[string]$Message) {
    $path = $Context.LogPath
    if ([string]::IsNullOrWhiteSpace($path)) { return }
    try {
        Add-Content -LiteralPath $path -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Chat: $Message" -Encoding UTF8
    } catch { }
}

function Read-ChatDiagnosticFile([string]$Path) {
    try {
        if (-not [IO.File]::Exists($Path)) { return $null }
        $info = [IO.FileInfo]::new($Path)
        if ($info.Length -gt 262144) { return $null }
        $chatUtf8.GetString([IO.File]::ReadAllBytes($Path)).TrimStart([char]0xfeff) | ConvertFrom-Json -ErrorAction Stop
    } catch { $null }
}

# Select the interface used by office peers. A private VPN running alongside
# a Public office adapter must not make the Private rules appear applicable.
function Get-ChatOfficeProfile($Network,[int]$Current) {
    $office = 0
    $attached = $false
    foreach ($adapter in $Network.adapters) {
        if (!$adapter.physical -or !(@($adapter.ipv4) -match '^10\.0\.0\.\d+/')) { continue }
        $attached = $true
        foreach ($p in $Network.profiles) {
            if ($p.adapter -ne $adapter.name) { continue }
            switch ($p.category) {
                'DomainAuthenticated' { $office = $office -bor 1 }
                'Domain' { $office = $office -bor 1 }
                'Private' { $office = $office -bor 2 }
                'Public' { $office = $office -bor 4 }
            }
        }
    }
    if ($office -band $Current) { $Current = $office -band $Current }
    @{mask=$Current; attached=$attached}
}

function Get-ChatNetworkCheck([switch]$Firewall) {
    $result = [ordered]@{checked_utc=[DateTimeOffset]::UtcNow.ToString('o');adapters=@();profiles=@();firewall=$null;errors=@()}
    try {
        Import-Module (Join-Path $PSHOME 'Modules/NetAdapter/NetAdapter.psd1') -ErrorAction Stop
        Import-Module (Join-Path $PSHOME 'Modules/NetTCPIP/NetTCPIP.psd1') -ErrorAction Stop
        $physical = @{}
        foreach ($a in @(Get-NetAdapter -Physical -ErrorAction Stop)) { $physical[[int]$a.ifIndex] = $true }
        $result.adapters = @(foreach ($a in @(Get-NetAdapter -ErrorAction Stop | Where-Object Status -eq 'Up')) {
            $ips = @(Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.IPAddress -notlike '169.254.*' } | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" })
            if (-not $ips.Count) { continue }
            [ordered]@{name=[string]$a.Name;description=[string]$a.InterfaceDescription;physical=[bool]$physical[[int]$a.ifIndex];ipv4=$ips}
        })
    } catch { $result.errors += "adapters: $($_.Exception.Message)" }
    try {
        Import-Module (Join-Path $PSHOME 'Modules/NetConnection/NetConnection.psd1') -ErrorAction Stop
        $result.profiles = @(foreach ($p in @(Get-NetConnectionProfile -ErrorAction Stop)) {
            [ordered]@{adapter=[string]$p.InterfaceAlias;category=[string]$p.NetworkCategory}
        })
    } catch { $result.errors += "profiles: $($_.Exception.Message)" }
    if ($Firewall) {
        try {
            # The COM policy is readable by standard users; NetSecurity port filters are not.
            $policy = New-Object -ComObject HNetCfg.FwPolicy2
            $shell = [IO.Path]::GetFullPath((Join-Path $PSHOME 'powershell.exe'))
            $office = Get-ChatOfficeProfile $result ([int]$policy.CurrentProfileTypes)
            $current = $office.mask
            $names = @{1='Domain';2='Private';4='Public'}
            $profileText = { param($mask) if ($mask -eq 0x7fffffff) { 'Any' } else { @(foreach ($k in 1,2,4) { if ($mask -band $k) { $names[$k] } }) -join ',' } }
            $portMatch = { param($list,[int]$port)
                if ([string]::IsNullOrWhiteSpace($list) -or $list -eq '*') { return $true }
                foreach ($part in ($list -split ',')) {
                    $range = $part.Trim() -split '-'
                    $low = 0; $high = 0
                    if ([int]::TryParse($range[0],[ref]$low)) {
                        if ($range.Count -eq 1) { if ($low -eq $port) { return $true } }
                        elseif ([int]::TryParse($range[1],[ref]$high) -and $port -ge $low -and $port -le $high) { return $true }
                    }
                }
                $false
            }
            $matches = @(foreach ($r in $policy.Rules) {
                if ($r.Direction -ne 1 -or -not $r.Enabled) { continue }
                $program = [string]$r.ApplicationName
                $anyProgram = [string]::IsNullOrWhiteSpace($program)
                if (-not $anyProgram -and [Environment]::ExpandEnvironmentVariables($program) -ine $shell) { continue }
                $protocol = [int]$r.Protocol
                $anyPort = [string]::IsNullOrWhiteSpace($r.LocalPorts) -or $r.LocalPorts -eq '*'
                # Ignore broad rules unrelated to this agent (any program, any port).
                if ($anyProgram -and $anyPort) { continue }
                $udp = ($protocol -eq 17 -or $protocol -eq 256) -and (& $portMatch $r.LocalPorts 4214)
                $tcp = ($protocol -eq 6 -or $protocol -eq 256) -and (& $portMatch $r.LocalPorts 4215)
                if (-not ($udp -or $tcp)) { continue }
                $action = 'Block'; if ($r.Action -eq 1) { $action = 'Allow' }
                if ($anyProgram) { $program = 'Any' }
                $applies = [bool]([int]$r.Profiles -band $current)
                $scope = ''
                if ($r.Grouping -ceq 'LED Forge Direct Peer Chat' -and $action -eq 'Allow' -and $r.Profiles -eq 4) {
                    $scope = '10.0.0.0/24'
                    $cidr = @($scope,'10.0.0.0/255.255.255.0','10.0.0.0-10.0.0.255')
                    $applies = $applies -and $office.attached -and $r.RemoteAddresses -in $cidr -and
                        (!$tcp -or $r.LocalAddresses -in $cidr)
                }
                [ordered]@{name=[string]$r.Name;action=$action;scope=$scope
                    profile=(& $profileText ([int]$r.Profiles));applies=$applies
                    udp4214=$udp;tcp4215=$tcp;program=$program}
            })
            $result.firewall = [ordered]@{current_profiles=(& $profileText $current);rules=$matches}
        } catch { $result.errors += "firewall: $($_.Exception.Message)" }
    }
    $result
}

function Get-ChatSignedBoardRoster($Context) {
    $roster = Invoke-ChatRest $Context roster
    $Context.BoardSpeedSupported = $roster.board_scroll_speed -is [bool] -and $roster.board_scroll_speed
    $Context.BoardSpeedDevice = $Context.Device
    $Context.BoardSpeedBoot = $Context.Boot
    return $roster
}

function Update-ChatBoardRoster($Root,$EndpointPath,$Context) {
    $result = [ordered]@{checked_utc=[DateTimeOffset]::UtcNow.ToString('o');status='not-paired';agents=@()}
    try {
        $Context.Endpoint = Get-ChatEndpoint $EndpointPath
        $result.device = $Context.Endpoint.Device
        if (-not [IO.File]::Exists((Join-Path $Root "chat-key-$($Context.Endpoint.Device)-$($Context.Client).bin"))) {
            return $result
        }
        Get-ChatBoardBoot $Root $Context $null
        $roster = Get-ChatSignedBoardRoster $Context
        $Context.BoardRejected = $false
        $result.status = 'ok'
        $result.agents = @(foreach ($a in @($roster.agents)) {
            if ($a.id -is [string] -and $a.id -cmatch '\A[0-9A-F]{8}\z') { [ordered]@{id=$a.id;name=[string]$a.name;online=[bool]$a.online} }
        })
    } catch {
        $status = $_.Exception.Data['Status']
        $result.status = if ($status -eq 403) { 'not-enrolled' } elseif ($status) { "http-$status" } else { 'unreachable' }
        $result.error = $_.Exception.Message
    }
    $result
}

function Update-ChatBoardConnection($Root,$EndpointPath,$Context,$Directory,[bool]$Watched) {
    $interval = if ($Watched -or $Context.WaitingForBoardKey) { 30 } else { 900 }
    if (-not $Context.RosterClock -or $Context.RosterClock.Elapsed.TotalSeconds -ge $interval) {
        $Context.RosterClock = [Diagnostics.Stopwatch]::StartNew()
        $roster = Update-ChatBoardRoster $Root $EndpointPath $Context
        $Context.WaitingForBoardKey = -not $roster.device -or $roster.status -eq 'not-paired'
        if ($Watched -or -not $Context.WaitingForBoardKey) {
            try { Write-ChatObject (Join-Path $Root 'board-roster.json') $roster } catch { }
        }
    }
    Update-ChatBoardAutoPair $Root $EndpointPath $Context $Directory
}

function Get-ChatPeerVerdict($Peer) {
    $o = $Peer.last_beacon
    if ($Peer.chat_online) {
        if ($Peer.send -and $Peer.send.result -cne 'ok' -and $Peer.send.age_s -lt 600) {
            return "Видно в мережі, але остання доставка не вдалася ($($Peer.send.result))."
        }
        return 'У мережі.'
    }
    $fresh = $o -and $o.age_s -lt 60
    if ($fresh) {
        switch ($o.reason) {
            'key-changed' { return "Під цим ID оголошується інший ключ, ніж підтверджений: перевстановлення Windows чи агента або чужий ПК. Не підтверджуйте автоматично: звірте відбиток із власником (розділ «Після перевстановлення Windows» в OFFICE_CHAT.md)." }
            'name-changed' { return "ПК перейменовано: довірено під іншим ім’ям. Його оголошення відкидаються ($($o.detail))." }
            'key-bound-to-other-id' { return "Цей ключ уже довірено для іншого ID ($($o.detail))." }
            'clock-skew' { return "Годинник того ПК відрізняється на $([Math]::Round($o.skew_ms/1000)) с (допустимо ±5 хв). Синхронізуйте час." }
            'outside-lan' { return "ПК в іншій підмережі ($($o.address)). Пряме виявлення працює лише в межах однієї підмережі." }
            'bad-signature' { return 'Оголошення має недійсний підпис.' }
            'certificate-expired' { return 'Сертифікат ПК прострочений або ще не дійсний (перевірте годинник).' }
            'table-full' { return 'Таблиця сусідів переповнена.' }
            'ok' { if (-not $Peer.trusted) { return 'Знайдено, але ще не підтверджено.' } }
        }
    }
    if ($Peer.board_online -eq $true) {
        return 'Табло бачить цей ПК, але його оголошення сюди не доходять. Перевірте вхідний UDP 4214 на цьому ПК, підмережу, ізоляцію Wi-Fi і запуск чату в колеги.'
    }
    if ($Peer.board_online -eq $false) { return 'Табло теж не бачить цей ПК: ймовірно, він вимкнений або агент не працює.' }
    if ($o) { return "Останнє оголошення $([int]$o.age_s) с тому." }
    return 'Від цього ПК не надходило оголошень.'
}

function Test-ChatDiagnosticsWatched($Root) {
    try { ([DateTime]::UtcNow - [IO.File]::GetLastWriteTimeUtc((Join-Path $Root 'diagnostics-active'))).TotalSeconds -lt 60 } catch { $false }
}

function Update-ChatPeerProbe($Root,$Context) {
    if ($Context.ProbeTask) {
        if (-not $Context.ProbeTask.IsCompleted) { return }
        $result = $Context.ProbeRequest
        try { $result.status = $Context.ProbeTask.GetAwaiter().GetResult() }
        catch { $result.status = $_.Exception.GetBaseException().Message }
        Write-ChatObject (Join-Path $Root 'peer-test-result.json') $result
        $Context.ProbeTask = $null
        Publish-ChatDiagnostics $Root $Context -Force
    }
    $path = Join-Path $Root 'peer-test.json'
    if (-not [IO.File]::Exists($path)) { return }
    $claim = Join-Path $Root 'peer-test-active.json'
    if ([IO.File]::Exists($claim)) { [IO.File]::Delete($claim) }
    [IO.File]::Move($path,$claim)
    try {
        $request = Read-ChatObject $claim
        if ($request.id -cnotmatch '\A[0-9A-F]{8}\z' -or $request.pin -cnotmatch '\A[0-9A-F]{64}\z' -or
            $request.token -cnotmatch $chatUuid -or ([datetime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($claim)).TotalSeconds -gt 30) { return }
        $result = @{id=$request.id;pin=$request.pin;token=$request.token;status='Прямий чат недоступний'}
        if ($Context.Peer) {
            $Context.ProbeRequest = $result
            $Context.ProbeTask = $Context.Peer.Probe($request.id,$request.pin)
        } else { Write-ChatObject (Join-Path $Root 'peer-test-result.json') $result }
    } finally { [IO.File]::Delete($claim) }
}

# Network diagnostics are advisory. Never send the Windows adapter list,
# rule names, raw errors or credentials. "Allow" is a rule, not proof of delivery.
function Get-ChatPolicyCode($Network) {
    if (!$Network -or !$Network.firewall) { return '000' }
    try {
        $age=([DateTimeOffset]::UtcNow-[DateTimeOffset]::Parse([string]$Network.checked_utc)).TotalSeconds
        if ($age -lt -5 -or $age -gt 210) { return '000' }
    } catch { return '000' }
    $mask=0
    foreach ($profile in ([string]$Network.firewall.current_profiles -split ',')) {
        switch ($profile) {
            'Domain'  { $mask=$mask -bor 1 }
            'Private' { $mask=$mask -bor 2 }
            'Public'  { $mask=$mask -bor 4 }
            'Any'     { $mask=7 }
        }
    }
    if (!$mask) { return '000' }
    $code=[string]$mask
    foreach ($field in 'udp4214','tcp4215') {
        $state=2
        foreach ($rule in $Network.firewall.rules) {
            if (!$rule.applies -or !$rule.$field) { continue }
            if ($rule.action -eq 'Block') { $state=3; break }
            if ($rule.action -eq 'Allow') { $state=1 }
        }
        $code+=[string]$state
    }
    $code
}

function Get-ChatRemoteHealth($Row) {
    if (!$Row.network_report -or $Row.report_age_ms -lt 0 -or $Row.report_age_ms -ge 45000) { return }
    $parts=$Row.network_report -split ','
    if ($parts.Count -ne 4 -or $parts[0] -cnotmatch '\A[0-7][0-3]{2}\z') { return }
    $policy='unknown','allow','missing','block'
    $mask=[int]$parts[0].Substring(0,1)
    $result=[ordered]@{
        profiles=@(if ($mask -band 1) {'Domain'}; if ($mask -band 2) {'Private'}; if ($mask -band 4) {'Public'})
        udp=$policy[[int]$parts[0].Substring(1,1)]
        tcp=$policy[[int]$parts[0].Substring(2,1)]
        heard=[int]$parts[1]; trusted=[int]$parts[2]; online=[int]$parts[3]
        received_utc=[DateTimeOffset]::UtcNow.AddMilliseconds(-$Row.report_age_ms).ToString('o')
    }
    if ($Row.visible_peers -and $Row.view_age_ms -ge 0 -and $Row.view_age_ms -lt 75000) {
        $result.view_utc=[DateTimeOffset]::UtcNow.AddMilliseconds(-$Row.view_age_ms).ToString('o')
        $result.visible_ids=@(if ($Row.visible_peers -cne '-') { $Row.visible_peers -split ',' })
    }
    $result
}

function Publish-ChatDiagnostics($Root,$Context,[switch]$Force) {
    if (-not $Context.DiagnosticClock) { $Context.DiagnosticClock = [Diagnostics.Stopwatch]::StartNew(); $Force = $true }
    if (-not $Force -and $Context.DiagnosticClock.Elapsed.TotalSeconds -lt 10) { return }
    $Context.DiagnosticClock.Restart()
    $peer = $Context.Peer
    if ($peer -and -not $Context.PeerSince) { $Context.PeerSince = [Diagnostics.Stopwatch]::StartNew() }
    if (-not $peer) { $Context.PeerSince = $null }
    $network = Read-ChatDiagnosticFile (Join-Path $Root 'network-check.json')
    if ($peer -and $peer.PSObject.Methods['SetNetworkPolicy']) {
        try { $peer.SetNetworkPolicy((Get-ChatPolicyCode $network)) } catch { }
    }
    $board = Read-ChatDiagnosticFile (Join-Path $Root 'board-roster.json')
    if ($board) {
        # A roster is requested only while the report is open; old presence would mislead.
        $boardAge = $null
        try { $boardAge = ([DateTimeOffset]::UtcNow - [DateTimeOffset]::Parse([string]$board.checked_utc)).TotalMinutes } catch { }
        if ($null -eq $boardAge -or $boardAge -gt 15) { $board = $null }
    }
    $observations = @(); $sends = @(); $lanLinks = @(); $linksKnown = $false
    if ($peer) {
        try { $observations = @($peer.Observations()); $sends = @($peer.SendErrors()) } catch { }
        try { $lanLinks = @($peer.LanLinkText()); $linksKnown = [bool]$peer.LanLinksKnown } catch { $lanLinks = @() }
    }
    $rows = @{}
    function Get-Row([string]$id) {
        if (-not $rows.ContainsKey($id)) { $rows[$id] = [ordered]@{id=$id;name=$null;trusted=$false;trusted_name=$null;chat_online=$false;board_online=$null;last_beacon=$null;send=$null;verdict=$null} }
        $rows[$id]
    }
    if ($Context.Bindings) {
        foreach ($id in $Context.Bindings.Keys) {
            $r = Get-Row $id; $r.trusted = $true; $r.trusted_name = [string]$Context.Bindings[$id].name; $r.name = $r.trusted_name
            $r.chat_online = [bool]($Context.Online -and $Context.Online.ContainsKey($id))
        }
    }
    if ($peer -and $peer.PSObject.Methods['Roster']) {
        foreach ($known in $peer.Roster()) {
            $r = Get-Row $known.id
            $r.fingerprint = $known.pin
            $r.contact_utc = $known.contact_utc
            $r.agent_version = $known.agent_version
            $r.file_capable = $known.file_capable
            $r.last_error = $known.last_error
            if ($r.trusted -and $known.pin -ceq $Context.Bindings[$known.id].fingerprint) {
                $r.remote_health = Get-ChatRemoteHealth $known
            }
        }
    }
    foreach ($o in ($observations | Sort-Object age_ms -Descending)) {
        if (-not $o.id -or $o.id -ceq $Context.Client) { continue }
        $r = Get-Row $o.id
        if (-not $r.name -and $o.name) { $r.name = $o.name }
        # Newest observation per ID wins (sorted oldest first).
        $r.last_beacon = [ordered]@{address=$o.address;reason=$o.reason;detail=$o.detail;skew_ms=$o.skew_ms;age_s=[int]($o.age_ms/1000);count=$o.count}
    }
    foreach ($s in $sends) {
        if (-not $s.id -or $s.id -cnotmatch '\A[0-9A-F]{8}\z') { continue }
        $r = Get-Row $s.id
        $r.send = [ordered]@{result=$s.reason;detail=$s.detail;address=$s.address;age_s=[int]($s.age_ms/1000)}
    }
    if ($board -and $board.status -ceq 'ok') {
        foreach ($a in @($board.agents)) {
            if ($a.id -ceq $Context.Client) { continue }
            $r = Get-Row $a.id
            $r.board_online = [bool]$a.online
            if (-not $r.name) { $r.name = $a.name }
        }
    }
    $peers = @(foreach ($id in ($rows.Keys | Sort-Object)) { $r = $rows[$id]; $r.verdict = Get-ChatPeerVerdict $r; $r })
    $warnings = @()
    if (-not $peer) { $warnings += "Прямий чат не запущено: $([string]$Context.PeerError)" }
    elseif ($linksKnown -and $lanLinks.Count -eq 0 -and -not ([string]$peer.BindText).StartsWith('127.')) { $warnings += 'Немає жодного фізичного мережевого адаптера з приватною IPv4-адресою. Пошук сусідів не працює (VPN, Hyper-V vEthernet чи Wi-Fi без адреси).' }
    elseif ($linksKnown -and $Context.PeerSince -and $Context.PeerSince.Elapsed.TotalSeconds -ge 90 -and
            -not @($observations | Where-Object { $_.age_ms -lt 60000 }).Count -and @($rows.Values | Where-Object trusted).Count) {
        $warnings += 'Цей ПК не отримує жодних оголошень від інших ПК. Перевірте вхідне правило брандмауера на цьому ПК (UDP 4214) і чи є інші ПК у цій підмережі.'
    }
    # Rejected (>15 s) beacons also carry the offset; if most neighbours disagree in the
    # same direction, this PC's own clock is the likely culprit.
    # Blame the local clock only when a strict majority (at least two) of recent
    # neighbours are off in the same direction.
    $skews = @($observations | Where-Object { $_.reason -cin @('ok','clock-skew') -and $_.age_ms -lt 120000 } | ForEach-Object { [long]$_.skew_ms })
    foreach ($side in @(@($skews | Where-Object { $_ -gt 5000 }), @($skews | Where-Object { $_ -lt -5000 }))) {
        if ($side.Count -ge 2 -and $side.Count * 2 -gt $skews.Count) {
            $sorted = @($side | Sort-Object)
            $typical = $sorted[[int][Math]::Floor(($sorted.Count-1)/2)]
            $warnings += "Годинник цього ПК, схоже, відрізняється від сусідів приблизно на $([Math]::Round(-$typical/1000)) с."
        }
    }
    if ($network -and $network.firewall) {
        $allowed = @($network.firewall.rules | Where-Object { $_.action -eq 'Allow' -and $_.applies -ne $false })
        $blocked = @($network.firewall.rules | Where-Object { $_.action -eq 'Block' -and $_.applies -ne $false })
        if ($blocked.Count) { $warnings += "Брандмауер має правило, що блокує чат: $(@($blocked.name) -join ', ')." }
        if (-not @($allowed | Where-Object udp4214).Count -or -not @($allowed | Where-Object tcp4215).Count) {
            $warnings += 'Немає правила брандмауера, що дозволяє вхідні UDP 4214 і TCP 4215. Запустіть configure_peer_firewall.cmd із розпакованого архіву та підтвердьте запит Windows.'
        }
    }
    if ($network.firewall -and (!$network.firewall.current_profiles -or $network.firewall.current_profiles -match 'Public') -and
        (!@($allowed | Where-Object udp4214).Count -or !@($allowed | Where-Object tcp4215).Count)) {
        foreach ($p in @($network.profiles)) {
            if ($p.category -eq 'Public') { $warnings += "Мережа «$($p.adapter)» (Public). Дозволи чату для Public обмежено офісною підмережею 10.0.0.0/24." }
        }
    }
    if ($board -and $board.status -cne 'ok' -and $board.status -cne 'not-paired') { $warnings += "Список табло недоступний ($($board.status))." }
    $boardAuto = Read-ChatDiagnosticFile (Join-Path $Root 'board-auto.json')
    if ($boardAuto -and $boardAuto.state -cin @('conflict','identity-mismatch','unsupported')) {
        $warnings += "Автоматичне підключення до табло не вдалося ($($boardAuto.state)): $($boardAuto.detail)"
    }
    $runtime = [ordered]@{running=[bool]$peer;error=$Context.PeerError;error_utc=$Context.PeerErrorUtc
        bind=$null;tcp_port=$null;discovery_port=$null;lan_links=@();last_receive_error=$null}
    $selfPin = $null
    if ($peer) {
        $selfPin = $peer.Pin
        $runtime.bind = $peer.BindText; $runtime.tcp_port = $peer.TcpPort; $runtime.discovery_port = $peer.DiscoveryPort
        $runtime.lan_links = @($lanLinks); $runtime.last_receive_error = $peer.LastReceiveError
    }
    $report = [ordered]@{
        generated_utc=[DateTimeOffset]::UtcNow.ToString('o'); self_id=$Context.Client; self_name=$Context.Name
        agent_version=$Context.AgentVersion; self_fingerprint=$selfPin; runtime=$runtime
        warnings=$warnings; peers=$peers; network=$network; board=$board; board_auto=$boardAuto
    }
    # Avoid idle disk churn: rewrite only when a state changes or while the report is open.
    $signature = (@($peers | ForEach-Object { "$($_.id)|$($_.trusted)|$($_.chat_online)|$($_.board_online)|$($_.last_beacon.reason)|$($_.send.result)|$($_.fingerprint)|$($_.agent_version)|$($_.file_capable)|$($_.last_error)|$($_.remote_health.udp)|$($_.remote_health.tcp)|$($_.remote_health.online)|$($_.remote_health.trusted)|$($_.remote_health.heard)|$($_.remote_health.profiles -join ',')|$($_.remote_health.visible_ids -join ',')" }) +
        $warnings + @([string]$runtime.running, [string]$runtime.error, (@($runtime.lan_links) -join ','))) -join "`n"
    if ($Force -or $signature -cne $Context.DiagnosticSignature -or (Test-ChatDiagnosticsWatched $Root)) {
        try {
            Write-AgentDurable (Join-Path $Root 'diagnostics.json') ($chatUtf8.GetBytes((ConvertTo-Json -InputObject $report -Depth 8 -Compress)))
            $Context.DiagnosticSignature = $signature
        } catch { }
    }
    # Log only state transitions, so a persistent problem costs one line.
    if (-not $Context.LoggedVerdicts) { $Context.LoggedVerdicts = @{} }
    foreach ($p in $peers) {
        $key = [string]$p.id
        $state = if ($p.chat_online) { 'online' } elseif ($p.last_beacon -and $p.last_beacon.age_s -lt 60) { [string]$p.last_beacon.reason } elseif ($p.board_online -eq $true) { 'board-only' } else { 'offline' }
        if ($Context.LoggedVerdicts[$key] -cne $state) {
            if ($Context.LoggedVerdicts.ContainsKey($key) -or $state -cne 'offline') {
                Write-ChatDiagnosticLog $Context "peer $key ($($p.name)) $state - $($p.verdict)"
            }
            $Context.LoggedVerdicts[$key] = $state
        }
    }
    $warningText = $warnings -join ' | '
    if ($Context.LoggedWarnings -cne $warningText) {
        if ($warningText) { Write-ChatDiagnosticLog $Context "warnings: $warningText" }
        elseif ($Context.LoggedWarnings) { Write-ChatDiagnosticLog $Context 'warnings cleared' }
        $Context.LoggedWarnings = $warningText
    }
}

function Get-ChatBoardBoot($Root,$Context,$Target) {
    $ep = $Context.Endpoint
    if (-not $ep) { throw 'Board endpoint unavailable' }
    if ($Target.device -and $Target.device -cne $ep.Device) { throw 'Selected board unavailable' }
    if ($Context.Device -cne $ep.Device -or -not $Context.Key) {
        $Context.Key = Get-ChatSecret $Root $ep.Device $Context.Client
        $Context.Device = $ep.Device
        $Context.Seq = 0L
        $Context.SequenceLimit = 0L
    }
    $Context.Base = $ep.Base
    $state = Invoke-ChatRest $Context state
    if ($state.boot -isnot [string] -or $state.boot -cnotmatch '\A[0-9a-f]{16}\z') { throw 'Invalid board boot' }
    $Context.Boot = $state.boot
}

function Test-ChatAttachmentName($Name) {
    $Name -is [string] -and -not [string]::IsNullOrWhiteSpace($Name) -and $Name.Length -le 120 -and
        $Name -ceq $Name.Trim() -and $Name -notmatch '[<>:"/\\|?*\p{Cc}\p{Cf}]|\.$' -and
        $Name -notmatch '^(CON|AUX|NUL|PRN|CONIN\$|CONOUT\$|(?:COM|LPT)[0-9\u00b9\u00b2\u00b3]) *(?:\.|$)'
}

function Test-ChatAttachmentDescriptor($Attachment) {
    $null -ne $Attachment -and (Test-ChatAttachmentName $Attachment.name) -and
        ($Attachment.size -is [int] -or $Attachment.size -is [long]) -and
        $Attachment.size -ge 0 -and
        $Attachment.sha256 -is [string] -and $Attachment.sha256 -cmatch '\A[0-9a-f]{64}\z'
}

function Get-ChatAttachmentPath($Root,$Id,$Attachment,[switch]$Received) {
    if ($Id -isnot [string] -or $Id -cnotmatch $chatUuid -or -not (Test-ChatAttachmentDescriptor $Attachment)) { return }
    try {
        if ($Received) {
            if ($Attachment.path -isnot [string]) { return }
            $path = [IO.Path]::GetFullPath($Attachment.path)
            $downloads = [IO.Path]::GetFullPath((Get-ChatDownloadsDirectory))
            $parent = [IO.Path]::GetDirectoryName($path)
            if ($path -cne $Attachment.path -or
                ($parent.TrimEnd('\') -ine $downloads.TrimEnd('\') -and $parent -ine (Join-Path $downloads 'Офісний чат')) -or
                !(Test-ChatSavedLeaf $Attachment.name ([IO.Path]::GetFileName($path)) $false)) { return }
        } else {
            $path = Join-Path $Root "outgoing-attachments/$Id.bin"
        }
        Assert-AgentPlainPath $path
        $file = [IO.FileInfo]::new($path)
        if ($file.Exists -and $file.Length -eq $Attachment.size) { return $file.FullName }
    } catch { return }
}

function Test-ChatSavedLeaf($Original,$Leaf,[bool]$Directory) {
    if ($Leaf -ceq $Original) { return $true }
    $stem = if ($Directory) {$Original} else {[IO.Path]::GetFileNameWithoutExtension($Original)}
    $ext = if ($Directory) {''} else {[IO.Path]::GetExtension($Original)}
    $Leaf -cmatch ('\A'+[regex]::Escape($stem)+' \([1-9][0-9]{0,2}\)'+[regex]::Escape($ext)+'\z')
}

function Test-ChatTransferName([string]$Name) {
    # Reserve internal stage names and DOS short aliases, not every literal tilde.
    (Test-ChatAttachmentName $Name) -and $Name -notmatch '^(?:\.lf-|[^.]{1,6}~[0-9]+(?:\.|$))'
}

function Get-ChatReceivedItemPath($Message,[int]$Index,[switch]$AllItems) {
    if ($Message.id -cnotmatch $chatUuid -or $Message.attachments -isnot [array] -or
        $Index -lt 0 -or $Index -ge $Message.attachments.Count) { return }
    try {
        $folder = [IO.Path]::GetFullPath((Join-Path (Get-ChatDownloadsDirectory) 'Офісний чат'))
        $parent = $null
        $names = @{}
        foreach ($item in $Message.attachments) {
            if (!(Test-ChatTransferName $item.name) -or
                $names.ContainsKey($item.name) -or $item.directory -isnot [bool] -or
                ($item.size -isnot [int] -and $item.size -isnot [long]) -or $item.size -lt 0 -or
                $item.path -isnot [string] -or [IO.Path]::GetFullPath($item.path) -cne $item.path) { return }
            $names[$item.name] = $true
            $actualParent = [IO.Path]::GetDirectoryName($item.path)
            $leaf = [IO.Path]::GetFileName($item.path)
            if ($Message.attachments.Count -gt 1) {
                if ([IO.Path]::GetDirectoryName($actualParent) -ine $folder -or ($parent -and $actualParent -ine $parent) -or
                    !(Test-ChatSavedLeaf ("Transfer "+$Message.id) ([IO.Path]::GetFileName($actualParent)) $true) -or
                    $leaf -cne $item.name) { return }
            } elseif ($actualParent -ine $folder -or !(Test-ChatSavedLeaf $item.name $leaf $item.directory)) { return }
            $parent = $actualParent
        }
        # Validate the shared parent and collision names once for a Windows drag.
        # Never return a partial list if any member disappeared.
        $selected = if ($AllItems) { $Message.attachments } else { $Message.attachments[$Index] }
        $resolved = foreach ($item in $selected) {
            Assert-AgentPlainPath $item.path
            if ($item.directory) {
                if (![IO.Directory]::Exists($item.path)) { return }
                $item.path
            } else {
                $file = [IO.FileInfo]::new($item.path)
                if (!$file.Exists -or $file.Length -ne $item.size) { return }
                $file.FullName
            }
        }
        $resolved
    } catch { return }
}

# A failed draft owns its copy until recovery. A crash can leave a copy before
# publication or after delivery. Age out only UUID files with neither owner.
function Remove-ChatOrphanAttachments($Root,$Context) {
    $now = [DateTime]::UtcNow
    if ($Context.NextAttachmentCleanup -gt $now) { return }
    $Context.NextAttachmentCleanup = $now.AddHours(1)
    $folder = Join-Path $Root 'outgoing-attachments'
    Assert-AgentPlainPath $folder
    if (-not [IO.Directory]::Exists($folder)) { return }
    foreach ($file in ([IO.DirectoryInfo]::new($folder)).EnumerateFiles('*.bin')) {
        $id = [IO.Path]::GetFileNameWithoutExtension($file.Name)
        if ($id -cnotmatch $chatUuid -or $file.LastWriteTimeUtc -gt $now.AddDays(-1)) { continue }
        if ([IO.File]::Exists((Join-Path $Root "outbox/$id.json")) -or
            [IO.File]::Exists((Join-Path $Root "failed/$id.json"))) { continue }
        Assert-AgentPlainPath $file.FullName
        $file.Delete()
    }
}

function Copy-ChatAttachmentPrefix([IO.Stream]$Source,[IO.Stream]$Destination,[long]$Length) {
    # Read only the initially observed extent. A rotating log may grow or
    # disappear by name while its original handle remains readable.
    $buffer = [byte[]]::new(65536)
    while ($Length -gt 0) {
        $count = $Source.Read($buffer,0,[int][Math]::Min([long]$buffer.Length,$Length))
        if ($count -eq 0) { throw 'Під час копіювання файл скоротився. Спробуйте ще раз.' }
        $Destination.Write($buffer,0,$count)
        $Length -= $count
    }
}

function New-ChatAttachmentDraft([string]$Root,[string[]]$RecipientIds,[string]$Text,[string]$SourcePath,[string]$FileName,[guid]$MessageId = [guid]::NewGuid()) {
    $body = $Text.Replace([Environment]::NewLine,[string][char]10)
    if ($body.Length -and -not (Test-ChatText $body)) { throw 'Перевірте текст повідомлення (до 512 байтів).' }
    if (-not $RecipientIds.Count -or $RecipientIds.Count -gt 13 -or
        @($RecipientIds | Select-Object -Unique).Count -ne $RecipientIds.Count) { throw 'Оберіть від 1 до 13 різних отримувачів.' }
    foreach ($recipient in $RecipientIds) {
        if ($recipient -cnotmatch '\A[0-9A-F]{8}\z') { throw 'Для файлу оберіть лише ПК.' }
    }
    if (-not $FileName) { $FileName = [IO.Path]::GetFileName($SourcePath) }
    if (-not (Test-ChatAttachmentName $FileName)) { throw 'Перейменуйте файл і спробуйте ще раз.' }
    $outbox = Join-Path $Root 'outbox'
    Assert-AgentPlainPath $outbox
    if (@([IO.Directory]::EnumerateFiles($outbox,'*.json') | Select-Object -First 32).Count -ge 32) { throw 'Outbox full' }
    $id = $MessageId.ToString()
    $staged = Join-Path $Root "outgoing-attachments/$id.bin"
    $record = Join-Path $outbox "$id.json"
    Assert-AgentPlainPath $staged
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($staged))
    # This is the file explicitly selected by the local user. Follow Windows
    # folder redirection and read through one handle, including during rotation.
    # Only the private staging and outbox paths receive writes.
    try {
        $source = [IO.File]::Open($SourcePath,'Open','Read',[IO.FileShare]'ReadWrite,Delete')
    } catch {
        $cause = $_.Exception.GetBaseException()
        switch ($cause.HResult -band 0xffff) {
            2  { throw 'Файл більше не існує. Оберіть його знову.' }
            3  { throw 'Папка файлу більше не існує. Оберіть файл знову.' }
            5  { throw 'Немає дозволу на читання файлу.' }
            32 { throw 'Інша програма блокує читання файлу.' }
            33 { throw 'Інша програма блокує читання файлу.' }
            default { throw "Не вдалося відкрити файл. $($cause.Message)" }
        }
    }
    try {
        $size = $source.Length
        $copy = [IO.File]::Open($staged,'CreateNew','ReadWrite','None')
        try {
            try {
                Copy-ChatAttachmentPrefix $source $copy $size
                $copy.Flush($true)
                $copy.Position = 0
                $hash = [Security.Cryptography.SHA256]::Create()
                try { $digest = [BitConverter]::ToString($hash.ComputeHash($copy)).Replace('-','').ToLowerInvariant() }
                finally { $hash.Dispose() }
            } finally { $copy.Dispose() }
            Write-ChatObject $record @{id=$id;recipient_ids=$RecipientIds;text=$body;attachment=@{name=$FileName;size=$size;sha256=$digest}}
        } catch {
            [IO.File]::Delete($staged)
            [IO.File]::Delete("$record.new")
            throw
        }
    } finally { $source.Dispose() }
    return $id
}

function Get-ChatBoardSound($Sound) {
    if ($null -eq $Sound) { return 'fart' }
    if ($Sound -isnot [string] -or $Sound -cnotin 'note','duet','chord','echo','meow','fart','bell','pulse','rise','mute','siren','bark','pipe','gay','pig','clap','ahh','blyat') { throw 'Invalid board sound' }
    return $Sound
}

function Get-ChatDraftDigest($Message) {
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $value = ($Message.recipient_ids -join ',') + [char]10 + $Message.text
        if ($Message.recipient_ids -ccontains 'board') {
            $sound = Get-ChatBoardSound $Message.board_sound
            # Keep pre-sound journals valid for the original default.
            if ($sound -cne 'fart') { $value = 'board-sound' + [char]0 + $sound + [char]0 + $value }
        }
        if ($Message.sources) {
            $parts = @(foreach ($source in $Message.sources) {
                @($source.Path,$source.Name,$source.Kind,[string]$source.size,[string]$source.mtime) -join [char]0
            })
            $value = "sources2" + [char]0 + $value + [char]0 + ($parts -join [char]0)
        }
        if ($null -ne $Message.attachment) {
            $a = $Message.attachment
            $value = "file1" + [char]0 + $value + [char]0 + $a.name + [char]0 + $a.size + [char]0 + $a.sha256
        }
        [BitConverter]::ToString($hash.ComputeHash($chatUtf8.GetBytes($value)))
    } finally { $hash.Dispose() }
}

function New-ChatDelivery($Context,$Message,$Legacy) {
    $unique = @{}
    $targets = @(foreach ($id in $Message.recipient_ids) {
        if ($id -isnot [string] -or $id -cnotmatch '\A([0-9A-F]{8}|board)\z' -or $id -ceq $Context.Client -or $unique.ContainsKey($id)) {
            throw 'Invalid recipient'
        }
        $unique[$id] = $true
        $pin = if ($id -cne 'board' -and $Context.Bindings.ContainsKey($id)) { $Context.Bindings[$id].fingerprint }
        $device = if ($id -ceq 'board') { $Context.Endpoint.Device }
        $state = if ($Legacy) { 'uncertain' } elseif ($id -cne 'board' -and -not $pin) { 'failed' } else { 'pending' }
        $name = if ($id -ceq 'board') { 'Табло' } elseif ($pin) { $Context.Bindings[$id].name }
        $target = [pscustomobject]@{id=$id;name=$name;state=$state;started=0L;retry=0L;pin=$pin;device=$device;boot=$null}
        if ($id -ceq 'board') { $target | Add-Member NoteProperty board_sound (Get-ChatBoardSound $Message.board_sound) }
        $target
    })
    $record = [pscustomobject]@{id=$Message.id;digest=(Get-ChatDraftDigest $Message);queued=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        targets=$targets;text=$Message.text;attachment_name=$Message.attachment.name;attachment_size=$Message.attachment.size}
    if ($Message.sources) {
        # Sender-local references survive outbox retirement. Network sends use the transfer manifest.
        $record | Add-Member NoteProperty local_sources @($Message.sources)
        $record | Add-Member NoteProperty items @(foreach ($s in $Message.sources) {
            @{name=$s.Name;size=$(if ($s.Kind -ceq 'file') {$s.size});kind=$(if ($s.Kind -eq 'folder') {'directory'} else {'file'})}
        })
        foreach ($t in $targets) {
            $t | Add-Member NoteProperty file_phase 'waiting'
            $t | Add-Member NoteProperty file_total ([long](($Message.sources | Measure-Object size -Sum).Sum))
        }
    }
    $record
}

function Get-ChatBoardSetting($Root,$Name,[int]$Minimum,[int]$Maximum,[int]$Default) {
    $path = Join-Path $Root $Name
    try {
        Assert-AgentPlainPath $path
        $file = [IO.FileInfo]::new($path)
        if ($file.Exists -and $file.Length -le 32) {
            $value = [IO.File]::ReadAllText($path).Trim()
            if ($value -cmatch '\A[0-9]{1,3}\z' -and [int]$value -ge $Minimum -and [int]$value -le $Maximum) { return [int]$value }
        }
    } catch { Write-Verbose "Board setting $Name unavailable: $_" }
    return $Default
}

function Get-ChatBoardChimeVolume($Root) {
    Get-ChatBoardSetting $Root 'board-chime-volume.txt' 0 400 200
}

function Send-ChatTarget($Root,$Context,$Message,$Record,$Target,$Journal,$Now,$Queued=$Record.queued,[switch]$BoardNotice) {
    if ($Target.state -cne 'pending' -or ($Context.Stop -and $Context.Stop.WaitOne(0))) { return }
    if ($Target.started -and ($Now -lt $Target.started -or $Now - $Target.started -ge 590)) {
        $Target.state = 'uncertain'
    } elseif (-not $Target.started -and ($Now -lt $Queued -or $Now - [Math]::Max([long]$Queued,[long]$Target.requeued) -ge 86400)) {
        $Target.state = 'failed'
    } elseif ($Now -lt $Target.retry) { return }
    else {
        $board = $Target.id -ceq 'board'
        if (-not $board -and $Context.Bindings[$Target.id].fingerprint -cne $Target.pin) {
            $Target.state = if ($Target.started) { 'uncertain' } else { 'failed' }
        } else {
            try {
                if ($board) {
                    if (!$Target.started -and $null -eq $Target.chime_volume) {
                        $Target | Add-Member NoteProperty chime_volume (Get-ChatBoardChimeVolume $Root)
                    }
                    if ($null -eq $Target.text_speed) {
                        # Older uncertain sends used the plain board recipient.
                        $speed = if ($Target.started) { 100 } else { Get-ChatBoardSetting $Root 'board-text-speed.txt' 50 400 100 }
                        $Target | Add-Member NoteProperty text_speed $speed
                    }
                    Get-ChatBoardBoot $Root $Context $Target
                    if ($Target.boot -and $Target.boot -cne $Context.Boot) { $Target.state = 'uncertain' }
                    else {
                        $Target.boot = $Context.Boot
                        $Target.device = $Context.Device
                        $boardTo = 'board'
                        if ($Target.started -and $Target.board_to) {
                            $boardTo = $Target.board_to
                        } elseif ($Target.text_speed -ne 100) {
                            if ($Context.BoardSpeedDevice -cne $Target.device -or $Context.BoardSpeedBoot -cne $Target.boot) {
                                $null = Get-ChatSignedBoardRoster $Context
                            }
                            if ($Context.BoardSpeedSupported) { $boardTo = "board@$($Target.text_speed)" }
                        }
                    }
                } elseif (-not $Context.Peer -or -not $Context.Online.ContainsKey($Target.id)) { return }
            } catch {
                $Target.retry = $Now + 10
                Write-ChatObject $Journal $Record
                return
            }
            if ($Target.state -ceq 'pending') {
                if ($board) { $Target | Add-Member NoteProperty board_to $boardTo -Force }
                if (-not $Target.started) { $Target.started = $Now }
                $Target.retry = $Now + 10
                $Target.PSObject.Properties.Remove('text_error')
                # Persist the exact UUID, board boot or peer pin before the first uncertain network write.
                Write-ChatObject $Journal $Record
                try {
                    if ($board) {
                        $reply = Invoke-ChatRest $Context send $Message.id $boardTo $Message.text
                        if ($reply.ok -isnot [bool] -or -not $reply.ok) { throw 'Invalid board receipt' }
                        $Target | Add-Member NoteProperty acknowledged ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) -Force
                    } else {
                        if ($null -ne $Message.attachment) {
                            $a = $Message.attachment
                            $Target.PSObject.Properties.Remove('file_error')
                            $Target | Add-Member NoteProperty file_total ([long]$a.size) -Force
                            $progress = {
                                param([string]$phase,[long]$bytes)
                                $Target | Add-Member NoteProperty file_phase $phase -Force
                                $Target | Add-Member NoteProperty file_bytes $bytes -Force
                                # A transient progress write must not abort a network transfer.
                                # Commit the receipt together with the delivered state below.
                                if ($phase -cne 'receipt') { try { Write-ChatObject $Journal $Record } catch {} }
                            }
                            $receipt = Send-ChatPeerAttachment $Context.Peer $Target.id $Message.id $Message.AttachmentPath $a.name $a.size $a.sha256 $Message.text $progress
                        } elseif ($BoardNotice) {
                            # Query the selected certificate over TLS at dispatch. Discovery
                            # hints and previously cached release numbers cannot authorize a nudge.
                            $release = $Context.Peer.AuthenticatedRelease($Target.id,$Target.pin)
                            if ($release -isnot [string] -or $release -cnotmatch '\A[0-9]{14}\z') { return }
                            $clock = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
                            if ([string]::CompareOrdinal($release,'20261208161501') -lt 0 -or
                                $clock -lt $Queued -or $clock - $Queued -ge 60) {
                                $Target.state = 'failed'
                                Write-ChatObject $Journal $Record
                                return
                            }
                            $receipt = $Context.Peer.SendBoardNotice($Target.id,$Target.pin,$Message.id,$Message.text)
                        } else {
                            $receipt = Send-ChatPeerMessage $Context.Peer $Target.id $Message.id $Message.text
                        }
                        if ($receipt -isnot [string] -or $receipt -cne $Message.id) { throw 'Invalid peer receipt' }
                    }
                    $Target.state = 'delivered'
                    $Target.PSObject.Properties.Remove('file_error')
                } catch {
                    if ($null -ne $Message.attachment) {
                        $why = 'no-receipt'
                        for ($ex = $_.Exception; $ex; $ex = $ex.InnerException) {
                            if ($ex.Data['ChatFileReason']) { $why = [string]$ex.Data['ChatFileReason']; break }
                            if ($ex -is [System.Security.Authentication.AuthenticationException]) { $why = 'tls-rejected' }
                            if ($ex -is [Net.Sockets.SocketException]) { $why = 'connect-failed' }
                        }
                        if ($why -ceq 'peer-update-required') { $Target.state = 'failed' }
                        $Target | Add-Member -NotePropertyName file_error -NotePropertyValue $why -Force
                        Write-ChatObject $Journal $Record
                    } elseif (-not $board) {
                        $Target | Add-Member NoteProperty text_error 'no-receipt' -Force
                        Write-ChatObject $Journal $Record
                    }
                    return
                }
            }
        }
    }
    Write-ChatObject $Journal $Record
    if ($Target.id -ceq 'board' -and $Target.state -ceq 'delivered' -and $null -ne $Context.ChimeQueue -and
        $Target.chime_volume -gt 0 -and $Target.board_sound -cne 'mute' -and !$Target.chime_deadline_ms) {
        if (!$Context.ContainsKey('PendingDisplayChimes')) { $Context.PendingDisplayChimes = @{} }
        $Context.PendingDisplayChimes[$Message.id] = @{
            Device=$Target.device; Boot=$Target.boot; Volume=$Target.chime_volume; SoundId=(Get-ChatBoardSound $Target.board_sound)
            LastAbsentMs=([long]$Target.started * 1000); ExpiresMs=(([long]$Target.started + 600) * 1000)
        }
    }
}

function Get-ChatBoardNoticeText {
    [string][char]0x2063 + '⟦b⟧' + [char]0x2063 + 'Зверніть увагу на табло'
}

function Test-ChatBoardNotice($message) {
    !$message.attachment -and !$message.attachments -and
        [string]::Equals($message.text,(Get-ChatBoardNoticeText),[StringComparison]::Ordinal)
}

function Send-ChatBoardDraft($Root,$Context,$Message,$Record) {
    if ($Message.sources -or $null -ne $Message.attachment -or $Record.digest -cne (Get-ChatDraftDigest $Message)) { return }
    $board = $Record.targets | Where-Object id -ceq 'board'
    if ($board.state -cne 'pending') { return }
    $path = Join-Path $Root "board-attempts/$($Message.id).json"
    if ([IO.File]::Exists($path)) {
        $progress = Read-ChatObject $path
        if ($progress.id -cne $Record.id -or $progress.digest -cne $Record.digest) { return }
        if ($progress.targets[0].state -cne 'delivered' -and [long]$progress.targets[0].generation -lt [long]$board.generation) {
            if ($progress.targets[0].device) { $board.device = $progress.targets[0].device }
            if ($null -ne $progress.targets[0].text_speed -or $progress.targets[0].started) {
                $speed = if ($null -ne $progress.targets[0].text_speed) { $progress.targets[0].text_speed } else { 100 }
                $board | Add-Member NoteProperty text_speed $speed -Force
            }
            if ($null -ne $progress.targets[0].chime_volume) {
                $board | Add-Member NoteProperty chime_volume $progress.targets[0].chime_volume -Force
            }
            if ($progress.targets[0].started -or $progress.targets[0].chime_deadline_ms) {
                # A manual retry keeps the original UUID, including across process restarts.
                $board | Add-Member NoteProperty chime_deadline_ms ([Math]::Max(1L,[long]$progress.targets[0].chime_deadline_ms)) -Force
            }
            $board.boot = $null
            $progress.targets = @($board)
        }
    } else {
        $progress = [pscustomobject]@{id=$Record.id;digest=$Record.digest;queued=$Record.queued;targets=@($board)}
    }
    Send-ChatTarget $Root $Context $Message $progress $progress.targets[0] $path ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
}

function Update-ChatPeerChime($Peer,$WorkerContext) {
    if (-not $Peer) { return }
    if (-not $script:chatChimeState -or $script:chatChimeState.Peer -ne $Peer) {
        $script:chatChimeState = @{Peer=$Peer; Root=$Peer.MailboxRoot}
    }
    $Context = $script:chatChimeState
    if ($Context.ChimeTask) {
        if (-not $Context.ChimeTask.IsCompleted) { return }
        $played = $false
        try {
            $null = $Context.ChimeTask.GetAwaiter().GetResult()
            $played = $true
        } catch { Write-ChatDiagnosticLog $WorkerContext "board chime playback failed: $($_.Exception.Message)" }
        $Context.ChimeTask = $null
        $claim = $Context.ChimeClaim
        $null = $Peer.CompleteChime($claim[0],$claim[1],$claim[2],$played)
        if ($played) { Write-ChatDiagnosticLog $WorkerContext 'board chime receiver: played' }
    }
    if (-not $Context.ChimeProbe -or $Context.ChimeProbe.Elapsed.TotalSeconds -ge 5) {
        $Context.ChimeProbe = [Diagnostics.Stopwatch]::StartNew()
        $Peer.PruneChimeRecords()
        try {
            $speaker = Get-HarmanKardonSpeaker | Select-Object -First 1
            if ($Context.ChimeEndpoint -cne $speaker.EndpointId -or -not $Context.ContainsKey('ChimeEndpoint')) {
                $notice = if ($speaker) { "speaker selected: $($speaker.Name)" } else { 'no matching active Harman Kardon output' }
                Write-ChatDiagnosticLog $WorkerContext $notice
            }
            $Context.ChimeEndpoint = $speaker.EndpointId
            $Context.ChimeAudioActive = [bool]$speaker.Active
            $Context.LastSpeakerSeen = if ($Context.ChimeEndpoint) { [Diagnostics.Stopwatch]::StartNew() }
            if ($Context.ProbeFailure) { Write-ChatDiagnosticLog $WorkerContext 'speaker check recovered' }
            $Context.ProbeFailure = $false
        } catch {
            if (-not $Context.ProbeFailure) { Write-ChatDiagnosticLog $WorkerContext 'speaker discovery failed' }
            $Context.ProbeFailure = $true
        }
    }
    # Allow three normal probe intervals from the last confirmed endpoint.
    if ($Context.ProbeFailure -and $Context.LastSpeakerSeen -and $Context.LastSpeakerSeen.Elapsed.TotalSeconds -ge 15) {
        $Context.ChimeEndpoint = $null
        $Context.ChimeAudioActive = $false
        $Context.LastSpeakerSeen = $null
    }
    Set-ChatPeerChimeEligible $Context.Peer ([bool]$Context.ChimeEndpoint) ([bool]$Context.ChimeAudioActive)
    $pending = Join-Path $Context.Root 'chime-pending'
    if (-not [IO.Directory]::Exists($pending)) { return }
    Assert-AgentPlainPath $pending
    $claimed = Join-Path $Context.Root 'chime-claimed'
    Assert-AgentPlainPath $claimed
    foreach ($path in [IO.Directory]::EnumerateFiles($pending,'*.json')) {
        $name = [IO.Path]::GetFileName($path)
        $claim = [IO.Path]::GetFileNameWithoutExtension($name) -csplit '-',3
        if ($claim.Count -ne 3 -or $claim[0] -cnotmatch '\A[0-9A-F]{6}\z' -or
            $claim[1] -cnotmatch '\A[0-9A-F]{8}\z' -or $claim[2] -cnotmatch $chatUuid) { continue }
        Assert-AgentPlainPath $path
        $age = [datetime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($path)
        # QueueChime creates both directories. Claim before playback so a crash
        # or duplicate network request cannot produce a second sound.
        $claimedPath = Join-Path $claimed $name
        [IO.File]::Move($path,$claimedPath)
        if ($age.TotalSeconds -lt 0 -or $age.TotalSeconds -gt 2 -or -not $Context.ChimeEndpoint) {
            $null = $Peer.CompleteChime($claim[0],$claim[1],$claim[2],$false)
            continue
        }
        try {
            $record = Read-ChatObject $claimedPath
            $volume = 200
            if ($null -ne $record.PSObject.Properties['volume']) {
                if ([string]$record.volume -cnotmatch '\A[0-9]{1,3}\z' -or [int]$record.volume -gt 400) { throw 'Invalid claimed chime volume' }
                $volume = [int]$record.volume
            }
            $soundId = Get-ChatBoardSound $record.sound
            if ($soundId -ceq 'mute') {
                $null = $Peer.CompleteChime($claim[0],$claim[1],$claim[2],$false)
                continue
            }
            $Context.ChimeClaim = $claim
            $Context.ChimeTask = Start-SpeakerPlayback -EndpointId $Context.ChimeEndpoint -GainPercent $volume -TimeoutSeconds 15 -SoundId $soundId
        } catch {
            $null = $Peer.CompleteChime($claim[0],$claim[1],$claim[2],$false)
            throw
        }
        break
    }
}

# One signed roster request covers every queued sound. Receipts are emitted by
# the renderer on the first visible frame and remain in the firmware for 12 s.
function Update-ChatDisplayedChimes($Context) {
    $pending = $Context.PendingDisplayChimes
    if (!$pending -or !$pending.Count) { return }
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    foreach ($id in @($pending.Keys)) {
        $event = $pending[$id]
        if ($since -ge $event.ExpiresMs -or $event.Device -cne $Context.Device -or $event.Boot -cne $Context.Boot) {
            $pending.Remove($id)
        }
    }
    if (!$pending.Count) { return }
    try { $roster = Get-ChatSignedBoardRoster $Context } catch { return }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    foreach ($id in @($pending.Keys)) {
        $event = $pending[$id]
        if ($null -eq $roster.displayed_ids) { $pending.Remove($id); continue }
        if ($roster.displayed_ids -cnotcontains $id) { $event.LastAbsentMs = $since; continue }
        $pending.Remove($id)
        # A receipt first seen after a long poll gap could belong to a finished scroll.
        $deadline = [Math]::Min([long]($now + 3000),[long]($event.LastAbsentMs + 4000))
        if ($now -ge $deadline) {
            Write-ChatDiagnosticLog $Context 'board chime skipped: stale display receipt'
            continue
        }
        $Context.ChimeQueue.Enqueue(@{Device=$event.Device; Id=$id; Volume=$event.Volume; SoundId=$event.SoundId
            Deadline=$deadline; Done=[Threading.Tasks.TaskCompletionSource[bool]]::new()})
    }
}

function Update-ChatBoardChimeRequests($Context) {
    $event = $null
    $count = $Context.ChimeQueue.Count
    for ($i=0; $i -lt $count -and $Context.ChimeQueue.TryDequeue([ref]$event); $i++) {
        if ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $event.Deadline) { continue }
        if (-not $Context.Peer) {
            $Context.ChimeQueue.Enqueue($event)
            continue
        }
        try {
            if (-not $event.Owner) {
                $event.Owner = Send-ChatDisplayedBoardChime $Context.Peer $event.Device $event.Id $event.Volume $event.SoundId $event.Deadline
                if (-not $event.Owner) {
                    [void]$event.Done.TrySetResult($false)
                    Write-ChatDiagnosticLog $Context 'board chime sender: no speaker'
                    continue
                }
                $event.Deadline = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + 16000
                Write-ChatDiagnosticLog $Context "board chime sender: owner $($event.Owner)"
            }
            $status = $Context.Peer.BoardChimeStatus($event.Device,$event.Id)
            if ($status -cin @('PLAYED','FAILED')) {
                [void]$event.Done.TrySetResult($status -ceq 'PLAYED')
                Write-ChatDiagnosticLog $Context "board chime sender: $status on $($event.Owner)"
            } else { $Context.ChimeQueue.Enqueue($event) }
        } catch {
            # An ambiguous election or status read must never trigger another election.
            if ($event.Owner) { $Context.ChimeQueue.Enqueue($event) }
            Write-ChatDiagnosticLog $Context "board chime unavailable: $($_.Exception.Message)"
        }
    }
}

function Invoke-ChatBoardCycle($Root,$EndpointPath,$Context) {
    foreach ($file in [IO.Directory]::EnumerateFiles((Join-Path $Root 'outbox'),'*.json')) {
        if ($Context.Stop.WaitOne(0)) { return }
        try {
            $msg = Read-ChatObject $file
            if ($msg.id -cnotmatch $chatUuid -or $msg.id -cne [IO.Path]::GetFileNameWithoutExtension($file) -or
                $msg.recipient_ids -cnotcontains 'board') { continue }
            $record = Read-ChatObject (Join-Path $Root "deliveries/$($msg.id).json") 2MB
            $Context.Endpoint = $null
            try { $Context.Endpoint = Get-ChatEndpoint $EndpointPath } catch {}
            Send-ChatBoardDraft $Root $Context $msg $record
        } catch { continue }
    }
}

function Test-ChatRetryState($Target) {
    # A retry reuses the exact manifest and UUID. Never rebuild a changed
    # tree under that identity, or offer a retry that cannot succeed.
    if ($Target.requires_reselection -or $Target.file_phase -ceq 'paused') { return $false }
    $Target.state -cin @('failed','uncertain','cancelled') -or ($Target.state -ceq 'pending' -and ($Target.file_error -or $Target.text_error))
}

function Request-ChatRecipientRetry($Root,[string]$Id,[string]$RecipientId) {
    if ($Id -cnotmatch $chatUuid -or $RecipientId -cnotmatch '\A([0-9A-F]{8}|board)\z') { throw 'Invalid retry identity' }
    $record = Read-ChatObject (Join-Path $Root "deliveries/$Id.json") 2MB
    $targets = @($record.targets | Where-Object id -ceq $RecipientId)
    if ($record.id -cne $Id -or !$record.digest -or $targets.Count -ne 1 -or !(Test-ChatRetryState $targets[0])) {
        throw 'Доставка вже обробляється або завершена.'
    }
    $target = $targets[0]
    $source = Join-Path $Root "outbox/$Id.json"
    if (![IO.File]::Exists($source)) { $source = Join-Path $Root "failed/$Id.json" }
    $message = Read-ChatObject $source 2MB
    if ($message.id -cne $Id -or $record.digest -cne (Get-ChatDraftDigest $message) -or
        ($record.targets.id -join ',') -cne ($message.recipient_ids -join ',')) { throw 'Пошкоджено запис доставки.' }
    $request = Join-Path $Root "attempts/$Id.$RecipientId.$([long]$target.generation).retry"
    Assert-AgentPlainPath $request
    try { [IO.File]::Open($request,'CreateNew','Write','Read').Dispose() }
    catch [IO.IOException] { if (-not [IO.File]::Exists($request)) { throw } }
}

function Receive-ChatRetryRequests($Root,$Context,$Now) {
    foreach ($request in [IO.Directory]::EnumerateFiles((Join-Path $Root attempts),'*.retry')) {
        $parts = [IO.Path]::GetFileName($request).Split('.')
        $id,$recipient,$generation = $parts[0..2]
        if ($parts.Count -ne 4 -or $id -cnotmatch $chatUuid -or $recipient -cnotmatch '\A([0-9A-F]{8}|board)\z' -or
            $generation -notmatch '^\d{1,10}$') { continue }
        $journal = Join-Path $Root "deliveries/$id.json"
        $failed = Join-Path $Root "failed/$id.json"
        $outbox = Join-Path $Root "outbox/$id.json"
        if (-not [IO.File]::Exists($journal)) { [IO.File]::Delete($request); continue }
        try { $record = Read-ChatObject $journal 2MB } catch { continue }
        $target = $record.targets | Where-Object id -ceq $recipient
        if ($record.id -ceq $id -and (Test-ChatRetryState $target) -and [long]$target.generation -eq [long]$generation) {
            $source = if ([IO.File]::Exists($outbox)) { $outbox } else { $failed }
            if ([IO.File]::Exists($source)) {
                try { $msg = Read-ChatObject $source 2MB } catch { continue }
                if ($record.digest -ceq (Get-ChatDraftDigest $msg) -and $msg.id -ceq $id -and
                    ($record.targets.id -join ',') -ceq ($msg.recipient_ids -join ',')) {
                    # Do not let a queued retry supersede a later pause/cancel
                    # by advancing the generation of a pending transfer.
                    if ($msg.sources -and $target.state -ceq 'pending' -and
                        ([IO.File]::Exists((Join-Path $Root "airdrop-pause-$id-$recipient")) -or
                         [IO.File]::Exists((Join-Path $Root "attempts/$id.$recipient.$generation.cancel")))) {
                        [IO.File]::Delete($request)
                        continue
                    }
                    # Move first. The request survives a restart until the journal commits.
                    if ($source -eq $failed) { [IO.File]::Move($failed,$outbox) }
                    if (-not $target.pin -and -not $target.started -and $recipient -cne 'board') {
                        $target.pin = $Context.Bindings[$recipient].fingerprint
                    }
                    $target | Add-Member NoteProperty generation ([long]$generation + 1) -Force
                    $target | Add-Member NoteProperty requeued $Now -Force
                    $target.started = 0L
                    $target.retry = 0L
                    $target.state = 'pending'
                    foreach ($field in 'text_error','file_error','file_phase','file_bytes','bytes_per_second','file_retries','integrity_retried') { $target.PSObject.Properties.Remove($field) }
                    if ($msg.sources) { $target | Add-Member NoteProperty file_phase 'waiting' -Force }
                    Write-ChatObject $journal $record
                }
            }
        }
        [IO.File]::Delete($request)
    }
}

function Get-ChatDesktopDirectory {
    [Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory,[Environment+SpecialFolderOption]::DoNotVerify)
}

function Resolve-ChatSelectedPath([string]$Path) {
    # Keep ordinary selections cheap. Only the sender's explicit choice may
    # translate the configured Desktop, never a child found while enumerating.
    try { Assert-AgentPlainPath $Path; return $Path }
    catch { if ($_.Exception.GetBaseException().Message -cne 'Reparse path rejected') { throw } }
    Initialize-ChatPeerWire
    try {
        $physical = [CodexLan.PeerWireV1]::ResolveDesktopSource($Path,(Get-ChatDesktopDirectory))
        [CodexLan.PeerWireV1]::CheckSourcePath($physical)
        return $physical
    } catch {
        if ($_.Exception.GetBaseException().Message -ceq 'cloud-offline') {
            throw 'Спершу завантажте файл на цей ПК у OneDrive.'
        }
        throw 'Виберіть оригінал без посилань або скопіюйте його в локальну папку.'
    }
}

function New-ChatSourceReferences($Root,$Selection) {
    $used = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $reserved = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Selection) {
        if (!(Test-ChatTransferName $item.Name)) { throw 'Перейменуйте вкладення. Використайте звичайну назву до 120 символів.' }
        [void]$reserved.Add($item.Name)
    }
    $mailbox = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    foreach ($item in $Selection) {
        $path = $item.Path
        if ($path -isnot [string] -or $path -notmatch '^(?:[A-Za-z]:\\|\\\\[^?.\\][^\\]*\\)' -or
            [IO.Path]::GetFullPath($path) -cne $path -or $path.Substring(2).Contains(':') -or
            $path -match '(?:^|\\)[^\\]*[. ](?:\\|$)' -or
            !$paths.Add($path) -or
            $item.Kind -cnotin 'file','folder' -or
            $mailbox.StartsWith(($path.TrimEnd('\')+'\'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Перевірте шлях до вкладення. Не додавайте той самий файл двічі або папку з даними чату.' }
        if ($path.StartsWith($mailbox,[StringComparison]::OrdinalIgnoreCase)) {
            Initialize-ChatPeerWire
            try {
                if ($item.Kind -ceq 'file' -and $path.EndsWith('.gif',[StringComparison]::Ordinal) -and
                    [IO.Path]::GetDirectoryName($path) -ieq (Join-Path $Root 'clipboard-images') -and
                    ![IO.Path]::GetFileName($path).StartsWith('GIF-',[StringComparison]::Ordinal)) {
                    $path = [CodexLan.PeerWireV1]::PinPickerGif($Root,$path)
                }
                [CodexLan.PeerWireV1]::CheckClipboardSource($Root,$path,($item.Kind -ceq 'folder'))
            } catch { throw 'Не вдалося перевірити копію зображення. Додайте оригінал ще раз.' }
        }
        # Reserve explicit names before allocating aliases so selecting an actual
        # "report (2).txt" never changes its name according to selection order.
        $name = $item.Name
        if (!$used.Add($name)) {
            $extension = if ($item.Kind -ceq 'file' -and $name.LastIndexOf('.') -gt 0) { [IO.Path]::GetExtension($name) } else { '' }
            $stem = $name.Substring(0,$name.Length-$extension.Length)
            for ($number=2; ; $number++) {
                $suffix = " ($number)"
                $room = 120 - $extension.Length - $suffix.Length
                if ($room -lt 1) { throw 'Скоротіть розширення файлів з однаковою назвою.' }
                $cut = [Math]::Min($room,$stem.Length)
                if ([char]::IsHighSurrogate($stem[$cut-1])) { $cut-- }
                $name = $stem.Substring(0,$cut) + $suffix + $extension
                if (!$reserved.Contains($name) -and $used.Add($name)) { break }
            }
        }
        if ($path.StartsWith($mailbox,[StringComparison]::OrdinalIgnoreCase)) {
            Assert-AgentPlainPath $path
        } else {
            $physical = Resolve-ChatSelectedPath $path
            if ($path -ine $physical) {
                if ($physical.StartsWith($mailbox,[StringComparison]::OrdinalIgnoreCase) -or
                    $mailbox.StartsWith(($physical.TrimEnd('\')+'\'),[StringComparison]::OrdinalIgnoreCase) -or
                    !$paths.Add($physical)) { throw 'Не можна додати дані чату або те саме вкладення двічі.' }
                $path = $physical
            }
        }
        $info = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if ([bool]$info.PSIsContainer -ne ($item.Kind -ceq 'folder')) { throw 'Attachment source changed' }
        [ordered]@{Path=$info.FullName;Name=$name;Kind=$item.Kind;size=$(if ($info.PSIsContainer) {0L} else {$info.Length})
            mtime=$info.LastWriteTimeUtc.Ticks}
    }
}

# Run once per selection in a background runspace. Persist metadata only so a
# restart or retry always sends the same tree, including its empty directories.
function Write-ChatSourceManifest($Root,$Message,$Digest) {
    Initialize-ChatPeerWire
    $mailbox = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    $stack = [Collections.Generic.Stack[object]]::new()
    $entries = [Collections.Generic.List[object]]::new()
    $names = @{}
    $rootBytes = @{}
    # One manifest serves every recipient. The wire negotiates legacy limits.
    $maxEntries = 32768
    if ($Message.sources.Count -gt $maxEntries) { throw 'Attachment contains too many entries' }
    foreach ($s in $Message.sources) {
        $stack.Push(@{path=$s.Path;name=$s.Name;root=$s})
    }
    [long]$total = 0
    while ($stack.Count) {
        $entry = $stack.Pop()
        if ($entry.path.StartsWith($mailbox,[StringComparison]::OrdinalIgnoreCase)) {
            Assert-AgentPlainPath $entry.path
        } else {
            [CodexLan.PeerWireV1]::CheckSourcePath($entry.path)
        }
        $info = Get-Item -LiteralPath $entry.path -Force -ErrorAction Stop
        $dir = [bool]$info.PSIsContainer
        $size = if ($dir) {0L} else {$info.Length}
        if ($entry.root -and ($entry.root.mtime -ne $info.LastWriteTimeUtc.Ticks -or $entry.root.size -ne $size -or
            ($entry.root.Kind -ceq 'folder') -ne $dir)) { throw 'Attachment source changed' }
        if ($entry.name.Length -gt 1024 -or $entry.name.Split('/').Count -gt 32 -or
            !(Test-ChatTransferName ([IO.Path]::GetFileName($entry.name))) -or $names.ContainsKey($entry.name)) {
            throw 'Invalid or duplicate attachment name'
        }
        $names[$entry.name] = $true
        $entries.Add([ordered]@{path=$info.FullName;name=$entry.name;directory=$dir;size=$size;mtime=$info.LastWriteTimeUtc.Ticks})
        $rootBytes[$entry.name.Split('/')[0]] += [long]$size
        $total += $size
        if ($dir) {
            foreach ($child in $info.EnumerateFileSystemInfos()) {
                $stack.Push(@{path=$child.FullName;name=($entry.name+'/'+$child.Name)})
                if ($entries.Count + $stack.Count -gt $maxEntries) { throw 'Attachment contains too many entries' }
            }
        }
    }
    $json = ConvertTo-Json -InputObject $entries.ToArray() -Depth 4 -Compress
    if ($chatUtf8.GetByteCount($json) -gt 16MB) { throw 'Attachment manifest too large' }
    $result = [ordered]@{digest=$Digest;total=$total;root_sizes=@(foreach ($s in $Message.sources) { $rootBytes[$s.Name] });manifest=$json}
    $path = Join-Path $Root "attempts/$($Message.id).manifest"
    $bytes = $chatUtf8.GetBytes((ConvertTo-Json $result -Compress))
    if ($bytes.Length -gt 32MB) { throw 'Attachment manifest too large' }
    Write-AgentDurable $path $bytes
}

function Request-ChatRecipientCancel($Root,[string]$Id,[string]$RecipientId) {
    if ($Id -cnotmatch $chatUuid -or $RecipientId -cnotmatch '\A[0-9A-F]{8}\z') { throw 'Invalid cancellation' }
    $record = Read-ChatObject (Join-Path $Root "deliveries/$Id.json") 2MB
    $t = $record.targets | Where-Object id -ceq $RecipientId
    if ($record.id -cne $Id -or !$record.items -or $t.state -cne 'pending') { throw 'Transfer already finished' }
    $marker = Join-Path $Root "attempts/$Id.$RecipientId.$([long]$t.generation).cancel"
    Assert-AgentPlainPath $marker
    try { [IO.File]::Open($marker,'CreateNew','Write','Read').Dispose() }
    catch [IO.IOException] { if (![IO.File]::Exists($marker)) { throw } }
}

function Update-ChatFileProgress($Root,$Context) {
    $Context.TransferProgress = @{}
    $incoming = @(if ($Context.Peer -and $Context.Peer.PSObject.Methods['File2Progress']) {
        foreach ($p in $Context.Peer.File2Progress()) {
            if ($p.direction -in 'incoming','receiving','receive','in') {
                @{id=$p.id;sender_id=$p.sender_id;sender_name=$(if ($Context.Bindings[$p.sender_id].name) {$Context.Bindings[$p.sender_id].name} else {$p.sender_id})
                    phase=$p.phase;file_bytes=[long]$p.completed;file_total=[long]$p.total;bytes_per_second=[double]$p.bytes_per_second
                    anonymous=[bool]$p.anonymous;file_name=[string]$p.filename}
            } else { $Context.TransferProgress["$($p.id).$($p.recipient_id)"] = $p }
        }
    })
    $path = Join-Path $Root 'incoming-progress.json'
    if ($incoming.Count) { Write-ChatObject $path @{transfers=$incoming} }
    elseif ([IO.File]::Exists($path)) { Assert-AgentPlainPath $path; [IO.File]::Delete($path) }
}

function Update-ChatReferenceDelivery($Root,$Context,$Message,$Record,$Journal,$Now) {
    if (!$Context.ContainsKey('TransferJobs')) { $Context.TransferJobs = @{} }
    if (!$Context.ContainsKey('ManifestJobs')) { $Context.ManifestJobs = @{} }
    $id = $Message.id
    $manifestPath = Join-Path $Root "attempts/$id.manifest"
    $manifest = $null
    $prepError = $null
    $sendLimit = if ($Context.Peer.File2SendLimit -gt 0) { [int]$Context.Peer.File2SendLimit } else { 4 }
    $prep = $Context.ManifestJobs[$id]
    if ($prep -and $prep.Task.IsCompleted) {
        try { $null = $prep.Shell.EndInvoke($prep.Task) }
        catch {
            $prepError = switch ($_.Exception.GetBaseException().Message) {
                'Attachment source changed' { 'source-changed' }
                'Invalid or duplicate attachment name' { 'invalid-name' }
                'Attachment contains too many entries' { 'too-many-files' }
                'Attachment manifest too large' { 'manifest-too-large' }
                'Reparse path rejected' { 'unsafe-path' }
                'unsafe-path' { 'unsafe-path' }
                'cloud-offline' { 'cloud-offline' }
                default { 'local-source-io' }
            }
        }
        finally { $prep.Shell.Dispose(); $Context.ManifestJobs.Remove($id) }
    }
    $changed = $false
    foreach ($t in $Record.targets) {
        if ($t.state -cne 'pending') { continue }
        $key = "$id.$($t.id)"
        $task = $Context.TransferJobs[$key]
        $marker = Join-Path $Root "attempts/$key.$([long]$t.generation).cancel"
        $cancel = [IO.File]::Exists($marker)
        $pause = [IO.File]::Exists([IO.Path]::Combine($Root,"airdrop-pause-$id-$($t.id)"))
        # A resume may arrive before cancellation completes. Keep the slot
        # until the original task settles and always honor a valid late ACK.
        $draining = $task -and $t.file_phase -ceq 'paused'
        $binding = $Context.Bindings[$t.id]
        $defer = !$binding -and $t.pin -and $Context.TrustReadErrors -and $Context.TrustReadErrors.ContainsKey($t.id)
        $revoked = !$t.pin -or !$binding -or $binding.fingerprint -cne $t.pin
        $before = ConvertTo-Json $t -Compress
        # Cancellation can finish after the next successful trust scan. Only
        # associate that pause with this task, never a new one after restart.
        $trustPaused = $task -and $t.trust_paused
        if (!$task) { $t.PSObject.Properties.Remove('trust_paused') }
        try {
            if ($task) {
                if ($p = $Context.TransferProgress[$key]) {
                    $t.file_phase = $p.phase
                    $t.file_total = [Math]::Max([long]$t.file_total,[long]$p.total)
                    $t | Add-Member NoteProperty file_bytes ([long]$p.completed) -Force
                    $t | Add-Member NoteProperty bytes_per_second ([double]$p.bytes_per_second) -Force
                }
                if (($cancel -or $revoked -or ($pause -and !$draining)) -and !$task.IsCompleted) {
                    if ($defer) {
                        $trustPaused = $true
                        $t | Add-Member NoteProperty trust_paused $true -Force
                    }
                    $Context.Peer.CancelFile2($id,$t.id)
                }
                if ($task.IsCompleted) {
                    $Context.TransferJobs.Remove($key)
                    $t.PSObject.Properties.Remove('trust_paused')
                    $receipt = $task.GetAwaiter().GetResult()
                    if ($receipt -cne $id) { throw 'Invalid receipt' }
                    $t.state = 'delivered'
                    $t.file_phase = 'receipt'
                    $t | Add-Member NoteProperty file_bytes ([long]$t.file_total) -Force
                    $t | Add-Member NoteProperty bytes_per_second 0.0 -Force
                } elseif ($pause -or $draining) { $t.file_phase = 'paused' }
            } elseif ($cancel) {
                if ($t.file_error -ceq 'receipt-lost') { $t.state = 'uncertain'; $t.file_phase = 'failed' }
                else { $t.state = 'cancelled'; $t.file_phase = 'cancelled' }
            }
            elseif ($revoked -and !$defer) { throw 'Recipient binding changed' }
            elseif ($pause) { $t.file_phase = 'paused' }
            elseif ($defer) { $t.file_phase = 'waiting' }
            elseif ($prepError) { throw $prepError }
            elseif (![IO.File]::Exists($manifestPath)) {
                $t.file_phase = 'preparing'
                if (!$Context.ManifestJobs.ContainsKey($id) -and $Context.ManifestJobs.Count -lt 2) {
                    $ps = [PowerShell]::Create()
                    try {
                        [void]$ps.AddScript({
                            param($directory,$root,$msg,$digest)
                            $ErrorActionPreference = 'Stop'
                            . (Join-Path $directory agent_update.ps1)
                            . (Join-Path $directory agent_chat_ipc.ps1)
                            Write-ChatSourceManifest $root $msg $digest
                        }).AddArgument($PSScriptRoot).AddArgument($Root).AddArgument($Message).AddArgument($Record.digest)
                        $Context.ManifestJobs[$id] = @{Shell=$ps;Task=$ps.BeginInvoke()}
                    } catch { $ps.Dispose(); throw }
                }
            } elseif (!$Context.Peer -or !$Context.Online -or !$Context.Online[$t.id]) {
                $t.file_phase = 'waiting'
                if (!$t.file_error) { $t | Add-Member NoteProperty file_error 'peer-offline' -Force }
            } elseif ($Now -ge $t.retry -and $Context.TransferJobs.Count -lt $sendLimit -and
                      !($Context.TransferJobs.Keys -like "*.$($t.id)")) {
                # Serialize batches for a single PC, keep different PCs parallel.
                if (!$manifest) { $manifest = Read-ChatObject $manifestPath 32MB }
                if ($manifest.digest -isnot [string] -or $manifest.digest -cne $Record.digest) {
                    $t | Add-Member NoteProperty requires_reselection $true -Force
                    throw 'Attachment manifest changed'
                }
                if ($manifest.root_sizes -is [array] -and $manifest.root_sizes.Count -eq $Record.items.Count) {
                    for ($i=0; $i -lt $Record.items.Count; $i++) {
                        $Record.items[$i] | Add-Member NoteProperty size $manifest.root_sizes[$i] -Force
                    }
                }
                $t.file_phase = 'verifying'
                $t.file_total = [long]$manifest.total
                $t.PSObject.Properties.Remove('file_error')
                $Context.TransferJobs[$key] = $Context.Peer.StartFile2($t.id,$id,$manifest.manifest,$Message.text,[long]$t.generation)
            } else { $t.file_phase = 'waiting' }
        } catch {
            $phase = $t.file_phase
            $why = if ($prepError) {$prepError} elseif ($revoked) {'binding-changed'}
                elseif ($_.Exception.Message -eq 'Invalid receipt') {'invalid-receipt'}
                elseif ($_.Exception.Message -eq 'Attachment manifest changed') {'invalid-attachment'}
                else {'no-receipt'}
            for ($ex = $_.Exception; $ex; $ex = $ex.InnerException) {
                if ($ex.Data['ChatFileReason']) { $why = [string]$ex.Data['ChatFileReason']; break }
            }
            if ($revoked -and !$defer -and $why -ceq 'cancelled') { $why = 'binding-changed' }
            # legacy-manifest is permanent for this peer version. Keep the
            # selection in failed/ for manual retry after the peer upgrades.
            $transient = $why -in 'connect-failed','peer-offline','no-receipt','interrupted','local-busy','remote-busy','remote-dnd','connection-lost','receipt-lost'
            # The receiver truncates a bad partial prefix. Retry the same UUID once,
            # never mark complete until it acknowledges the verified full file.
            $recoverPrefix = $why -eq 'remote-integrity' -and !$t.integrity_retried
            if ($cancel -and $why -eq 'receipt-lost') { $t.state = 'uncertain'; $t.file_phase = 'failed' }
            elseif ($cancel) { $t.state = 'cancelled'; $t.file_phase = 'cancelled' }
            elseif (($pause -or $draining) -and $task -and (!$revoked -or $defer) -and
                    ($task.IsCanceled -or $why -ceq 'cancelled' -or $transient)) {
                $t.file_phase = if ($pause) { 'paused' } else { 'waiting' }
                if ($why -cne 'receipt-lost') { $why = $null }
            }
            elseif ($defer -or ($trustPaused -and !$revoked -and ($task.IsCanceled -or $task.IsFaulted))) {
                $t.file_phase = 'waiting'
                $why = 'interrupted'
            }
            elseif (($transient -or $recoverPrefix) -and !$revoked -and !$prepError) {
                if ($recoverPrefix) { $t | Add-Member NoteProperty integrity_retried $true -Force }
                $attempt = [Math]::Min(5,1+[int]$t.file_retries)
                $t | Add-Member NoteProperty file_retries $attempt -Force
                $delay = 1 -shl $attempt
                # Give a recipient with incoming transfers disabled 1-5 minutes between attempts.
                if ($why -ceq 'remote-dnd') { $delay = [Math]::Min(300,30 * $delay) }
                $t.retry = $Now + $delay + (Get-Random -Maximum 3)
                $t.file_phase = 'waiting'
            } else { $t.state = 'failed'; $t.file_phase = 'failed' }
            if ($why -and !$cancel -and ($t.state -eq 'failed' -or $t.file_retries -le 2)) {
                Write-ChatDiagnosticLog $Context "FILE2 id=$id peer=$($t.id) phase=$phase reason=$why state=$($t.state)"
            }
            if ($why) { $t | Add-Member NoteProperty file_error $why -Force }
            $t | Add-Member NoteProperty bytes_per_second 0.0 -Force
        }
        if ($t.file_phase -ceq 'paused' -or $t.state -ceq 'cancelled') {
            # Keep the manifest, pin, generation and byte offset for FILE2 resume.
            $t.retry = 0L
            if ($t.file_error -cne 'receipt-lost') { $t.PSObject.Properties.Remove('file_error') }
            $t | Add-Member NoteProperty bytes_per_second 0.0 -Force
        }
        if ((ConvertTo-Json $t -Compress) -cne $before) { $changed = $true }
    }
    if ($changed) { Write-ChatObject $Journal $Record }
    foreach ($t in $Record.targets) {
        if ($t.state -ceq 'pending') { continue }
        $marker = Join-Path $Root "attempts/$id.$($t.id).$([long]$t.generation).cancel"
        if ([IO.File]::Exists($marker)) { Assert-AgentPlainPath $marker; [IO.File]::Delete($marker) }
        $pausePath = [IO.Path]::Combine($Root,"airdrop-pause-$id-$($t.id)")
        if ([IO.File]::Exists($pausePath)) { Assert-AgentPlainPath $pausePath; [IO.File]::Delete($pausePath) }
    }
    if ($Record.targets.state -cnotcontains 'pending' -and $Context.ManifestJobs.ContainsKey($id)) {
        $prep = $Context.ManifestJobs[$id]
        $prep.Shell.Stop(); $prep.Shell.Dispose(); $Context.ManifestJobs.Remove($id)
    }
}

function Send-ChatOutbox($Root,$Context) {
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    # A removed envelope must not leave a completed job holding a peer slot.
    if (!$Context.TransferJobs) { $Context.TransferJobs=@{} }
    if (!$Context.ManifestJobs) { $Context.ManifestJobs=@{} }
    foreach ($key in @($Context.TransferJobs.Keys)) {
        $finished=$Context.TransferJobs[$key]
        if ($finished.IsCompleted -and ![IO.File]::Exists([IO.Path]::Combine($Root,'outbox',$key.Split('.')[0]+'.json'))) {
            $null=$finished.Exception
            $Context.TransferJobs.Remove($key)
        }
    }
    foreach ($jobId in @($Context.ManifestJobs.Keys)) {
        $prep=$Context.ManifestJobs[$jobId]
        if ($prep.Task.IsCompleted -and ![IO.File]::Exists([IO.Path]::Combine($Root,'outbox',$jobId+'.json'))) {
            $prep.Shell.Dispose()
            $Context.ManifestJobs.Remove($jobId)
        }
    }
    Update-ChatFileProgress $Root $Context
    Receive-ChatRetryRequests $Root $Context $now
    foreach ($path in [IO.Directory]::EnumerateFiles((Join-Path $Root 'outbox'),'*.json')) {
        if ($Context.Stop -and $Context.Stop.WaitOne(0)) { return }
        $name = [IO.Path]::GetFileName($path)
        $id = [IO.Path]::GetFileNameWithoutExtension($path)
        $failed = Join-Path $Root "failed/$name"
        $journal = Join-Path $Root "deliveries/$name"
        try {
            $msg = Read-ChatObject $path 2MB
            if ($id -cnotmatch $chatUuid -or $msg.id -cne $id -or
                $msg.recipient_ids -isnot [array] -or $msg.recipient_ids.Count -lt 1 -or $msg.recipient_ids.Count -gt 13) { throw 'Invalid draft' }
            if ($msg.PSObject.Properties['sources']) {
                if ($msg.sources -isnot [array] -or !$msg.sources.Count -or $msg.attachment -or ($msg.recipient_ids -cnotmatch '\A[0-9A-F]{8}\z') -or
                    $msg.text -isnot [string] -or ($msg.text.Length -and !(Test-ChatText $msg.text))) { throw 'Invalid source draft' }
            } elseif ($msg.PSObject.Properties['attachment']) {
                $staged = Get-ChatAttachmentPath $Root $id $msg.attachment
                if (-not $staged -or $msg.recipient_ids -ccontains 'board' -or
                    ($msg.text -isnot [string] -or ($msg.text.Length -and -not (Test-ChatText $msg.text)))) { throw 'Invalid attachment draft' }
                $msg | Add-Member NoteProperty AttachmentPath $staged -Force
            } elseif (-not (Test-ChatText $msg.text)) { throw 'Invalid draft text' }
            if ([IO.File]::Exists($journal)) {
                $record = Read-ChatObject $journal 2MB
                if ($record.id -cne $id -or $record.digest -cne (Get-ChatDraftDigest $msg) -or
                    $record.targets -isnot [array] -or ($record.targets.id -join ',') -cne ($msg.recipient_ids -join ',') -or
                    ($msg.sources -and (@($record.targets.id) -cnotmatch '\A[0-9A-F]{8}\z'))) { throw 'Draft or journal changed' }
                if (!$record.PSObject.Properties['text']) {
                    # Preserve the body of pre-journal queued drafts before successful delivery removes them.
                    $record | Add-Member NoteProperty text $msg.text
                    $record | Add-Member NoteProperty attachment_name $msg.attachment.name -Force
                    Write-ChatObject $journal $record
                }
            } else {
                $legacy = [IO.File]::Exists((Join-Path $Root "attempts/$name"))
                $record = New-ChatDelivery $Context $msg $legacy
                if ($null -ne $msg.attachment) {
                    foreach ($target in $record.targets) {
                        $target | Add-Member NoteProperty file_total ([long]$msg.attachment.size)
                    }
                }
                Write-ChatObject $journal $record
            }
        } catch {
            # A transient sharing violation during atomic journal replacement does
            # not invalidate the envelope. Keep it for the next scan.
            $cause=$_.Exception.GetBaseException()
            if ($cause -is [IO.IOException] -and $cause.HResult.ToString('X8') -in '80070020','80070021') { continue }
            if (-not [IO.File]::Exists($failed)) { [IO.File]::Move($path,$failed) }
            if ($id -cmatch $chatUuid) { Write-ChatDiagnosticLog $Context "Outbox id=$id rejected during validation ($($cause.GetType().Name))" }
            continue
        }
        # A writer can publish a journal after this cycle began. Evaluate its
        # timestamps only after the journal has been read or created.
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if ($msg.sources) {
            Update-ChatReferenceDelivery $Root $Context $msg $record $journal $now
        } else {
            foreach ($t in $record.targets | Where-Object id -cne 'board') {
                Send-ChatTarget $Root $Context $msg $record $t $journal $now
            }
        }
        $board = $record.targets | Where-Object id -ceq 'board'
        if ($board.state -ceq 'pending') {
            if (-not $Context.SeparateBoard) { Send-ChatBoardDraft $Root $Context $msg $record }
            $progressPath = Join-Path $Root "board-attempts/$id.json"
            if ([IO.File]::Exists($progressPath)) {
                $progress = Read-ChatObject $progressPath
                if ($progress.id -ceq $id -and $progress.digest -ceq $record.digest -and
                    ($progress.targets[0].state -ceq 'delivered' -or [long]$progress.targets[0].generation -eq [long]$board.generation) -and
                    $progress.targets[0].state -cin @('delivered','uncertain','failed')) {
                    $board.state = $progress.targets[0].state
                    if ($board.state -ceq 'delivered' -and $record.attention) {
                        $board | Add-Member NoteProperty acknowledged ([long]$progress.targets[0].acknowledged) -Force
                    }
                    Write-ChatObject $journal $record
                }
            }
        }
        # The parent journal commits both sets of receipts. Keep its outbox trigger
        # until every released notice has either a receipt or a terminal state.
        if ($board.state -ceq 'delivered' -and $record.attention) {
            $notice = @{id=$record.attention.id;text=(Get-ChatBoardNoticeText)}
            foreach ($target in $record.attention.targets) {
                if ($target.state -cne 'pending') { continue }
                $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
                $released = [long]$board.acknowledged
                if ($released -le 0 -or $now -lt $released -or $now - $released -ge 60 -or
                    $target.id -cnotmatch '\A[0-9A-F]{8}\z' -or $target.id -ceq $Context.Client -or
                    $target.pin -cnotmatch '\A[0-9A-F]{64}\z' -or $target.pin -ceq $Context.Peer.Pin) {
                    $target.state = 'failed'
                    Write-ChatObject $journal $record
                    continue
                }
                Send-ChatTarget $Root $Context $notice $record $target $journal $now $released -BoardNotice
            }
            if ($record.attention.targets.state -ccontains 'pending') { continue }
        }
        if ($record.targets.state -ccontains 'pending') { continue }
        if (@($record.targets | Where-Object state -cne 'delivered').Count) {
            if (-not [IO.File]::Exists($failed)) { [IO.File]::Move($path,$failed) }
        } else {
            [IO.File]::Delete($path)
            if ($msg.sources) {
                [IO.File]::Delete((Join-Path $Root "attempts/$id.manifest"))
            } elseif ($null -ne $msg.attachment) { [IO.File]::Delete((Join-Path $Root "outgoing-attachments/$id.bin")) }
        }
    }
}

function Wait-ChatTransportCycle($Root,$Context,$Stop,$EndpointPath) {
    # Only dispatch ready queue work between roster polls. Even if a watcher
    # misses a rename, the full poll remains due at its original deadline.
    $idle=[Diagnostics.Stopwatch]::StartNew()
    $peer=$Context.Peer
    $fast=$peer.OutboxReady -is [Threading.WaitHandle]
    $handled=[Collections.Generic.HashSet[Threading.WaitHandle]]::new()
    while ($idle.ElapsedMilliseconds -lt 1500) {
        $wake=[Collections.Generic.List[Threading.WaitHandle]]::new()
        $wake.Add($Stop)
        $wake.Add($peer.StatsReady)
        if ($fast) {
            $wake.Add($peer.OutboxReady)
            foreach ($job in $Context.ManifestJobs.Values) {
                $handle=[CodexLan.PeerWireV1]::CompletionHandle($job.Task)
                if (!$handled.Contains($handle)) { $wake.Add($handle) }
            }
            foreach ($task in $Context.TransferJobs.Values) {
                $handle=[CodexLan.PeerWireV1]::CompletionHandle($task)
                if (!$handled.Contains($handle)) { $wake.Add($handle) }
            }
        }
        $ms=[Math]::Max(0,1500-[int]$idle.ElapsedMilliseconds)
        $eventIndex=[Threading.WaitHandle]::WaitAny($wake.ToArray(),$ms)
        if ($eventIndex -eq 0 -or $eventIndex -eq [Threading.WaitHandle]::WaitTimeout) { break }
        if ($eventIndex -eq 1) {
            if ($Stop.WaitOne(180) -or $idle.ElapsedMilliseconds -ge 1400) { break }
            try { Publish-ChatRoster $Root $Context $EndpointPath } catch { break }
            if ($Stop.WaitOne(200)) { break }
        } else {
            if ($Stop.WaitOne(35)) { break }
            # Do not spin on a completed task whose queue file is no longer present.
            if ($eventIndex -ge 3) { [void]$handled.Add($wake[$eventIndex]) }
            try {
                Sync-ChatTrust $Root $Context
                Send-ChatOutbox $Root $Context
            } catch { break }
        }
    }
}

function Invoke-ChatCycle($Root,$EndpointPath,$Context) {
    $Context.Root = $Root
    Sync-ChatTrust $Root $Context
    Update-ChatCertificateContinuity $Root $Context
    Publish-ChatRoster $Root $Context $EndpointPath
    try { Update-ChatSharedGiphy $Root $Context } catch { }
    Send-ChatOutbox $Root $Context
    try { Remove-ChatOrphanAttachments $Root $Context } catch { }
    # Diagnostics are advisory and must never interrupt delivery.
    try { Update-ChatPeerProbe $Root $Context } catch { }
    try { Publish-ChatDiagnostics $Root $Context } catch { }
}
# Keep the EXE out of the PowerShell AST, script cache and suspended tray stack.
function Get-OfficeChatScript([string]$Directory) {
    $path = Join-Path $Directory 'agent_chat_ui.ps1'
    $stream = [IO.File]::OpenRead($path)
    try {
        $reader = [IO.BinaryReader]::new($stream)
        $head = [Text.Encoding]::UTF8.GetString($reader.ReadBytes(160)).TrimStart([char]0xfeff)
        if ($head -cnotmatch '\A# LFUI1 (\d{1,6}) (\d{1,8}) ([0-9A-F]{64})\n') {
            # Unpacked development tree or a pre-index upgrade.
            return $path
        }
        $start = 3 + $Matches[0].Length + [int]$Matches[1]
        $length = [int]$Matches[2]
        $hash = $Matches[3]
        $end = $start + $length
        if ($length % 4 -or $end -gt $stream.Length -or $stream.Length-$end -gt 2MB) { throw 'Invalid UI index' }
        $stream.Position = 3
        $prefix = $chatUtf8.GetString($reader.ReadBytes($start-3))
        $stream.Position = $end
        $suffix = $chatUtf8.GetString($reader.ReadBytes($stream.Length-$end))
        if (!$prefix.EndsWith(" = '") -or !$suffix.StartsWith("'")) { throw 'Invalid UI offset' }
        $source = $prefix + "LFUI1:$start`:$length`:$hash" + $suffix
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput($source,$path,[ref]$null,[ref]$errors)
        if ($errors.Count) { throw 'Invalid UI source' }
        return $ast.GetScriptBlock()
    } finally { $stream.Dispose() }
}

function Show-AgentChatPairing($Root,$EndpointPath) {
    if (-not (Get-Command Get-ChatFont -CommandType Function -ErrorAction SilentlyContinue)) {
        . (Get-OfficeChatScript $PSScriptRoot) -MailboxRoot $Root
    }
    $ep = Get-ChatEndpoint $EndpointPath
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($chatUtf8.GetBytes("$env:COMPUTERNAME-$env:USERNAME"))
        $client = [BitConverter]::ToString($hash,0,4).Replace('-','')
        $key = Get-ChatSecret $Root $ep.Device $client -Create
        $fingerprint = [BitConverter]::ToString($sha.ComputeHash($key),0,8)
        $hex = [BitConverter]::ToString($key).Replace('-','').ToLowerInvariant()
    } finally { $sha.Dispose() }
    $previousDpi = [OfficeChatDpi]::Enter()
    $dialog = $null
    try {
        $dialog = [OfficeChatWindow]::new()
        $dialog.Text = 'Підключення табло'
        $dialog.AutoScaleMode = 'Dpi'
        $dialog.Font = Get-ChatFont Body
        $dialog.BackColor = $chatColors.Canvas
        $dialog.ForeColor = $chatColors.Ink
        $dialog.Padding = 20
        $dialog.StartPosition = 'CenterScreen'
        $layout = New-ChatGrid
        $layout.ColumnCount = 1
        $layout.RowCount = 7
        foreach ($height in 32,32,42,30,36,40) {
            [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',$height))
        }
        [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
        $dialog.Controls.Add($layout)
        $heading = New-ChatLabel "ПК $client   ·   Контролер $($ep.Device)"
        $heading.Font = Get-ChatFont Heading
        $layout.Controls.Add($heading,0,0)
        $address = New-ChatLabel $ep.Base
        $address.ForeColor = $chatColors.Muted
        $layout.Controls.Add($address,0,1)
        $fingerprintLabel = New-ChatLabel "Відбиток ключа: $fingerprint"
        $layout.Controls.Add($fingerprintLabel,0,2)
        $keyLabel = New-ChatLabel 'Ключ чату'
        $keyLabel.Font = Get-ChatFont Label
        $layout.Controls.Add($keyLabel,0,3)
        $field = New-FingerprintField $true 'Ключ чату'
        $field.Text = $hex
        $layout.Controls.Add($field,0,4)
        $help = New-ChatLabel 'Скопіюйте ключ у форму контролера та підтвердьте підключення.'
        $help.Font = Get-ChatFont Caption
        $help.ForeColor = $chatColors.Muted
        $layout.Controls.Add($help,0,5)
        $open = [OfficeChatButton]::new()
        $open.Text = 'Відкрити форму контролера'
        $open.Size = [Drawing.Size]::new(260,36)
        $open.Anchor = 'Top,Right'
        Set-ChatButtonStyle $open -Primary
        $open.Add_Click({ Start-Process -FilePath ($ep.Base + '/chat/pair?client=' + $client) })
        $layout.Controls.Add($open,0,6)
        Add-ChatWindowCaption $dialog
        $captionHeight = $dialog.CaptionStrip.Height
        $dialog.ClientSize = [Drawing.Size]::new(640,(300 + $captionHeight))
        $dialog.MinimumSize = [Drawing.Size]::new(490,(300 + $captionHeight))
        $dialog.ActiveControl = $field
        $field.SelectAll()
        [void]$dialog.ShowDialog()
    } finally {
        try { if ($dialog) { $dialog.Dispose() } }
        finally { [OfficeChatDpi]::Restore($previousDpi) }
    }
}

function Get-ChatOpenEventName([string]$Root) {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $name = "Local\LedForgeChatOpen-$sid"
    $profileData = [Environment]::GetFolderPath('LocalApplicationData','DoNotVerify')
    $path = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    if ($profileData -and $path -ieq (Join-Path $profileData 'CodexLanAgent\chat')) { return $name }
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($path.ToUpperInvariant())
        return "$name-$([BitConverter]::ToString($hash.ComputeHash($bytes),0,8))"
    } finally { $hash.Dispose() }
}

function Start-ChatTrayRole($Directory,$Root,$Stop,[string]$LogPath='') {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $security = [Security.AccessControl.EventWaitHandleSecurity]::new()
    $security.SetOwner($sid)
    $security.SetAccessRuleProtection($true,$false)
    $security.AddAccessRule([Security.AccessControl.EventWaitHandleAccessRule]::new($sid,'FullControl','Allow'))
    $created = $false
    $open = [Threading.EventWaitHandle]::new($false,'AutoReset',(Get-ChatOpenEventName $Root),[ref]$created,$security)
    try {
        # Windows ignores the supplied descriptor when a sender still holds the old event.
        if (-not $created) {
            $acl = $open.GetAccessControl()
            $sidType = [Security.Principal.SecurityIdentifier]
            $rules = $acl.GetAccessRules($true,$true,$sidType)
            if (-not $acl.GetOwner($sidType).Equals($sid) -or $rules.Count -ne 1 -or
                -not $rules[0].IdentityReference.Equals($sid) -or $rules[0].AccessControlType -ne 'Allow') {
                throw 'Unexpected chat reopen event permissions'
            }
        }
        $handles = [Threading.WaitHandle[]]@($Stop,$open)
        $showComposer = $false
        $retrySeconds = 3
        $failures = 0
        while (-not $Stop.WaitOne(0)) {
            try {
                & (Get-OfficeChatScript $Directory) -MailboxRoot $Root -ChatStopEvent $Stop -ChatOpenEvent $open -ShowComposer:$showComposer
            } catch {
                # An exception here used to kill just the tray runspace permanently.
                # Keep the open event alive so a shortcut can also request an immediate retry.
                if ($Stop.WaitOne(0)) { break }
                $failures++
                if ($failures -le 3 -or $failures % 30 -eq 0) {
                    $cause = $_.Exception.GetBaseException()
                    $where = [IO.Path]::GetFileName($_.InvocationInfo.ScriptName)
                    Write-ChatDiagnosticLog @{LogPath=$LogPath} "tray startup failed ($($cause.GetType().Name), HRESULT $($cause.HResult), ${where}:$($_.InvocationInfo.ScriptLineNumber)); retry in $retrySeconds s"
                }
                $wake = [Threading.WaitHandle]::WaitAny($handles,($retrySeconds * 1000))
                if ($wake -eq 0) { break }
                if ($wake -eq 1) { $showComposer = $true }
                $retrySeconds = [Math]::Min(60,($retrySeconds * 2))
                continue
            }
            $retrySeconds = 3
            $failures = 0
            # Exit returned the message pump. Only this background tray role waits.
            if ([Threading.WaitHandle]::WaitAny($handles) -eq 0) { break }
            $showComposer = $true
        }
    } finally { $open.Dispose() }
}

function Start-AgentChatSession($Directory,$EndpointPath,$Client,$Root,$Name=$env:COMPUTERNAME,[hashtable]$PeerOptions=@{},[string]$LogPath='') {
    Initialize-ChatMailbox $Root
    $lockPath = Join-Path $Root 'worker.lock'
    Assert-AgentPlainPath $lockPath
    $lock = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
    $session = @{ Lock=$lock; Stop=[Threading.ManualResetEvent]::new($false); Jobs=@() }
    $chimeQueue = [Collections.Concurrent.ConcurrentQueue[object]]::new()
    $transport = [hashtable]::Synchronized(@{AiWorkingUntil=0L})
    $session.Transport = $transport
    try {
        # Clear live presence immediately, but pass the last counters to the
        # transport runspace until it can check the local certificate and bindings.
        try { $transport.PreviousRoster=Read-ChatObject (Join-Path $Root 'roster.json') 65536 } catch { }
        Write-ChatObject (Join-Path $Root 'roster.json') @{self_id=$Client;agents=@()}
        foreach ($role in 'transport','board','tray','speaker') {
            $space = [RunspaceFactory]::CreateRunspace()
            $space.ApartmentState = if ($role -eq 'tray') { 'STA' } else { 'MTA' }
            $space.ThreadOptions = 'ReuseThread'
            $ps = [PowerShell]::Create()
            $job = @{ Role=$role; Shell=$ps; Space=$space; Task=$null }
            $session.Jobs += $job
            $space.Open()
            $ps.Runspace = $space
            [void]$ps.AddScript({
                param($role,$directory,$endpoint,$client,$root,$stop,$name,$peerOptions,$logPath,$chimeQueue,$transport)
                $ErrorActionPreference = 'Stop'
                if ($role -eq 'tray') {
                    # Loading the packed modules and opening the named event can
                    # fail before the UI retry loop exists. Keep this STA alive.
                    while (!$stop.WaitOne(0)) {
                        try {
                            . (Join-Path $directory 'agent_update.ps1')
                            . (Join-Path $directory 'agent_chat_ipc.ps1')
                            Start-ChatTrayRole $directory $root $stop $logPath
                            return
                        } catch {
                            $cause = $_.Exception.GetBaseException()
                            if ($logPath) {
                                $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Chat: tray initialization failed ($($cause.GetType().Name), HRESULT $($cause.HResult), line $($_.InvocationInfo.ScriptLineNumber)); retry in 30 s"
                                try { Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 } catch {}
                            }
                            if ($stop.WaitOne(30000)) { break }
                        }
                    }
                    return
                }
                . (Join-Path $directory 'agent_update.ps1')
                . (Join-Path $directory 'agent_chat_ipc.ps1')
                $version = $null
                try { $version = ([IO.File]::ReadAllText((Join-Path $directory 'agent-version.txt'))).Trim() } catch { }
                $ctx = @{Client=$client; Name=$name; Seq=0L; Stop=$stop; Root=$root; SeparateBoard=$true; LogPath=$logPath; AgentVersion=$version}
                if ($role -in @('board','speaker')) { $ctx.ChimeQueue = $chimeQueue }
                $ctx.Transport = $transport
                if ($role -eq 'speaker') {
                    while (-not $stop.WaitOne(0)) {
                        $ctx.Peer = $transport.Peer
                        if ($ctx.Peer) {
                            try {
                                Update-ChatPeerChime $ctx.Peer $ctx
                                if ($ctx.AudioError) {
                                    Write-ChatDiagnosticLog $ctx 'speaker check recovered'
                                    $ctx.AudioError = $null
                                }
                            } catch {
                                $reason = $_.Exception.Message
                                if ($ctx.AudioError -cne $reason) { Write-ChatDiagnosticLog $ctx "speaker unavailable: $reason" }
                                $ctx.AudioError = $reason
                            }
                        }
                        Update-ChatBoardChimeRequests $ctx
                        [void]$stop.WaitOne(400)
                    }
                    return
                }
                if ($role -eq 'board') {
                    # Slow diagnostic checks live here so they never delay peer delivery.
                    # The roster shares the board context: the controller requires one strictly
                    # increasing request sequence per client.
                    $networkClock = $null; $outboxClock = $null
                    while (-not $stop.WaitOne(0)) {
                        if (!$outboxClock -or $outboxClock.ElapsedMilliseconds -ge 1500) {
                            Invoke-ChatBoardCycle $root $endpoint $ctx
                            $outboxClock = [Diagnostics.Stopwatch]::StartNew()
                        }
                        Update-ChatDisplayedChimes $ctx
                        if ($ctx.PendingDisplayChimes.Count) { [void]$stop.WaitOne(450); continue }
                        $watched = Test-ChatDiagnosticsWatched $root
                        try { Update-ChatBoardConnection $root $endpoint $ctx $directory $watched } catch { }
                        try {
                            # Keep a bounded, current policy sample even when the local report is closed.
                            if (-not $networkClock -or $networkClock.Elapsed.TotalSeconds -ge 120 -or ($watched -and $networkClock.Elapsed.TotalSeconds -ge 60)) {
                                $check = Get-ChatNetworkCheck -Firewall
                                Write-ChatObject (Join-Path $root 'network-check.json') $check
                                $networkClock = [Diagnostics.Stopwatch]::StartNew()
                            }
                        } catch { }
                        [void]$stop.WaitOne(1500)
                    }
                    return
                }
                $nextStart = [datetime]::MinValue
                $adapterClock = [Diagnostics.Stopwatch]::StartNew()
                try {
                    while (-not $stop.WaitOne(0)) {
                        if (-not $ctx.Peer -and [datetime]::UtcNow -ge $nextStart) {
                            $nextStart = [datetime]::UtcNow.AddSeconds(15)
                            try {
                                $ctx.Peer = Start-ChatPeerRuntime -Root $root -Client $client -Name $name @peerOptions
                                $ctx.Peer.AgentVersion = $ctx.AgentVersion
                                $transport.Peer = $ctx.Peer
                                $initialStats=$transport.AiStats
                                if ($ctx.Peer.PSObject.Methods['SeedAiStats'] -and (Test-ChatStatsFormat $initialStats)) {
                                    $ctx.Peer.SeedAiStats($initialStats)
                                }
                                if ($ctx.PeerError) { Write-ChatDiagnosticLog $ctx 'direct chat started after earlier failure' }
                                $ctx.PeerError = $null; $ctx.PeerErrorUtc = $null
                            } catch {
                                $message = $_.Exception.Message
                                if ($_.Exception -is [Net.Sockets.SocketException] -or $_.Exception.InnerException -is [Net.Sockets.SocketException]) {
                                    $message = "$message (порти UDP 4214 / TCP 4215 зайняті: можливо, агент іншого користувача Windows уже працює на цьому ПК)"
                                }
                                $changed = $ctx.PeerError -cne $message
                                if ($changed) { Write-ChatDiagnosticLog $ctx "direct chat failed to start: $message" }
                                $ctx.PeerError = $message
                                $ctx.PeerErrorUtc = [DateTimeOffset]::UtcNow.ToString('o')
                                # Persistent failures reach the report through the normal cycle without fsync churn.
                                if ($changed) { try { Publish-ChatDiagnostics $root $ctx -Force } catch { } }
                            }
                        }
                        if ($ctx.Peer -and -not $peerOptions.DiscoveryAddress -and $adapterClock.Elapsed.TotalSeconds -ge 60) {
                            $adapterClock.Restart()
                            try {
                                $ids = @(Get-NetAdapter -Physical -ErrorAction Stop | ForEach-Object { [string]$_.InterfaceGuid })
                                $ctx.Peer.RefreshAdapters([string[]]$ids)
                            } catch { }
                        }
                        try { Invoke-ChatCycle $root $endpoint $ctx } catch {
                            if ($stop.WaitOne(1000)) { break }
                        }
                        # Legacy transports do not expose readiness handles.
                        if (!$ctx.Peer -or $ctx.Peer.StatsReady -isnot [Threading.WaitHandle]) {
                            if ($ctx.Peer -and $ctx.Peer.PSObject.Methods['SetAiStats']) {
                                $ctx.Peer.SetAiStats([string]$transport.AiStats)
                            }
                            [void]$stop.WaitOne(1500)
                            continue
                        }
                        try { Wait-ChatTransportCycle $root $ctx $stop $endpoint } catch { [void]$stop.WaitOne(1500) }
                    }
                } finally {
                    foreach ($prep in $ctx.ManifestJobs.Values) { $prep.Shell.Stop(); $prep.Shell.Dispose() }
                    if ($ctx.Peer) { Stop-ChatPeerRuntime $ctx.Peer }
                }
            }).AddArgument($role).AddArgument($Directory).AddArgument($EndpointPath).AddArgument($Client).AddArgument($Root).AddArgument($session.Stop).AddArgument($Name).AddArgument($PeerOptions).AddArgument($LogPath).AddArgument($chimeQueue).AddArgument($transport)
            $job.Task = $ps.BeginInvoke()
        }
        $session
    } catch { Stop-AgentChatSession $session; throw }
}

function Stop-AgentChatSession($Session, [switch]$WorkerExiting) {
    if (-not $Session) { return }
    [void]$Session.Stop.Set()
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    $unfinished = @()
    foreach ($job in $Session.Jobs) {
        if ($job.Task) {
            $waitMs = if ($WorkerExiting) { [int][Math]::Max(0L, 6500L - $elapsed.ElapsedMilliseconds) } else { 6500 }
            if (-not $job.Task.AsyncWaitHandle.WaitOne($waitMs)) {
                if ($WorkerExiting) {
                    # A network call or the tray's STA can outlive the stop event.
                    # The dedicated host owns these resources until process exit.
                    $unfinished += $job.Role
                    continue
                }
                $job.Shell.Stop()
            }
            try { [void]$job.Shell.EndInvoke($job.Task) } catch { $job.Failure = $_.Exception }
        }
        $job.Shell.Dispose()
        $job.Space.Dispose()
    }
    $Session.UnfinishedRoles = $unfinished
    if (-not $unfinished.Count) {
        $Session.Stop.Dispose()
        $Session.Lock.Dispose()
    }
}
