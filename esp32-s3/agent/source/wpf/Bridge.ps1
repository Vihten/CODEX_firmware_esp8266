# Embedded at script scope in agent_chat_ui.ps1. All paths except a user-selected
# source file are derived from the private mailbox and validated identifiers.
function Assert-WpfUuid($id) {
    if ($id -isnot [string] -or $id -cnotmatch $chatUuid) { throw 'Некоректний ID повідомлення.' }
}

function Get-WpfControllerEndpoint {
    $ui = (Get-Command Get-TrustRoster -CommandType Function).ScriptBlock.File
    Get-ChatEndpoint (Join-Path ([IO.Path]::GetDirectoryName($ui)) 'controller-endpoint.json')
}

# Explicit Усі messages carry an application UUIDv8 discriminator. Old peers
# already transport canonical UUIDs unchanged, including attachment transfers.
function Get-WpfConversationId([string]$id,$peers) {
    if ($id -cmatch '\A[0-9a-f]{8}-[0-9a-f]{4}-8a11-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z') { return 'all' }
    if ($peers -is [array] -and $peers.Count -eq 1 -and $peers[0] -is [string]) {
        if ($peers[0]) { return $peers[0] }
        return 'board'
    }
    $direct = @($peers | Where-Object { $_ -and $_ -cne 'board' } | Sort-Object -Unique)
    if ($direct.Count -gt 1) { return 'all' }
    if ($direct.Count) { return $direct[0] }
    return 'board'
}

function Get-WpfConversationColor([string]$id) {
    $colors = @('#256451','#325D85','#805132','#66508A','#89505B','#316877','#65733D')
    $index = 0
    foreach ($ch in $id.ToCharArray()) { $index = ($index * 31 + [int]$ch) % $colors.Count }
    $colors[$index]
}

function Get-WpfSeatRoster([switch]$WithUnread) {
    $path = Join-Path $MailboxRoot 'roster.json'
    Assert-AgentPlainPath $path
    $stamp = [IO.File]::GetLastWriteTimeUtc($path)
    $now = [datetime]::UtcNow
    $expires = if ($stamp -le $now -and $stamp -gt $now.AddSeconds(-30)) {
        ([DateTimeOffset]$stamp.AddSeconds(30)).ToUnixTimeMilliseconds()
    } else { 0L }
    $roster = Get-TrustRoster
    $ready = $roster.self_id -cmatch '\A[0-9A-F]{8}\z' -and (Test-PeerFingerprint $roster.self_fingerprint)
    $rows = @($roster.agents)
    if ($roster.self_id -and $roster.self_name -and $rows.id -cnotcontains $roster.self_id) {
        $rows += @{id=$roster.self_id;name=$roster.self_name}
    }
    $listed = @{}
    $result = @(foreach ($peer in $rows) {
        if ($peer.id -cnotmatch '\A[0-9A-F]{8}\z' -or $listed.ContainsKey($peer.id)) { continue }
        $listed[$peer.id] = $true
        $bound = $false
        if ($peer.id -ceq $roster.self_id) { $status = 'Ви' }
        elseif (@($rows | Where-Object id -ceq $peer.id).Count -ne 1) { $status = 'Неоднозначний ID' }
        elseif ($peer.key_changed -is [bool] -and $peer.key_changed) { $status = 'Ключ змінено' }
        elseif (Test-CandidateConflict $roster $peer) { $status = 'Ключ змінено' }
        else {
            $bound = $ready -and $peer.trusted -is [bool] -and $peer.trusted -and
                $peer.online -is [bool] -and $peer.fingerprint -cne $roster.self_fingerprint -and (Test-WpfBoundPeer $peer)
            $status = if (!$bound) { 'Не перевірено' } elseif ($peer.online) { 'У мережі' } else { 'Не на роботі' }
        }
        $seat = [ordered]@{name=$peer.name;id=$peer.id;fingerprint=[string]$peer.fingerprint;enabled=[bool]$bound;status=$status}
        # Presence and the peer's transfer policy are separate from chat trust.
        # Older peers do not advertise a policy. Keep them usable when online.
        $seat.transfer_status = if ($peer.online -isnot [bool] -or !$peer.online) { 'offline' }
            elseif (!$bound) { 'blocked' }
            elseif ($peer.transfer_status -is [string] -and $peer.transfer_status -cin 'ready','blocked','offline') { $peer.transfer_status }
            else { 'unknown' }
        $seat.typing_expires_ms = if ($bound -and $peer.online) {
            Read-WpfBoundTypingExpiry $peer.id $peer.fingerprint
        } else { 0L }
        if (($bound -or $peer.id -ceq $roster.self_id) -and (Test-ChatStatsFormat $peer.ai_stats)) {
            $seat.ai_stats=$peer.ai_stats
            if ($peer.ai_token_at -is [string] -and $peer.ai_token_at -cmatch '\A[0-9]{10}(,[0-9]{10}){3}\z') {
                $seat.ai_token_at=$peer.ai_token_at
            }
        }
        $seat.ai_working = [bool]($expires -and $bound -and $peer.online -and $peer.ai_working -is [bool] -and $peer.ai_working)
        if ($bound -and $peer.avatar_style -is [string] -and $peer.avatar_style.Length -le 40 -and
            $peer.avatar_style -cmatch '\A(?:(?:cap|beanie|crown|hair|bun|bow|flower|headset|tophat|party|glasses|sunglasses|square|monocle|goggles|mask|mustache|handlebar|beard|goatee|stubble|tie|scarf)(?:\.(?:cap|beanie|crown|hair|bun|bow|flower|headset|tophat|party|glasses|sunglasses|square|monocle|goggles|mask|mustache|handlebar|beard|goatee|stubble|tie|scarf)){0,2})?\z' -and
            $peer.avatar_palette -is [string] -and $peer.avatar_palette -cmatch '\A(?:[0-9]|1[0-5])?\z') {
            $seat.avatar_style = $peer.avatar_style
            $seat.avatar_palette = $peer.avatar_palette
        }
        [pscustomobject]$seat
    })
    $boardRows = @($rows | Where-Object id -ceq 'board')
    $boardReady = [bool]($roster.self_id -cmatch '\A[0-9A-F]{8}\z' -and $boardRows.Count -eq 1 -and
        $boardRows[0].online -is [bool] -and $boardRows[0].online)
    $result += [pscustomobject]@{id='board';name='Табло';fingerprint='';transfer_status='blocked';typing_expires_ms=0L;enabled=$boardReady;status=$(if ($boardReady) {'У мережі'} else {'Не підключено'})}
    $counts = @{}
    if ($WithUnread) {
        foreach ($id in (Get-UnreadJournalIds).Keys) {
            try { $m = Get-WpfIncoming $id } catch { continue }
            $key = if (Test-ChatAnonymousText $m.text) { 'anon' } else { Get-WpfConversationId $id @($m.sender_id) }
            $counts[$key]++
        }
    }
    foreach ($row in $result) {
        $row | Add-Member NoteProperty color (Get-WpfConversationColor $row.id)
        $row | Add-Member NoteProperty unread ([int]$counts[[string]$row.id])
    }
    # Alias counts must include every raw row, even malformed or duplicate IDs.
    $mapSeats = @(foreach ($desk in $seats) {
        $names = @($desk.Name) + $desk.Aliases
        $matches = @($rows | Where-Object { $_.id -and $_.id -cne 'board' -and $names -contains ([string]$_.name).Trim() })
        $row = $null
        $status = 'Не підключено'
        if ($matches.Count -gt 1) { $status = "Неоднозначне ім’я" }
        elseif ($matches.Count -eq 1) {
            $row = $result | Where-Object id -ceq $matches[0].id
            $status = if ($row) { $row.status } else { 'Не перевірено' }
        } elseif (@($roster.candidates | Where-Object { $names -contains $_.name }).Count) { $status = 'Не перевірено' }
        [pscustomobject]@{name=$desk.Name;id=[string]$row.id;fingerprint=[string]$row.fingerprint
            transfer_status=$(if ($row) { $row.transfer_status } else { 'offline' })
            typing_expires_ms=[long]$row.typing_expires_ms
            avatar_style=$row.avatar_style;avatar_palette=$row.avatar_palette;ai_working=[bool]$row.ai_working
            enabled=[bool]$row.enabled;status=$status;color=$row.color;unread=[int]$row.unread}
    })
    $mapSeats += $result | Where-Object id -ceq 'board'
    $data = @{ready=[bool]($ready -or $boardReady);seats=$result;map_seats=$mapSeats;self_id=$roster.self_id;activity_expires_ms=$expires}
    if ($null -ne $roster -and $roster.PSObject.Properties['self_ai_working']) {
        $data.self_ai_working = [bool]($expires -and $roster.self_ai_working -is [bool] -and $roster.self_ai_working)
    }
    $data
}

function Test-WpfBoundPeer($peer) {
    if (!(Test-PeerIdentity $peer)) { return $false }
    try { Assert-AgentPlainPath (Get-TrustBindingPath $peer.id) } catch { return $false }
    Test-BindingMatches $peer
}

function Test-WpfReplySender($message) {
    if (Test-ChatBoardNotice $message) { return $false }
    if ($message.sender_id -cnotmatch '\A[0-9A-F]{8}\z') { return $false }
    try {
        Assert-AgentPlainPath (Join-Path $MailboxRoot 'roster.json')
        Assert-AgentPlainPath (Get-TrustBindingPath $message.sender_id)
    } catch { return $false }
    Test-ToastReplySender $message
}

function Get-WpfIncoming($id) {
    Assert-WpfUuid $id
    # A toast may move the record between the first two probes.
    foreach ($folder in 'seen','inbox','seen') {
        $path = Join-Path $MailboxRoot "$folder/$id.json"
        if ([IO.File]::Exists($path)) {
            try { $m = Read-ChatObject $path 2MB }
            catch [IO.FileNotFoundException] { continue }
            if ($m.id -ceq $id -and $m.sender_name -is [string] -and $m.text -is [string]) { return $m }
        }
    }
    throw 'Повідомлення недоступне.'
}

function New-WpfDraft {
    @{version=1;conversation_id='';board_sound='fart';text='';recipients=@();attention_recipients=@();attachment=$null;attachments=@();recovered_id=$null;delivery_id=$null;sending_id=$null}
}

function ConvertTo-WpfDraft($value) {
    if ($value.text -isnot [string] -or $value.text.Length -gt 262144 -or $value.recipients -isnot [array] -or
        $value.recipients.Count -gt 13) { throw 'Некоректна чернетка.' }
    $draft = New-WpfDraft
    $draft.text = $value.text
    $draft.board_sound = Get-ChatBoardSound $value.board_sound
    $seenIds = @{}
    $draft.recipients = @(foreach ($r in $value.recipients) {
        if ($r.id -isnot [string] -or $r.id -cnotmatch '\A([0-9A-F]{8}|board)\z' -or $seenIds[$r.id] -or
            ($r.id -cne 'board' -and !(Test-PeerFingerprint $r.fingerprint))) { throw 'Некоректний отримувач.' }
        $seenIds[$r.id] = $true
        $recipient = @{id=$r.id;fingerprint=[string]$r.fingerprint}
        if ($null -ne $r.seat) {
            if ($r.id -ceq 'board' -or $r.seat -isnot [string] -or $seats.Name -cnotcontains $r.seat) {
                throw 'Некоректне робоче місце.'
            }
            $recipient.seat = $r.seat
        }
        $recipient
    })
    if ($null -ne $value.attention_recipients) {
        $selection = $value.attention_recipients
        if ($selection -isnot [array] -or $selection.Count -gt 64 -or
            ($selection.Count -and !$seenIds['board'])) { throw 'Некоректний список отримувачів сповіщення про табло.' }
        $noticeIds = @{}
        $draft.attention_recipients = @(foreach ($r in $selection) {
            if ($r.id -isnot [string] -or $r.id -cnotmatch '\A[0-9A-F]{8}\z' -or $noticeIds[$r.id] -or
                !(Test-PeerFingerprint $r.fingerprint)) { throw 'Некоректний отримувач сповіщення про табло.' }
            $noticeIds[$r.id] = $true
            @{id=$r.id;fingerprint=$r.fingerprint}
        })
    }
    if ($value.conversation_id) {
        if ($value.conversation_id -isnot [string] -or $value.conversation_id -cnotmatch '\A(?:all|board|[0-9A-F]{8})\z') {
            throw 'Некоректна розмова.'
        }
        $draft.conversation_id = $value.conversation_id
    }
    if ($null -ne $value.attachment) {
        $f = $value.attachment
        if (!(Test-ChatAttachmentName $f.Name) -or $f.Path -isnot [string] -or
            ($f.Path -and !(Test-ComposerSourcePath $f.Path))) { throw 'Некоректне вкладення.' }
        $draft.attachment = @{Path=$f.Path;Name=$f.Name}
    }
    if ($value.attachments) {
        if ($value.attachments -isnot [array] -or $value.attachments.Count -gt 512) { throw 'Некоректний список вкладень.' }
        $draft.attachments = @(foreach ($f in $value.attachments) {
            if (!(Test-ChatAttachmentName $f.Name) -or $f.Path -isnot [string] -or !(Test-ComposerSourcePath $f.Path) -or
                $f.Kind -cnotin 'file','folder') { throw 'Некоректне вкладення.' }
            @{Path=$f.Path;Name=$f.Name;Kind=$f.Kind}
        })
    }
    foreach ($key in 'recovered_id','delivery_id') {
        if ($value.$key) { Assert-WpfUuid $value.$key; $draft[$key]=$value.$key }
    }
    $draft
}

function Test-WpfPeerRead($messageId,$target) {
    if (!$messageId -or $messageId -cnotmatch $chatUuid -or $target.state -cne 'delivered' -or
        $target.id -cnotmatch '\A[0-9A-F]{8}\z' -or !(Test-PeerFingerprint $target.pin)) { return $false }
    $path = [IO.Path]::Combine($MailboxRoot,"peer-read/$messageId/$($target.id).json")
    if (![IO.File]::Exists($path)) { return $false }
    try {
        $receipt = Read-JournalObject $path 2048
        $when = [DateTimeOffset]::MinValue
        return $receipt.messageId -is [string] -and $receipt.readerId -is [string] -and $receipt.readerPin -is [string] -and
            $receipt.messageId -ceq $messageId -and $receipt.readerId -ceq $target.id -and
            $receipt.readerPin -ceq $target.pin -and [DateTimeOffset]::TryParse([string]$receipt.readAtUtc,[ref]$when)
    } catch { return $false }
}

# Only reference-based file deliveries have a cancellable worker per peer.
function Test-WpfCancelableTransfer($record,$target) {
    $record.id -is [string] -and $record.id -cmatch $chatUuid -and
        $record.items -is [array] -and $record.items.Count -gt 0 -and
        $target.id -is [string] -and $target.id -cmatch '\A[0-9A-F]{8}\z' -and
        $target.state -is [string] -and $target.state -ceq 'pending' -and
        $target.file_phase -cnotin 'cancelled','canceled','failed'
}

function Set-WpfAirDropPause($id,$peer,[bool]$pause) {
    Assert-WpfUuid $id
    if ($peer -isnot [string] -or $peer -cnotmatch '\A[0-9A-F]{8}\z') { throw 'Некоректний отримувач.' }
    try { $record = Read-ChatObject (Join-Path $MailboxRoot "deliveries/$id.json") 2MB }
    catch { throw 'Не вдалося прочитати дані передачі.' }
    $targets = @($record.targets | Where-Object { $_.id -is [string] -and $_.id -ceq $peer })
    if ($record.id -cne $id -or $targets.Count -ne 1 -or !(Test-WpfCancelableTransfer $record $targets[0]) -or
        ($pause -and $targets[0].file_phase -cin 'saving','receipt')) {
        throw 'Передачу завершено або вона недоступна.'
    }

    # The worker owns the journal. Never race its progress/receipt writes.
    $marker = [IO.Path]::Combine($MailboxRoot,"airdrop-pause-$id-$peer")
    Assert-AgentPlainPath $marker
    if ($pause) {
        try { [IO.File]::Open($marker,'CreateNew','Write','Read').Dispose() }
        catch [IO.IOException] { if (![IO.File]::Exists($marker)) { throw } }
    } else {
        [IO.File]::Delete($marker)
    }
    if ($script:wpfHistory -and $script:wpfHistory.root -ceq $MailboxRoot) {
        $script:wpfHistory.versions.Remove($id)
    }
}

function Get-WpfTransferPhase($id,$peer,$phase) {
    if ($id -is [string] -and $id -cmatch $chatUuid -and $peer -is [string] -and $peer -cmatch '\A[0-9A-F]{8}\z') {
        if ([IO.File]::Exists([IO.Path]::Combine($MailboxRoot,"airdrop-pause-$id-$peer"))) { return 'paused' }
        if ($phase -ceq 'paused') { return 'waiting' }
    }
    $phase
}

function Get-WpfTargetRows($record) {
    $retrySource = $null
    foreach ($t in $record.targets) {
        $canCancel = $record.items -and (Test-WpfCancelableTransfer $record $t)
        $phase = if ($canCancel) { Get-WpfTransferPhase $record.id $t.id $t.file_phase } else { $t.file_phase }
        $retryable = $phase -cne 'paused' -and $record.digest -and $record.id -cmatch $chatUuid -and (Test-ChatRetryState $t)
        if ($retryable -and $null -eq $retrySource) {
            $retrySource = [IO.File]::Exists([IO.Path]::Combine($MailboxRoot,"outbox/$($record.id).json")) -or
                [IO.File]::Exists([IO.Path]::Combine($MailboxRoot,"failed/$($record.id).json"))
        }
        @{id=$t.id;name=$(if ($t.name) {$t.name} else {$t.id});state=$t.state;read=(Test-WpfPeerRead $record.id $t);file_bytes=[long]$t.file_bytes
          file_total=$t.file_total;bytes_per_second=$(if ($phase -ceq 'paused') { 0.0 } else { [double]$t.bytes_per_second })
          can_cancel=$canCancel;can_pause=($canCancel -and $phase -cnotin 'saving','receipt','paused');text_error=$t.text_error
          file_error=$t.file_error;file_phase=$phase;can_retry=[bool]($retryable -and $retrySource)}
    }
}

function Get-WpfDelivery($id) {
    Assert-WpfUuid $id
    $path = Join-Path $MailboxRoot "deliveries/$id.json"
    if (![IO.File]::Exists($path)) {
        foreach ($folder in 'outbox','failed','recovered') {
            $path = Join-Path $MailboxRoot "$folder/$id.json"
            if (![IO.File]::Exists($path)) { continue }
            $envelope = Read-ChatObject $path 2MB
            if ($envelope.id -cne $id) { break }
            $state = if ($folder -eq 'outbox') { 'pending' } else { 'uncertain' }
            return @{id=$id;targets=@(foreach ($r in $envelope.recipient_ids) {
                @{id=$r;name=$r;state=$state;file_total=$envelope.attachment.size;file_bytes=0;can_retry=$false}
            })}
        }
        throw 'Невідома доставка.'
    }
    $record = Read-ChatObject $path 2MB
    if ($record.id -cne $id) { throw 'Невідома доставка.' }
    @{id=$id;targets=@(Get-WpfTargetRows $record)}
}

function Read-WpfDraft {
    $path = Join-Path $MailboxRoot 'composer-draft.json'
    Assert-AgentPlainPath $path
    if (![IO.File]::Exists($path)) { return (New-WpfDraft) }
    if ([IO.FileInfo]::new($path).Length -gt 2MB) { throw 'Некоректна чернетка.' }
    $raw = Read-ChatJson $path
    if ($raw.version -ne 1) { throw 'Невідома версія чернетки.' }
    $draft = ConvertTo-WpfDraft $raw
    if ($raw.sending_id) {
        Assert-WpfUuid $raw.sending_id
        foreach ($folder in 'outbox','deliveries','failed') {
            if ([IO.File]::Exists((Join-Path $MailboxRoot "$folder/$($raw.sending_id).json"))) {
                if ($draft.recovered_id) { Complete-LegacyDraftRecovery $draft.recovered_id }
                [IO.File]::Delete($path)
                $draft = New-WpfDraft
                $draft.delivery_id = $raw.sending_id
                return $draft
            }
        }
    }
    if ($draft.recovered_id) {
        $origin = $draft.recovered_id
        $journal = Join-Path $MailboxRoot "deliveries/$origin.json"
        if ([IO.File]::Exists($journal)) {
            $record = Read-ChatObject $journal 2MB
            if ($record.id -ceq $origin -and $record.digest) {
                $draft.delivery_id = $origin
                $draft.recovered_id = $null
                $draft.recipients = @()
                $draft.attention_recipients = @()
                $original = $record
                if ($record.text -isnot [string]) {
                    foreach ($folder in 'failed','outbox') {
                        $source = Join-Path $MailboxRoot "$folder/$origin.json"
                        if ([IO.File]::Exists($source)) { $original = Read-ChatObject $source 2MB; break }
                    }
                }
                $name = if ($original.attachment_name) { $original.attachment_name } else { $original.attachment.name }
                $sameFile = !$draft.attachments -and !$draft.attachment -and !$name
                if ($name -and $draft.attachment) {
                    $sameFile = $name -ceq $draft.attachment.Name -and
                        $draft.attachment.Path -ieq (Join-Path $MailboxRoot "outgoing-attachments/$origin.bin")
                }
                if ($sameFile -and $original.text -is [string] -and $draft.text.Replace([Environment]::NewLine,[string][char]10) -ceq $original.text) {
                    $draft.text=''; $draft.attachment=$null
                }
            }
        }
        if ($draft.recovered_id -and ![IO.File]::Exists((Join-Path $MailboxRoot "failed/$origin.json"))) {
            $draft.recovered_id=$null; $draft.recipients=@(); $draft.attention_recipients=@()
        }
    }
    $draft
}

function Get-WpfRecovery([string]$id) {
    if ($id) { Assert-WpfUuid $id }
    $draft = Read-WpfDraft
    if ($draft.text -or $draft.attachment -or $draft.attachments) { throw 'Спершу завершіть поточну чернетку.' }
    foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $MailboxRoot failed) -Filter '*.json' -File | Sort-Object LastWriteTimeUtc)) {
        if ($file.BaseName -cnotmatch $chatUuid -or ($id -and $id -cne $file.BaseName)) { continue }
        $msg = Read-ChatObject $file.FullName 2MB
        if ($msg.id -cne $file.BaseName -or $msg.text -isnot [string]) { continue }
        $draft = New-WpfDraft
        $draft.delivery_id = $msg.id
        $journal = Join-Path $MailboxRoot "deliveries/$($msg.id).json"
        if ([IO.File]::Exists($journal) -and (Read-ChatObject $journal 2MB).digest) {
            if ($id) { throw 'Скористайтеся повтором для окремого отримувача.' }
            return $draft
        }
        $draft.recovered_id = $msg.id
        $draft.text = $msg.text
        $draft.board_sound = Get-ChatBoardSound $msg.board_sound
        if ($msg.sources) { $draft.attachments = @($msg.sources) }
        if ($msg.attachment) {
            $draft.attachment = @{Name=$msg.attachment.name;Path=[string](Get-ChatAttachmentPath $MailboxRoot $msg.id $msg.attachment)}
        }
        Write-ChatObject (Join-Path $MailboxRoot 'composer-draft.json') $draft
        return $draft
    }
    if ($id) { throw 'Повідомлення недоступне для відновлення.' }
    return $draft
}

# Stage with the existing envelope writers. The worker sees the outbox rename
# only after the selected peer pins and the exact payload are durable.
function Complete-WpfPublication($stage,$id) {
    Assert-WpfUuid $id
    $ready = Join-Path $stage "$id.ready"
    $envelope = Join-Path $stage "outbox/$id.json"
    $journal = Join-Path $MailboxRoot "deliveries/$id.json"
    $outbox = Join-Path $MailboxRoot "outbox/$id.json"
    $bytes = Join-Path $stage "outgoing-attachments/$id.bin"
    $dest = Join-Path $MailboxRoot "outgoing-attachments/$id.bin"
    foreach ($p in $ready,$envelope,$journal,$outbox,$bytes,$dest) { Assert-AgentPlainPath $p }
    if ([IO.File]::Exists($envelope)) {
        $msg = Read-ChatObject $envelope 2MB
        $record = Read-ChatObject $ready 2MB
        if ($msg.id -cne $id -or $record.id -cne $id -or $record.digest -cne (Get-ChatDraftDigest $msg) -or
            $msg.recipient_ids -isnot [array] -or !$msg.recipient_ids.Count -or $record.targets -isnot [array] -or
            ($record.targets.id -join ',') -cne ($msg.recipient_ids -join ',')) { throw 'Пошкоджено запис доставки.' }
        foreach ($target in $record.targets) {
            if ($target.state -cne 'pending' -or ($target.id -cne 'board' -and !(Test-PeerFingerprint $target.pin))) {
                throw 'Пошкоджено запис доставки.'
            }
        }
        # A crash can follow journal publication but precede the outbox rename.
        # Never revive an old delivery or replace its pinned recipients.
        if ([IO.File]::Exists($outbox) -or [IO.File]::Exists((Join-Path $MailboxRoot "failed/$id.json")) -or
            [IO.File]::Exists((Join-Path $MailboxRoot "recovered/$id.json"))) { throw 'Повідомлення вже оброблено.' }
        if ([IO.File]::Exists($journal)) {
            $existing = Read-ChatObject $journal 2MB
            if ((ConvertTo-Json $existing -Depth 5 -Compress) -cne (ConvertTo-Json $record -Depth 5 -Compress)) {
                throw 'Запис доставки змінився.'
            }
        }
        if ($msg.attachment) {
            if ([IO.File]::Exists($bytes)) { [IO.File]::Move($bytes,$dest) }
            if (!(Get-ChatAttachmentPath $MailboxRoot $id $msg.attachment)) { throw 'Файл у черзі недоступний.' }
        }
        if (![IO.File]::Exists($journal)) { Write-ChatObject $journal $record }
        [IO.File]::Move($envelope,$outbox)
    }
    [IO.File]::Delete($ready)
}

function Open-WpfWriterLock($stage) {
    $lockPath = Join-Path $stage 'writer.lock'
    Assert-AgentPlainPath $lockPath
    [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
}

function Sync-WpfPublications($stage,[switch]$ReadyOnly) {
    # Caller holds the per-mailbox writer lock. A ready record is the commit
    # point. Leftovers before it are private copies and can be discarded.
    $deferred = @{}
    foreach ($file in [IO.Directory]::EnumerateFiles($stage,'*.ready')) {
        $id = [IO.Path]::GetFileNameWithoutExtension($file)
        if ($id -cnotmatch $chatUuid -or [IO.Path]::GetFileName($file) -cne "$id.ready") { continue }
        try { Complete-WpfPublication $stage $id }
        catch {
            # A damaged or temporarily locked commit must neither prevent other
            # conversations from opening nor lose its files in orphan cleanup.
            $deferred[$id] = $true
            Write-Verbose "Deferred committed publication $id : $_"
        }
    }
    if ($ReadyOnly) { return }
    foreach ($folder in 'outbox','outgoing-attachments') {
        $dir = Join-Path $stage $folder
        Assert-AgentPlainPath $dir
        if (![IO.Directory]::Exists($dir)) { continue }
        foreach ($file in [IO.Directory]::EnumerateFiles($dir)) {
            $fileId = [IO.Path]::GetFileNameWithoutExtension($file)
            if ($fileId -cmatch $chatUuid -and !$deferred[$fileId]) {
                Assert-AgentPlainPath $file
                [IO.File]::Delete($file)
            }
        }
    }
}

function Send-WpfEnvelope($draft,$stage,$replyTo,[switch]$AirDrop) {
    $id = [guid]::NewGuid().ToString()
    $ids = [string[]]@($draft.recipients | ForEach-Object { $_.id })
    # UUIDv8 subtype like the broadcast marker. Older clients see a normal
    # file message, newer clients can distinguish an AirDrop photo from inline media.
    if ($AirDrop) { $id = $id.Remove(14,4).Insert(14,'8ad0') }
    if ($draft.conversation_id -ceq 'all') { $id = $id.Remove(14,4).Insert(14,'8a11') }
    elseif ($draft.conversation_id -and $draft.conversation_id -cne (Get-WpfConversationId $id $ids)) {
        throw 'Перевірте отримувачів розмови.'
    }
    if (!$ids.Count) { throw 'Оберіть отримувача.' }
    foreach ($folder in 'outbox','deliveries','outgoing-attachments') {
        $dir = Join-Path $MailboxRoot $folder
        Assert-AgentPlainPath $dir
        [void][IO.Directory]::CreateDirectory($dir)
    }
    if (@([IO.Directory]::EnumerateFiles((Join-Path $MailboxRoot 'outbox'),'*.json') | Select-Object -First 32).Count -ge 32) {
        throw 'Чергу заповнено. Спробуйте пізніше.'
    }
    if ($draft.recovered_id) {
        $origin = $draft.recovered_id
        $message = Read-ChatObject (Join-Path $MailboxRoot "failed/$origin.json") 2MB
        if ($message.id -cne $origin) { throw 'Невідоме джерело чернетки.' }
        $path = Join-Path $MailboxRoot "deliveries/$origin.json"
        if ([IO.File]::Exists($path)) {
            $rec = Read-ChatObject $path 2MB
            if ($rec.digest -or @($rec.targets | Where-Object { $_.state -ceq 'delivered' -and $ids -ccontains $_.id }).Count) {
                throw 'Скористайтеся повтором для окремого отримувача.'
            }
        }
    }
    $prep = Join-Path $stage outbox
    Assert-AgentPlainPath $prep
    [void][IO.Directory]::CreateDirectory($prep)
    $snapshot = Join-Path $MailboxRoot 'composer-draft.json'
    if (!$replyTo -and !$AirDrop) {
        $draft.sending_id = $id
        Write-ChatObject $snapshot $draft
    }
    $selection = @($draft.attachments | Where-Object {$_})
    if (!$selection.Count -and $draft.attachment) {
        $selection = @(@{Path=$draft.attachment.Path;Name=$draft.attachment.Name;Kind='file'})
    }
    # Legacy recovery owns a staged UUID file. Copy that private payload through
    # its existing recovery path before retiring the old failed envelope.
    $legacyRecovery = $draft.recovered_id -and $selection.Count -eq 1 -and
        $selection[0].Path -ieq (Join-Path $MailboxRoot "outgoing-attachments/$($draft.recovered_id).bin") -and
        $message.attachment -and $selection[0].Name -ceq $message.attachment.name
    if ($selection.Count -and !$legacyRecovery) {
        if ($ids -ccontains 'board') { throw 'Для вкладень оберіть лише ПК.' }
        $body = $draft.text.Replace([Environment]::NewLine,[string][char]10)
        if ([string]::IsNullOrWhiteSpace($body)) { $body = '' }
        if ($body.Length -and !(Test-ChatText $body)) { throw 'Перевірте текст повідомлення.' }
        $sources = @(New-ChatSourceReferences $MailboxRoot $selection)
        Write-ChatObject (Join-Path $prep "$id.json") @{id=$id;recipient_ids=$ids;text=$body;sources=$sources}
    } elseif ($legacyRecovery) {
        $body = if ([string]::IsNullOrWhiteSpace($draft.text)) { '' } else { $draft.text }
        $null = New-ChatAttachmentDraft $stage $ids $body $selection[0].Path $selection[0].Name $id
    } else {
        & { param($MailboxRoot) $null = Write-ChatOutgoingEnvelope $ids $draft.text $id $draft.board_sound } $stage
    }
    # Resolve again after a potentially slow attachment copy. Pin the journal
    # so later enrollment changes cannot redirect an already queued message.
    $bindings = @{}
    if ($replyTo) {
        $source = Get-WpfIncoming $replyTo
        if (!(Test-WpfReplySender $source) -or $source.sender_id -cne $ids[0] -or
            $source.sender_fingerprint -cne $draft.recipients[0].fingerprint) { throw "Прив’язка відправника змінилася." }
        $bindings[$ids[0]] = @{fingerprint=$source.sender_fingerprint;name=$source.sender_name}
        $client = (Get-TrustRoster).self_id
    } else {
        $map = Get-WpfSeatRoster
        $client = $map.self_id
        foreach ($r in $draft.recipients) {
            $eligible = if ($r.seat) { $map.map_seats | Where-Object name -ceq $r.seat } else { $map.seats }
            $match = @($eligible | Where-Object { $_.enabled -and $_.id -ceq $r.id -and $_.fingerprint -ceq $r.fingerprint })
            if ($match.Count -ne 1) { throw 'Перевірте вибір отримувачів.' }
            if ($AirDrop) {
                if ($r.id -ceq $client -or !$r.seat -or $map.activity_expires_ms -le [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) {
                    throw 'Оновіть список отримувачів і перевірте вибрані столи.'
                }
                if ($match[0].transfer_status -ceq 'blocked') { throw 'Отримувач тимчасово не приймає файли.' }
                if ($draft.ContainsKey('automatic') -and $draft.automatic -and $match[0].transfer_status -cne 'ready') {
                    throw "Зв’язок змінився. Перевірте отримувача."
                }
                $offline = $match[0].transfer_status -ceq 'offline'
                if ($offline -and !$draft.queue_offline) {
                    throw 'Отримувач поза мережею. Дозвольте додати файли до черги.'
                }
                if ($draft.ContainsKey('offline_ids') -and $offline -ne $draft.offline_ids.ContainsKey($r.id)) {
                    throw 'Список отримувачів поза мережею змінився. Підтвердьте передачу ще раз.'
                }
            }
            $bindings[$r.id] = $match[0]
        }
    }
    $msg = Read-ChatObject (Join-Path $prep "$id.json") 2MB
    $endpoint = if ($ids -ccontains 'board') { Get-WpfControllerEndpoint }
    $record = New-ChatDelivery @{Client=$client;Bindings=$bindings;Endpoint=$endpoint} $msg $false
    if ($draft.attention_recipients.Count) {
        if ($map.activity_expires_ms -le [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) { throw 'Оновіть список отримувачів.' }
        $noticeIds = @(foreach ($r in $draft.attention_recipients) {
            $match = @($map.seats | Where-Object { $_.enabled -and $_.id -ceq $r.id -and $_.fingerprint -ceq $r.fingerprint })
            if ($r.id -ceq $client -or $match.Count -ne 1) { throw 'Перевірте отримувачів сповіщення про табло.' }
            $bindings[$r.id] = $match[0]
            $r.id
        })
        $notice = @{id=[guid]::NewGuid().ToString();recipient_ids=$noticeIds;text=(Get-ChatBoardNoticeText)}
        $delivery = New-ChatDelivery @{Client=$client;Bindings=$bindings} $notice $false
        $record | Add-Member NoteProperty attention @{id=$delivery.id;targets=$delivery.targets}
    }
    $now = [DateTimeOffset]::UtcNow
    $record.queued = $now.ToUnixTimeSeconds()
    $record | Add-Member NoteProperty queued_ms $now.ToUnixTimeMilliseconds()
    foreach ($target in $record.targets) {
        if ($msg.attachment) { $target | Add-Member NoteProperty file_total ([long]$msg.attachment.size) }
    }
    Write-ChatObject (Join-Path $stage "$id.ready") $record
    Complete-WpfPublication $stage $id
    # Once committed, cleanup failures must not invite a second send. Load
    # recognizes sending_id and finishes legacy recovery after a restart.
    if (!$replyTo -and !$AirDrop) {
        try {
            if ($draft.recovered_id) { Complete-LegacyDraftRecovery $draft.recovered_id }
            [IO.File]::Delete($snapshot)
        } catch {}
    }
    @{id=$id}
}

function Get-WpfPeers {
    Assert-AgentPlainPath (Join-Path $MailboxRoot 'roster.json')
    $roster = Get-TrustRoster
    $listed = @{}
    $replacements = @($roster.replacements | Where-Object { Test-CanReplacePeer $roster $_ })
    $list = @(foreach ($peer in ($replacements + @($roster.candidates) + @($roster.agents))) {
        if (!(Test-PeerIdentity $peer) -or $peer.id -ceq $roster.self_id) { continue }
        $replace = Test-CanReplacePeer $roster $peer
        if (!$replace -and $replacements.id -ccontains $peer.id) { continue }
        $key = "$($peer.id)/$($peer.fingerprint)"
        if ($listed.ContainsKey($key)) { continue }
        $listed[$key] = $true
        $approve = $replace -or (Test-CanApprovePeer $roster $peer)
        $trusted = (Test-WpfBoundPeer $peer) -and !(Test-CandidateConflict $roster $peer)
        $code = if ($approve -or $trusted) { Get-PeerComparisonCode $roster.self_fingerprint $peer.fingerprint }
        $row = @{id=$peer.id;name=$peer.name;fingerprint=$peer.fingerprint;code=[string]$code;can_approve=$approve;trusted=$trusted}
        if ($replace) { $row.old_fingerprint = $peer.old_fingerprint }
        $row
    })
    @{self_id=$roster.self_id;self_fingerprint=$roster.self_fingerprint;candidates=$list}
}

function Get-WpfGiphyOwner {
    $roster = Get-TrustRoster
    if ($roster.self_id -cne $script:ChatGiphyOwnerId -or $roster.self_fingerprint -cne $script:ChatGiphyOwnerPin) { return }
    $roster
}

function Get-WpfGiphyRecipients($roster) {
    # This installation's office seats, excluding unrecognized automatic LAN enrollments.
    $officeIds = '54428106','885277C6','BD1A6B88','D38DCDD7','ED84A688'
    foreach ($id in $officeIds) {
        $rows = @($roster.agents | Where-Object id -CEQ $id)
        if ($rows.Count -eq 1 -and $rows[0].trusted -eq $true -and !$rows[0].key_changed -and (Test-BindingMatches $rows[0])) {
            "$id/$($rows[0].fingerprint)"
        }
    }
}

function Save-WpfGiphyConfig([string]$ProtectedKey,[switch]$Clear) {
    $owner = Get-WpfGiphyOwner
    if ($Clear) {
        if (!$owner) { throw 'Спільний ключ налаштовується на керівному ПК.' }
        $config = Read-ChatGiphyConfig $MailboxRoot
        if ($config) { Write-ChatGiphyConfig $MailboxRoot '' ([string[]]@($config.recipients)) }
        return
    }
    if ($ProtectedKey.Length -gt 1024) { throw 'Некоректний формат ключа GIPHY.' }
    Add-Type -AssemblyName System.Security
    $entropy = $chatUtf8.GetBytes('OfficeChat GIPHY LAN v1')
    $bytes = [Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($ProtectedKey),$entropy,'CurrentUser')
    try {
        $key = $chatUtf8.GetString($bytes)
        if (!(Test-ChatGiphyKey $key)) { throw 'Некоректний формат ключа GIPHY.' }
        if ($owner) { Write-ChatGiphyConfig $MailboxRoot $key ([string[]]@(Get-WpfGiphyRecipients $owner)) }
        else { Write-ChatGiphyConfig $MailboxRoot $key -Personal }
    } finally { [Array]::Clear($bytes,0,$bytes.Length) }
}

function Refresh-WpfGiphyRecipients {
    $owner = Get-WpfGiphyOwner
    if (!$owner) { throw 'Спільний ключ налаштовується на керівному ПК.' }
    $config = Read-ChatGiphyConfig $MailboxRoot
    if (!$config -or !(Test-ChatGiphyKey $config.key)) { throw 'Спільний ключ GIPHY ще не налаштовано.' }
    Write-ChatGiphyConfig $MailboxRoot $config.key ([string[]]@(Get-WpfGiphyRecipients $owner))
}

function Get-WpfByteSize($value) {
    if (($value -is [int] -or $value -is [long]) -and $value -ge 0) { return [long]$value }
    return $null
}

function Get-WpfLegacySentSize($id,$name,$record) {
    if (!$name) { return $null }
    $size = Get-WpfByteSize $record.attachment_size
    if ($null -ne $size) { return $size }
    foreach ($target in $record.targets) {
        $size = Get-WpfByteSize $target.file_total
        if ($null -ne $size -and !$record.items) { return $size }
    }
    foreach ($folder in 'outbox','failed','recovered') {
        $path = Join-Path $MailboxRoot "$folder/$id.json"
        if (![IO.File]::Exists($path)) { continue }
        try { $draft = Read-ChatObject $path 2MB } catch { continue }
        if ($draft.id -ceq $id -and $draft.attachment.name -ceq $name) { return (Get-WpfByteSize $draft.attachment.size) }
    }
    return $null
}

function Get-WpfReceivedItems($m) {
    for ($i = 0; $i -lt $m.attachments.Count; $i++) {
        $item = $m.attachments[$i]
        if (Test-ChatAttachmentName $item.name) {
            @{key=[string]$i;size=(Get-WpfByteSize $item.size);kind=$(if ($item.directory) {'directory'} else {'file'});name=$item.name}
        }
    }
}

function Get-WpfOutgoingItemPath([string]$id,[int]$index,[switch]$Preview) {
    Assert-WpfUuid $id
    $record = if ($Preview) { Get-WpfPreviewRecord 'deliveries' $id }
              else { Read-ChatObject (Join-Path $MailboxRoot "deliveries/$id.json") 2MB }
    $sources = $record.local_sources
    if ($record.id -cne $id -or $record.items -isnot [array] -or $sources -isnot [array] -or $index -lt 0 -or $index -ge $sources.Count -or
        $record.items.Count -ne $sources.Count) { throw 'Вкладення недоступне.' }
    $original = @{text=$record.text;recipient_ids=@($record.targets | ForEach-Object id);sources=$sources}
    if (!$record.digest -or $record.digest -cne (Get-ChatDraftDigest $original)) { throw 'Пошкоджено запис доставки.' }
    $source = $sources[$index]
    $item = $record.items[$index]
    $kind = if ($source.Kind -ceq 'folder') { 'directory' } else { 'file' }
    if ($item.name -cne $source.Name -or $item.kind -cne $kind) { throw 'Вкладення недоступне.' }
    $stream = $null
    try {
        if ($Preview) {
            if ($kind -cne 'file' -or !(Test-WpfPreviewImageName $item.name) -or
                !(Test-WpfPreviewImageName ([IO.Path]::GetFileName($source.Path)))) { return }
            # Keep the size stable through clipboard-cache digest verification.
            $stream = Open-WpfPreviewFile $source.Path
        }
        $current = New-ChatSourceReferences $MailboxRoot @($source)
        if ($current.mtime -ne $source.mtime -or $current.size -ne $source.size -or $current.Path -cne $source.Path) {
            throw 'Джерело вкладення змінилося.'
        }
        $current.Path
    } finally { if ($stream) { $stream.Dispose() } }
}

function Test-WpfPreviewImageName($name) {
    (Test-ChatAttachmentName $name) -and [IO.Path]::GetExtension($name) -in '.png','.jpg','.jpeg','.gif','.bmp','.tif','.tiff'
}

function Test-WpfLocalPreviewPath($path) {
    # Inline rendering is automatic. Reject UNC, devices and mapped network drives
    # before asking the existing attachment resolvers to inspect the source.
    if ($path -isnot [string] -or $path -notmatch '\A[A-Za-z]:\\' -or $path.Substring(2).Contains(':') -or
        [IO.Path]::GetFullPath($path) -cne $path) { return $false }
    $part = [IO.Path]::GetPathRoot($path)
    if ([IO.DriveInfo]::new($part).DriveType -notin 'Fixed','Removable','Ram') { return $false }
    foreach ($leaf in $path.Substring($part.Length).Split('\',[StringSplitOptions]::RemoveEmptyEntries)) {
        $part = [IO.Path]::Combine($part,$leaf)
        try { $attributes = [IO.File]::GetAttributes($part) }
        catch [IO.FileNotFoundException] { return $false }
        catch [IO.DirectoryNotFoundException] { return $false }
        if ($attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline)) { throw 'Зображення недоступне.' }
    }
    return $true
}

function Get-WpfPreviewRecord($folder,$id) {
    $path = [IO.Path]::Combine($MailboxRoot,$folder,"$id.json")
    if (Test-WpfLocalPreviewPath $path) {
        $record = Read-ChatObject $path 2MB
        if ($record.id -cne $id) { throw 'Зображення недоступне.' }
        return $record
    }
}

function Open-WpfPreviewFile($path) {
    if (!(Test-WpfLocalPreviewPath $path)) { throw 'Зображення недоступне.' }
    $stream = [IO.File]::Open($path,'Open','Read','Read')
    if (!$stream.Length -or $stream.Length -gt 16MB) {
        $stream.Dispose()
        throw 'Зображення недоступне.'
    }
    return $stream
}

function Get-WpfPreviewDownloads {
    # Reading the known-folder registration does not contact a redirected share.
    $folders = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders')
    try { if ($folders) { $dir = $folders.GetValue('{374DE290-123F-4565-9164-39C4925E467B}') } }
    finally { if ($folders) { $folders.Dispose() } }
    if ($dir) { return $dir }
    [IO.Path]::Combine([Environment]::GetFolderPath('UserProfile'),'Downloads')
}

function Get-WpfLegacySentPreview($id,$record) {
    # The sender staged FILE1 under its UUID. No source path from the envelope
    # is used, even when a draft survives only in the failed/recovered folder.
    if ($record.items -or $record.local_sources) { return }
    foreach ($folder in 'outbox','failed','recovered') {
        $draft = Get-WpfPreviewRecord $folder $id
        if ($draft) { break }
    }
    if ($draft) {
        if ($draft.sources -or !(Test-ChatAttachmentDescriptor $draft.attachment) -or
            !(Test-WpfPreviewImageName $draft.attachment.name) -or
            ($record.attachment_name -and $record.attachment_name -cne $draft.attachment.name) -or
            ($record.digest -and $record.digest -cne (Get-ChatDraftDigest $draft))) { return }
    } elseif (!$record.digest -or !(Test-WpfPreviewImageName $record.attachment_name) -or
        $record.text -isnot [string] -or !$record.targets) { return }

    $path = [IO.Path]::Combine($MailboxRoot,'outgoing-attachments',"$id.bin")
    $stream = Open-WpfPreviewFile $path
    try {
        $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($draft) {
            if ($draft.attachment.size -eq $stream.Length -and $draft.attachment.sha256 -ceq $hash) { return $path }
        } else {
            $original = @{recipient_ids=@($record.targets | ForEach-Object id);text=$record.text;attachment=@{
                name=$record.attachment_name;size=$stream.Length;sha256=$hash
            }}
            if ($record.digest -ceq (Get-ChatDraftDigest $original)) { return $path }
        }
    } finally { $stream.Dispose() }
}

function Get-WpfMediaCopy($item) {
    if (!$item -or $item.directory -or !(Test-ChatAttachmentDescriptor $item) -or
        !(Test-WpfPreviewImageName $item.name) -or $item.size -gt 16MB) { return }
    $ext = [IO.Path]::GetExtension($item.name).ToLowerInvariant()
    $path = [IO.Path]::Combine($MailboxRoot,'received-media',($item.sha256+$ext))
    if (!(Test-WpfLocalPreviewPath $path)) { return }
    $stream = Open-WpfPreviewFile $path
    try {
        if ($stream.Length -eq $item.size -and (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ieq $item.sha256) {
            return $path
        }
    } finally { $stream.Dispose() }
}

# WPF open, copy and drag must resolve the same verified bytes as inline previews.
function Resolve-WpfReceivedFile($item,$path) {
    if (!$item -or $item.directory) { return $path }
    if ($path -and $item.sha256 -cmatch '\A[0-9a-fA-F]{64}\z') {
        try {
            $stream = [IO.File]::Open($path,'Open','Read','Read')
            try {
                if ($stream.Length -eq $item.size -and (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ieq $item.sha256) {
                    return $path
                }
            } finally { $stream.Dispose() }
        } catch [IO.IOException] { } catch [UnauthorizedAccessException] { }
    }
    Get-WpfMediaCopy $item
}

function Get-WpfPreviewPath([string]$rowId,[string]$key) {
    $legacy = $key -ceq 'legacy'
    if (!$legacy) {
        if ($key -cnotmatch '\A(?:0|[1-9][0-9]{0,4})\z') { return }
        $index = [int]$key
    }
    if ($rowId.StartsWith('sent-',[StringComparison]::Ordinal)) {
        $id = $rowId.Substring(5)
        Assert-WpfUuid $id
        if ($legacy) { return Get-WpfLegacySentPreview $id (Get-WpfPreviewRecord 'deliveries' $id) }
        return Get-WpfOutgoingItemPath $id $index -Preview
    }

    Assert-WpfUuid $rowId
    $m = Get-WpfPreviewRecord 'seen' $rowId
    if (!$m) {
        try { $m = Get-WpfPreviewRecord 'inbox' $rowId }
        catch [IO.FileNotFoundException] { $m = $null }
    }
    if (!$m) { $m = Get-WpfPreviewRecord 'seen' $rowId }
    if ($m.sender_name -isnot [string] -or $m.text -isnot [string]) { return }
    if ($legacy) {
        if ($m.attachments) { return }
        $item = $m.attachment
    } else {
        if ($m.attachments -isnot [array] -or $index -ge $m.attachments.Count) { return }
        $item = $m.attachments[$index]
    }
    if ($item.directory -or !(Test-ChatAttachmentDescriptor $item) -or !(Test-WpfPreviewImageName $item.name) -or
        $item.size -gt 16MB) { return }
    try {
        $localDownloads = Get-WpfPreviewDownloads
        if ((Test-WpfLocalPreviewPath $localDownloads) -and (Test-WpfLocalPreviewPath $item.path)) {
            function Get-ChatDownloadsDirectory { $localDownloads }
            $path = if ($legacy) { Get-ChatAttachmentPath $MailboxRoot $rowId $item -Received } else { Get-ChatReceivedItemPath $m $index }
            if (!$path) {
                if ($item.path.StartsWith($localDownloads.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) {
                    return Get-WpfMediaCopy $item
                }
                return
            }
            $stream = Open-WpfPreviewFile $path
            try {
                if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ine $item.sha256) { return Get-WpfMediaCopy $item }
                # Backfill older receipts while the original is still available.
                $ext = [IO.Path]::GetExtension($item.name).ToLowerInvariant()
                $copy = [IO.Path]::Combine($MailboxRoot,'received-media',($item.sha256+$ext))
                if (![IO.File]::Exists($copy)) {
                    try {
                        Initialize-ChatPeerWire
                        [CodexLan.PeerWireV1]::CacheReceivedMedia($MailboxRoot,$path,$item.name,$item.size,$item.sha256)
                    } catch { }
                }
                return $path
            } finally { $stream.Dispose() }
        }
    } catch [IO.IOException] { } catch [UnauthorizedAccessException] { }
    Get-WpfMediaCopy $item
}

# Mailbox writes replace files atomically. A draft, its delivery and its receipts
# form one revision. Keep only current entries in this UI runspace.
$script:wpfHistory = $null
function Get-WpfJournal([switch]$Unsorted) {
    $unread = Get-UnreadJournalIds
    $old = $script:wpfHistory
    if (!$old -or $old.root -cne $MailboxRoot) { $old = @{versions=@{};entries=@{};rows=@{}} }
    $versions = @{}
    $files = [Collections.Generic.List[object]]::new()
    foreach ($folder in 'inbox','seen','recovered','outbox','failed','deliveries') {
        $dir = [IO.DirectoryInfo]::new([IO.Path]::Combine($MailboxRoot,$folder))
        if (!$dir.Exists -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        foreach ($f in $dir.EnumerateFiles('*.json')) {
            $id = [IO.Path]::GetFileNameWithoutExtension($f.Name)
            if ($id -cnotmatch $chatUuid -or ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $f.Length -gt 2MB) { continue }
            $versions[$id] += "/$folder/$($f.Length)/$($f.LastWriteTimeUtc.Ticks)"
            $files.Add($f)
        }
    }
    $receipts = [IO.DirectoryInfo]::new([IO.Path]::Combine($MailboxRoot,'peer-read'))
    if ($receipts.Exists -and !($receipts.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        foreach ($dir in $receipts.EnumerateDirectories()) {
            if ($versions.ContainsKey($dir.Name)) { $versions[$dir.Name] += "/read/$($dir.LastWriteTimeUtc.Ticks)" }
        }
    }
    $dirty = @{}
    foreach ($id in $versions.Keys) {
        if ($versions[$id] -cne $old.versions[$id]) { $dirty[$id]=$true }
    }
    $entries = @{}
    foreach ($key in $old.entries.Keys) {
        $id = $key.Replace('sent-','')
        if ($versions.ContainsKey($id) -and !$dirty[$id]) { $entries[$key]=$old.entries[$key] }
    }
    $batch = @{records=@{};failed=@{}}
    if ($dirty.Count) {
        $changed = @(foreach ($f in $files) { if ($dirty.ContainsKey($f.BaseName)) { $f } })
        $updates = Get-JournalEntries $changed $null $batch
        foreach ($key in $updates.Keys) { $entries[$key]=$updates[$key] }
        # Do not cache an unsuccessful parse, including transient file races.
        foreach ($id in $dirty.Keys) {
            if ($batch.failed[$id] -or (!$entries.ContainsKey($id) -and !$entries.ContainsKey("sent-$id"))) { $versions.Remove($id) }
        }
    }
    $rows = @{}
    $messages = foreach ($m in (Resolve-JournalEntries $entries (Get-TrustRoster))) {
        $cached = $old.rows[$m.id]
        if ($cached -and !$dirty[$m.id.Replace('sent-','')] -and $cached.unread -eq $unread.ContainsKey($m.id) -and
            $cached.sender_name -ceq $m.sender_name -and ($cached.peers -join ',') -ceq ($m.peers -join ',') -and
            ($cached.targetNames -join [char]0) -ceq ($m.targetNames -join [char]0)) {
            $rows[$m.id]=$cached
            $cached
            continue
        }
        $outgoing = $m.id.StartsWith('sent-')
        if (!$outgoing -and (Test-ChatBoardNotice $m)) { continue }
        if ($outgoing) {
            for ($index=0; $index -lt $m.targets.Count; $index++) {
                if ($m.targets[$index].state -ceq 'cancelled') { $m.status[$index] = "$($m.targetNames[$index]) — скасовано" }
            }
        }
        $record = $null
        $items = if (!$outgoing) { if ($m.attachments) { Get-WpfReceivedItems $m } } else {
            $deliveryId = $m.id.Substring(5)
            $record = $batch.records[$deliveryId]
            # A roster rename may require a new presentation of an unchanged record.
            if (!$dirty[$deliveryId]) {
                $journal = [IO.Path]::Combine($MailboxRoot,'deliveries',"$deliveryId.json")
                if ([IO.File]::Exists($journal)) { $record = Read-JournalObject $journal 2MB }
            }
            if ($record -and $record.id -ceq $deliveryId) {
                for ($i=0; $i -lt $record.items.Count; $i++) {
                    $item = $record.items[$i]
                    if ((Test-ChatAttachmentName $item.name) -and $item.kind -cin 'file','directory') {
                        $row = @{name=$item.name;kind=$item.kind;size=(Get-WpfByteSize $item.size)}
                        if ($record.local_sources.Count -eq $record.items.Count -and $record.local_sources[$i].Name -ceq $item.name) {
                            $row.key = [string]$i
                            $source = $record.local_sources[$i]
                            if ($null -eq $row.size -and $item.kind -ceq 'file' -and $source.Kind -ceq 'file') {
                                $row.size = Get-WpfByteSize $source.size
                            }
                        }
                        if ($null -eq $row.size -and $item.kind -ceq 'file' -and $record.items.Count -eq 1) {
                            $row.size = Get-WpfByteSize ($record.targets | Select-Object -First 1).file_total
                        }
                        $row
                    }
                }
            } else { $record = $null }
        }
        $file = !$outgoing -and $null -ne $m.attachment -and (Test-ChatAttachmentDescriptor $m.attachment)
        $rawId = if ($outgoing) { $m.id.Substring(5) } else { $m.id }
        $received = [DateTimeOffset]$m.received
        if ($record -and $record.queued_ms -is [long] -and $record.queued_ms -ge 0) {
            try {
                $precise = [DateTimeOffset]::FromUnixTimeMilliseconds($record.queued_ms)
                if ($precise.ToUnixTimeSeconds() -eq $record.queued) { $received = $precise.ToLocalTime() }
            } catch [ArgumentOutOfRangeException] {}
        }
        $legacySize = $null
        if ($file) { $legacySize = [long]$m.attachment.size }
        if ($outgoing -and $m.attachment_name -and !$items) {
            $legacySize = Get-WpfLegacySentSize $rawId $m.attachment_name $record
        }
        $targets = if ($outgoing) {
            if ($record) { Get-WpfTargetRows $record } else { Get-WpfTargetRows @{targets=$m.targets} }
        }
        $recover = $outgoing -and !$record.digest -and [IO.File]::Exists([IO.Path]::Combine($MailboxRoot,"failed/$rawId.json"))
        $row = @{id=$m.id;can_recover=[bool]$recover;conversation_id=$(if (!$outgoing -and (Test-ChatAnonymousText $m.text)) { 'anon' } else { Get-WpfConversationId $rawId $m.peers });outgoing=$outgoing;targets=@(foreach ($value in $targets) { if ($value) { $value } });sender_name=$m.sender_name;text=$m.text;received=$received.ToString('o');received_ms=$received.ToUnixTimeMilliseconds()
          peers=@($m.peers);targetNames=@($m.targetNames);status=@(foreach ($value in $m.status) { if ($value) { $value } })
          missingText=[bool]$m.missingText;unread=$unread.ContainsKey($m.id);has_file=[bool]($file -or (!$outgoing -and $items));items=@(foreach ($value in $items) { if ($value) { $value } })
          attachment_size=$legacySize;attachment_name=$(if ($outgoing) {$m.attachment_name} elseif ($file) {$m.attachment.name})}
        $rows[$m.id]=$row
        $row
    }
    $script:wpfHistory = @{root=$MailboxRoot;versions=$versions;entries=$entries;rows=$rows;token=[guid]::NewGuid().ToString('N')}
    if ($Unsorted) { return @{messages=@($messages)} }
    @{messages=@($messages | Sort-Object { $_.received_ms },{ $_.id })}
}

function New-WpfConversationRow($id,$name,$recipients) {
    @{id=$id;name=$name;kind=$(if ($id -ceq 'all') {'group'} elseif ($id -ceq 'anon') {'anonymous'} else {'direct'})
      recipient_ids=@($recipients);last_message=0L;unread=0;color=(Get-WpfConversationColor $id)}
}

function Get-WpfSavedConversations {
    $dir = Join-Path $MailboxRoot 'conversations'
    Assert-AgentPlainPath $dir
    if (![IO.Directory]::Exists($dir)) { return }
    foreach ($file in [IO.Directory]::EnumerateFiles($dir,'*.json')) {
        $id = [IO.Path]::GetFileNameWithoutExtension($file)
        if ($id -cnotmatch '\A(?:all|board|[0-9A-F]{8})\z') { continue }
        try { $saved = Read-ChatObject $file } catch { continue }
        if ($id -ceq $saved.id -and $saved.name -is [string]) {
            New-WpfConversationRow $id $saved.name @($saved.recipient_ids)
        }
    }
}

function Save-WpfConversation([string]$selection) {
    if (!$selection -or $selection.Length -gt 256) { throw 'Некоректна розмова.' }
    $roster = Get-WpfSeatRoster
    if ($selection -ceq 'all') {
        $id = 'all'
        $ids = @($roster.seats | Where-Object { $_.enabled -and $_.id -cne 'board' } | ForEach-Object id)
    } else {
        if (!$selection.TrimStart().StartsWith('[')) { throw 'Некоректна розмова.' }
        $ids = @(ConvertFrom-Json -InputObject $selection | ForEach-Object { $_ })
        if (!$ids.Count -or $ids.Count -gt 13) { throw 'Некоректна розмова.' }
        $unique = @{}
        foreach ($target in $ids) {
            if ($target -isnot [string] -or $target -cnotmatch '\A(?:board|[0-9A-F]{8})\z' -or
                $target -ceq $roster.self_id -or $unique.ContainsKey($target) -or $roster.seats.id -cnotcontains $target) {
                throw 'Невідомий отримувач.'
            }
            $unique[$target] = $true
        }
        $id = Get-WpfConversationId '' $ids
    }
    $name = if ($id -ceq 'all') { 'Усі' } else { ($roster.seats | Where-Object id -ceq $id).name }
    $dir = Join-Path $MailboxRoot 'conversations'
    Assert-AgentPlainPath $dir
    [void][IO.Directory]::CreateDirectory($dir)
    Write-ChatObject (Join-Path $dir "$id.json") (New-WpfConversationRow $id $name $ids)
    @{id=$id}
}

function Get-WpfConversationSnapshot($since) {
    $previous = $script:wpfHistory
    $roster = Get-WpfSeatRoster
    $threads = @{}
    foreach ($saved in (Get-WpfSavedConversations)) { $threads[$saved.id] = $saved }
    $ids = @($roster.seats | Where-Object { $_.enabled -and $_.id -cne 'board' } | ForEach-Object id)
    $threads['all'] = New-WpfConversationRow 'all' 'Усі' $ids
    foreach ($seat in $roster.seats) {
        if ($seat.id -and $seat.id -cne $roster.self_id) {
            $threads[$seat.id] = New-WpfConversationRow $seat.id $seat.name @($seat.id)
        }
    }
    $delta = $since -and $previous -and $previous.root -ceq $MailboxRoot -and $previous.token -ceq $since
    $messages = (Get-WpfJournal -Unsorted:$delta).messages
    # Listed only once something arrived anonymously; it can be read but never written to.
    if (@($messages | Where-Object conversation_id -ceq 'anon').Count) { $threads['anon'] = New-WpfConversationRow 'anon' 'Анонімні повідомлення' @() }
    $unread = 0
    foreach ($m in $messages) {
        $id = $m.conversation_id
        if (!$threads.ContainsKey($id)) {
            $name = if ($m.outgoing) { $m.targetNames[0] } else { $m.sender_name }
            $threads[$id] = New-WpfConversationRow $id $name @($id)
        }
        $threads[$id].last_message = [Math]::Max([long]$threads[$id].last_message,[long]$m.received_ms)
        if ($m.unread -and !$m.outgoing) { $threads[$id].unread++; $unread++ }
    }
    $removed = @()
    if ($delta) {
        $messages = @(foreach ($row in $messages) {
            if (![object]::ReferenceEquals($previous.rows[$row.id],$row)) { $row }
        })
        $removed = @(foreach ($key in $previous.rows.Keys) {
            if (!$script:wpfHistory.rows.ContainsKey($key)) { @{id=$key} }
        })
    }
    @{revision=$script:wpfHistory.token;delta=[bool]$delta;removed=$removed;messages=$messages;conversations=@($threads.Values | Sort-Object @{Expression={ $_.last_message };Descending=$true},{ $_.id });unread_count=$unread}
}

function Get-WpfNextInbox {
    foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $MailboxRoot inbox) -Filter '*.json' -File | Sort-Object LastWriteTimeUtc,Name)) {
        $id = $file.BaseName
        if ($id -cnotmatch $chatUuid -or [IO.File]::Exists((Join-Path $MailboxRoot "seen/$id.json"))) { continue }
        try { $m = Get-WpfIncoming $id } catch { continue }
        if (Test-ChatBoardNotice $m) {
            return @{message=@{id=$id;conversation_id='board';text=$m.text;can_reply=$false;has_file=$false;items=@()}}
        }
        $hasFile = Test-ChatAttachmentDescriptor $m.attachment
        return @{message=@{id=$id;conversation_id=(Get-WpfConversationId $id @($m.sender_id));sender_name=$m.sender_name
            sender_id=$m.sender_id;sender_fingerprint=$m.sender_fingerprint;airdrop=($id.Substring(14,4) -ceq '8ad0')
            text=$m.text;has_file=[bool]($hasFile -or $m.attachments);items=@(Get-WpfReceivedItems $m)
            attachment_size=$(if ($hasFile) { [long]$m.attachment.size } else { $null });attachment_name=$(if ($hasFile) {$m.attachment.name});can_reply=(Test-WpfReplySender $m)}}
    }
    @{message=$null}
}

function Get-WpfDiagnostic($id,$token,[bool]$probe) {
    $marker = Join-Path $MailboxRoot 'diagnostics-active'
    Assert-AgentPlainPath $marker
    if (![IO.File]::Exists($marker) -or [datetime]::UtcNow.Subtract([IO.File]::GetLastWriteTimeUtc($marker)).TotalSeconds -ge 20) {
        [IO.File]::WriteAllText($marker,'')
    }
    $report = Read-ChatDiagnosticFile (Get-ConnectionDiagnosticsPath)
    if (!$id -and !$probe) { return @{text=(Format-ConnectionDiagnostics $report);can_test=$false} }
    $rows = @((Get-WpfSeatRoster).seats | Where-Object { $_.id -ceq $id -or $_.name -ceq $id })
    if ($rows.Count -ne 1) { throw 'Невідомий ПК.' }
    $row = $rows[0]
    $canTest = $row.enabled -and $row.id -cne 'board' -and (Test-PeerFingerprint $row.fingerprint)
    if ($probe) {
        if (!$canTest) { throw 'Перевірка недоступна.' }
        $value = [guid]::NewGuid().ToString()
        Write-ChatObject (Join-Path $MailboxRoot 'peer-test.json') @{id=$row.id;pin=$row.fingerprint;token=$value}
        $script:wpfProbe = @{token=$value;clock=[Diagnostics.Stopwatch]::StartNew()}
        return @{token=$value}
    }
    $target = @{id=$row.id;name=$row.name;state=$row.status;pin=$row.fingerprint}
    if ($token -and $script:wpfProbe.token -ceq $token) { $target.token=$token; $target.clock=$script:wpfProbe.clock }
    $result = Read-ChatDiagnosticFile (Join-Path $MailboxRoot 'peer-test-result.json')
    @{text=(Format-SeatDiagnostics $target $report $result);can_test=$canTest}
}

# Typing pulses are transient direct-peer hints. Only the peer ID and pinned
# fingerprint cross this boundary, and the LAN agent supplies the receive expiry.
function Test-WpfSignalPeer([string]$id,[string]$fingerprint,[switch]$RequireOnline) {
    if ($id -cnotmatch '\A[0-9A-F]{8}\z' -or !(Test-PeerFingerprint $fingerprint)) { return $false }
    Assert-AgentPlainPath (Join-Path $MailboxRoot 'roster.json')
    $roster = Get-TrustRoster
    if (!$roster -or $id -ceq $roster.self_id -or $fingerprint -ceq $roster.self_fingerprint) { return $false }
    $peers = @($roster.agents | Where-Object id -CEQ $id)
    if ($peers.Count -ne 1) { return $false }
    $peer = $peers[0]
    if ($RequireOnline -and ($peer.online -isnot [bool] -or !$peer.online)) { return $false }
    $peer.trusted -is [bool] -and $peer.trusted -and $peer.fingerprint -ceq $fingerprint -and
        !(Test-CandidateConflict $roster $peer) -and (Test-WpfBoundPeer $peer)
}

# Both callers have already verified the online peer against the local trust binding.
function Read-WpfBoundTypingExpiry([string]$id,[string]$fingerprint) {
    try {
        $path = Join-Path $MailboxRoot "typing/$id.json"
        if (![IO.File]::Exists($path)) { return 0L }
        $pulse = Read-ChatObject $path 2048
        $remaining = [long]$pulse.expires_ms - [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        if ($pulse.id -is [string] -and $pulse.fingerprint -is [string] -and $pulse.expires_ms -is [long] -and
            $pulse.id -ceq $id -and $pulse.fingerprint -ceq $fingerprint -and $remaining -gt 0 -and $remaining -le 6000) {
            return $pulse.expires_ms
        }
    } catch {}
    return 0L
}

function Get-WpfIncomingProgress {
    $path = Join-Path $MailboxRoot 'incoming-progress.json'
    $data = @{transfers=@()}
    if ([IO.File]::Exists($path) -and [IO.File]::GetLastWriteTimeUtc($path) -ge [DateTime]::UtcNow.AddSeconds(-12)) {
        try { $snapshot = Read-ChatObject $path 2MB } catch [IO.FileNotFoundException] { return $data }
        $enabled = @((Get-WpfSeatRoster).seats | Where-Object enabled)
        $data.transfers = @(foreach ($transfer in $snapshot.transfers) {
            if ($transfer.id -isnot [string] -or $transfer.id -cnotmatch $chatUuid -or
                $transfer.sender_id -isnot [string] -or $transfer.sender_id -cnotmatch '\A[0-9A-F]{8}\z' -or $enabled.id -cnotcontains $transfer.sender_id) { continue }
            if ($transfer.anonymous -is [bool] -and $transfer.anonymous) {
                $transfer | Add-Member NoteProperty sender_name 'Анонім' -Force
                $transfer | Add-Member NoteProperty conversation_id 'anon' -Force
            } else {
                $transfer | Add-Member NoteProperty conversation_id (Get-WpfConversationId $transfer.id @($transfer.sender_id)) -Force
            }
            # Support both IPC spellings used by chat clients.
            # Only forward a display name, never a path supplied by a peer.
            $filename = if (Test-ChatAttachmentName $transfer.filename) { $transfer.filename }
                elseif (Test-ChatAttachmentName $transfer.file_name) { $transfer.file_name }
                else { '' }
            $transfer | Add-Member NoteProperty filename $filename -Force
            $transfer | Add-Member NoteProperty file_name $filename -Force
            $transfer
        })
    }
    $data
}

function Invoke-WpfChatAction {
    param([string]$Action,[object[]]$Arguments=@())
    $ErrorActionPreference = 'Stop'
    $lock = $null
    try {
        $arity = @{'composer-roster'=0;'composer-load'=0;'composer-clear'=0;'composer-save'=1;'composer-send'=1;'desk-drop'=1
            'airdrop-pause'=2;'airdrop-resume'=2
            ConversationSnapshot=0;ConversationChanges=1;ConversationEnsure=1;'composer-recover-id'=1;'composer-delivery'=1;'composer-recover'=0;'composer-retry'=2;'composer-cancel'=2;ItemPath=2;ReceiptFiles=3;ImagePreviewPath=2;IncomingProgress=0;Journal=0;InboxNext=0;InboxShown=1
            MarkRead=1;UnreadCount=0;Reply=2;FilePath=1;peers=0;approve=5;'replace-peer'=6;diagnostic=2;probe=1;TypingStart=2;TypingSnapshot=2
            'update-status'=0;'update-check'=0;restart=0;'board-pair'=0;'board-url'=0;'edge-roster'=0
            'giphy-owner'=0;'giphy-save'=1;'giphy-clear'=0;'giphy-refresh'=0}
        if (!$arity.ContainsKey($Action) -or $Arguments.Count -ne $arity[$Action]) { throw 'Некоректна команда або аргументи.' }
        $first = $null; $second = $null
        if ($Arguments.Count -ge 1) { $first = $Arguments[0] }
        if ($Arguments.Count -ge 2) { $second = $Arguments[1] }
        foreach ($arg in $Arguments) {
            if ($null -ne $arg -and $arg -isnot [string]) { throw 'Некоректний тип аргументу.' }
        }
        $data = @{}
        $stage = Join-Path $MailboxRoot 'wpf-pending'
        if ($Action -in 'composer-save','composer-clear','composer-send','desk-drop','composer-load','composer-recover','composer-recover-id','ConversationEnsure','Reply','MarkRead','approve','replace-peer') {
            Assert-AgentPlainPath $stage
            [void][IO.Directory]::CreateDirectory($stage)
            $lock = Open-WpfWriterLock $stage
            if ($Action -ne 'MarkRead') { Sync-WpfPublications $stage }
        }
        switch ($Action) {
            'giphy-owner' { $data = @{allowed=[bool](Get-WpfGiphyOwner)} }
            'giphy-save' { Save-WpfGiphyConfig $first }
            'giphy-clear' { Save-WpfGiphyConfig -Clear }
            'giphy-refresh' { Refresh-WpfGiphyRecipients }
            'composer-roster' { $data = Get-WpfSeatRoster -WithUnread }
            'edge-roster' { $data = Get-WpfSeatRoster }
            'composer-load' { $data = Read-WpfDraft }
            'composer-recover-id' { Assert-WpfUuid $first; $data = Get-WpfRecovery $first }
            'composer-recover' { $data = Get-WpfRecovery }
            'composer-clear' {
                $path = Join-Path $MailboxRoot 'composer-draft.json'
                Assert-AgentPlainPath $path
                [IO.File]::Delete($path)
            }
            'desk-drop' {
                if ($first.Length -gt 1MB) { throw 'Забагато вкладень.' }
                $request = ConvertFrom-Json -InputObject $first
                $drop = ConvertTo-WpfDraft $request
                if (!$drop.recipients.Count -or $drop.conversation_id -cne $drop.recipients[0].id -or
                    !$drop.attachments.Count -or $drop.attachment -or $drop.text -or $drop.recovered_id -or $drop.delivery_id -or
                    ($request.PSObject.Properties['queue_offline'] -and $request.queue_offline -isnot [bool])) {
                    throw 'Оберіть файли й столи отримувачів.'
                }
                foreach ($recipient in $drop.recipients) {
                    if (!$recipient.seat -or $recipient.id -ceq 'board') { throw 'Перевірте вибрані столи.' }
                }
                $drop.queue_offline = [bool]$request.queue_offline
                $drop.automatic = $request.PSObject.Properties['automatic'] -and $request.automatic -eq $true
                if ($drop.automatic -and ($drop.queue_offline -or $drop.recipients.Count -ne 1)) {
                    throw 'Для автоматичного надсилання виберіть один доступний стіл.'
                }
                # Legacy single-desk requests identify the only possible offline peer.
                # For a group the confirmation must name exactly those peers.
                if ($request.PSObject.Properties['offline_ids'] -or $drop.recipients.Count -gt 1) {
                    $confirmed = @{}
                    if ($request.PSObject.Properties['offline_ids']) {
                        if ($request.offline_ids -isnot [array] -or $request.offline_ids.Count -gt $drop.recipients.Count) {
                            throw 'Перевірте список отримувачів поза мережею.'
                        }
                        foreach ($peerId in $request.offline_ids) {
                            if ($peerId -isnot [string] -or $drop.recipients.id -cnotcontains $peerId -or $confirmed.ContainsKey($peerId)) {
                                throw 'Перевірте список отримувачів поза мережею.'
                            }
                            $confirmed[$peerId] = $true
                        }
                    }
                    if ($drop.queue_offline -ne ($confirmed.Count -gt 0)) { throw 'Підтвердьте додавання файлів до черги.' }
                    $drop.offline_ids = $confirmed
                }
                # The first ID identifies the drop target. A subset uses the
                # normal group envelope without the explicit broadcast UUID.
                if ($drop.recipients.Count -gt 1) { $drop.conversation_id = '' }
                $data = Send-WpfEnvelope $drop $stage $null -AirDrop
            }
            { $_ -in 'composer-save','composer-send' } {
                if ($first.Length -gt 1MB) { throw 'Чернетка завелика.' }
                $draft = ConvertTo-WpfDraft (ConvertFrom-Json -InputObject $first)
                if ($Action -eq 'composer-save') { Write-ChatObject (Join-Path $MailboxRoot 'composer-draft.json') $draft }
                else { $data = Send-WpfEnvelope $draft $stage $null }
            }
            'airdrop-pause' { Set-WpfAirDropPause $first $second $true }
            'airdrop-resume' { Set-WpfAirDropPause $first $second $false }
            'composer-delivery' { $data = Get-WpfDelivery $first }
            'composer-retry' { Request-ChatRecipientRetry $MailboxRoot $first $second }
            'composer-cancel' { Request-ChatRecipientCancel $MailboxRoot $first $second }
            'IncomingProgress' { $data = Get-WpfIncomingProgress }
            'ImagePreviewPath' {
                try { $path = Get-WpfPreviewPath $first $second } catch { $path = $null }
                if (!$path) { throw 'Зображення недоступне.' }
                $data = @{path=$path}
            }
            'ReceiptFiles' {
                $m=Get-WpfIncoming $first
                if ($m.sender_id -cne $second -or $m.sender_fingerprint -cne $Arguments[2] -or
                    !$m.attachments.Count -or $m.attachments.Count -gt 512) { throw 'Невірне вкладення.' }
                $paths=@(Get-ChatReceivedItemPath $m 0 -AllItems)
                if ($paths.Count -ne $m.attachments.Count) { throw 'Вкладення недоступне.' }
                $data=@{files=@(for ($i=0;$i -lt $paths.Count;$i++) {
                    $item=$m.attachments[$i]
                    if (!$item.directory -and $item.sha256 -cnotmatch '\A[0-9a-fA-F]{64}\z') { throw 'Невірне вкладення.' }
                    @{path=$paths[$i];name=$item.name;kind=$(if ($item.directory) {'directory'} else {'file'});sha256=$item.sha256}
                })}
            }
            'ItemPath' {
                if ($second -cnotmatch '\A(?:0|[1-9][0-9]{0,4})\z') { throw 'Невідоме вкладення.' }
                if ($first -and $first.StartsWith('sent-',[StringComparison]::Ordinal)) {
                    $data = @{path=(Get-WpfOutgoingItemPath $first.Substring(5) ([int]$second))}
                    break
                }
                $m = Get-WpfIncoming $first
                $path = Get-ChatReceivedItemPath $m ([int]$second)
                if ([int]$second -ge 0 -and [int]$second -lt $m.attachments.Count) { $path = Resolve-WpfReceivedFile $m.attachments[[int]$second] $path }
                if (!$path) { throw 'Вкладення недоступне.' }
                $data = @{path=$path}
            }
            'ConversationEnsure' { $data = Save-WpfConversation $first }
            'ConversationSnapshot' { $data = Get-WpfConversationSnapshot }
            'ConversationChanges' { $data = Get-WpfConversationSnapshot $first }
            'TypingStart' {
                if (Test-WpfSignalPeer $first $second) {
                    Write-ChatObject (Join-Path $MailboxRoot 'typing-outgoing.json') @{
                        id=$first;fingerprint=$second;token=[guid]::NewGuid().ToString()
                        issued_ms=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                    }
                }
            }
            'TypingSnapshot' {
                $expiry = if (Test-WpfSignalPeer $first $second -RequireOnline) { Read-WpfBoundTypingExpiry $first $second } else { 0L }
                $data = @{active=($expiry -gt 0);expires_ms=$expiry}
            }
            'Journal' { $data = Get-WpfJournal }
            'UnreadCount' { $data = @{count=(Get-UnreadJournalIds).Count} }
            'InboxNext' { $data = Get-WpfNextInbox }
            'InboxShown' {
                $m = Get-WpfIncoming $first
                $inbox = Join-Path $MailboxRoot "inbox/$first.json"
                $seen = Join-Path $MailboxRoot "seen/$first.json"
                Assert-AgentPlainPath $seen
                if (![IO.File]::Exists($seen)) {
                    if (!(Test-ChatBoardNotice $m) -and ![IO.File]::Exists((Join-Path $MailboxRoot "read/$first.json"))) {
                        $ticket = Join-Path $MailboxRoot "unread/$first.json"
                        Assert-AgentPlainPath $ticket
                        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($ticket))
                        [IO.File]::WriteAllText($ticket,'')
                    }
                    [IO.File]::Move($inbox,$seen)
                }
            }
            'MarkRead' {
                $message = Get-WpfIncoming $first
                $mark = Join-Path $MailboxRoot "read/$first.json"
                $ticket = Join-Path $MailboxRoot "unread/$first.json"
                Assert-AgentPlainPath $mark
                Assert-AgentPlainPath $ticket
                if (![IO.File]::Exists($mark) -and !(Test-ChatBoardNotice $message) -and (Test-WpfSignalPeer $message.sender_id $message.sender_fingerprint)) {
                    $queue = Join-Path $MailboxRoot "read-outgoing/$first.json"
                    Assert-AgentPlainPath $queue
                    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($queue))
                    if (![IO.File]::Exists($queue)) {
                        $pending = @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($queue)) -Filter '*.json' -File |
                            Where-Object { $_.BaseName -cmatch $chatUuid } | Select-Object -First 256)
                        if ($pending.Count -lt 256) {
                            Write-ChatObject $queue @{messageId=$first;senderId=$message.sender_id;senderPin=$message.sender_fingerprint}
                        }
                    }
                }
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($mark))
                [IO.File]::WriteAllText($mark,'')
                if ([IO.File]::Exists($ticket)) { [IO.File]::Delete($ticket) }
            }
            'Reply' {
                $m = Get-WpfIncoming $first
                if (!(Test-WpfReplySender $m)) { throw "Перевірте прив’язку відправника." }
                $draft = New-WpfDraft
                $draft.text = $second
                $draft.recipients = @(@{id=$m.sender_id;fingerprint=$m.sender_fingerprint})
                $data = Send-WpfEnvelope $draft $stage $first
            }
            'FilePath' {
                $m = Get-WpfIncoming $first
                if ($m.attachments) {
                    $path = Get-ChatReceivedItemPath $m 0
                    $path = Resolve-WpfReceivedFile $m.attachments[0] $path
                    if (!$path) { throw 'Вкладення недоступне.' }
                    $data = @{path=$path}
                    break
                }
                $path = Get-ChatAttachmentPath $MailboxRoot $first $m.attachment -Received
                $path = Resolve-WpfReceivedFile $m.attachment $path
                if (!$path) { throw 'Файл недоступний.' }
                $data = @{path=$path}
            }
            'peers' { $data = Get-WpfPeers }
            { $_ -in 'approve','replace-peer' } {
                $peer = @{id=$first;name=$second;fingerprint=$Arguments[2]}
                if ($_ -eq 'replace-peer') {
                    if (!(Test-PeerFingerprint $Arguments[5])) { throw 'Некоректний попередній відбиток.' }
                    $peer.old_fingerprint = $Arguments[5]
                }
                Assert-AgentPlainPath (Join-Path $MailboxRoot 'roster.json')
                Assert-AgentPlainPath (Get-TrustBindingPath $first)
                Save-VerifiedPeer $peer @{self_id=$Arguments[3];self_fingerprint=$Arguments[4]}
            }
            'diagnostic' { $data = Get-WpfDiagnostic $first $second $false }
            'probe' { $data = Get-WpfDiagnostic $first $null $true }
            'board-url' { $data = @{url=(Get-WpfControllerEndpoint).Base + '/'} }
            'board-pair' {
                $endpoint = Get-WpfControllerEndpoint
                $sha = [Security.Cryptography.SHA256]::Create()
                $key = $null
                try {
                    $hash = $sha.ComputeHash($chatUtf8.GetBytes("$env:COMPUTERNAME-$env:USERNAME"))
                    $client = [BitConverter]::ToString($hash,0,4).Replace('-','')
                    $key = Get-ChatSecret $MailboxRoot $endpoint.Device $client -Create
                    $data = @{client=$client;device=$endpoint.Device;address=$endpoint.Base
                        fingerprint=[BitConverter]::ToString($sha.ComputeHash($key),0,8)
                        key=[BitConverter]::ToString($key).Replace('-','').ToLowerInvariant()}
                } finally {
                    if ($key) { [Array]::Clear($key,0,$key.Length) }
                    $sha.Dispose()
                }
            }
            'update-status' { $data = @{code=(Get-LocalAgentUpdateStatus)} }
            'update-check' { $data = @{code=(Get-LocalAgentUpdateStatus -Request)} }
            'restart' { $data = @{requested=(Request-LocalAgentRestart)} }
        }
        ConvertTo-Json -InputObject @{ok=$true;data=$data} -Depth 10 -Compress
    } catch {
        ConvertTo-Json -InputObject @{ok=$false;error=$_.Exception.GetBaseException().Message} -Compress
    } finally {
        if ($lock) { $lock.Dispose() }
    }
}

# The tray loads this bridge before opening any windows. Finish committed
# renames only, without loading the composer or cleaning uncommitted files.
function Restore-WpfPublications {
    if (!$MailboxRoot) { return }
    $lock = $null
    try {
        $stage = Join-Path $MailboxRoot 'wpf-pending'
        if (![IO.Directory]::Exists($stage)) { return }
        Assert-AgentPlainPath $stage
        $lock = Open-WpfWriterLock $stage
        Sync-WpfPublications $stage -ReadyOnly
    } catch { Write-Verbose "Deferred startup publication recovery: $_" }
    finally { if ($lock) { $lock.Dispose() } }
}
Restore-WpfPublications
