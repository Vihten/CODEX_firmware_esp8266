#requires -Version 5.1
param([string]$Fixture,[switch]$Seed)
$ErrorActionPreference = 'Stop'
if (-not $Fixture) { $Fixture = Join-Path $env:TEMP ('composer-autosave-' + [guid]::NewGuid()) }
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $Fixture
function Assert($condition,$reason) { if (-not $condition) { throw $reason } }
$peer = @{id='ABCDEF02';name='Dimasik';online=$false;trusted=$true;fingerprint='A1'*32}
$snapshot = @{self_id='ABCDEF01';self_fingerprint='B2'*32;agents=@($peer,@{id='board';online=$true})}
function Get-TrustRoster { $snapshot }
$source = Join-Path $Fixture 'source [1].txt'
$state = Join-Path $Fixture 'composer-draft.json'
$body = "Вкладення 🐈`r`n  "
if ($Seed) {
    Initialize-Mailbox
    [void][IO.Directory]::CreateDirectory((Join-Path $Fixture trusted))
    [IO.File]::WriteAllText((Get-TrustBindingPath $peer.id),($peer | ConvertTo-Json))
    [IO.File]::WriteAllText($source,'original')
    New-ChatWindow
    $buttons['Дімасік'].Checked = $true
    $draft.Text = $body
    Select-DraftAttachment $source
    $form.Show()
    $form.Close()
    Assert (-not $form.Visible -and [IO.File]::Exists($state)) 'Close lost draft'
    return
}
function Restart-Window {
    if ($form) { $form.Dispose() }
    New-ChatWindow
}
try {
    $previousInstall = [IO.Directory]::CreateDirectory((Join-Path $Fixture 'previous-version')).FullName
    foreach ($name in 'agent_chat_ui.ps1',
            'agent_update.ps1','test_chat_composer_autosave.ps1') {
        [IO.File]::Copy((Join-Path $PSScriptRoot $name),(Join-Path $previousInstall $name))
    }
    . (Join-Path $PSScriptRoot 'agent_chat_package.ps1')
    [IO.File]::WriteAllBytes((Join-Path $previousInstall 'agent_chat_ipc.ps1'),(Get-AgentChatIpcInstallBytes $PSScriptRoot))
    & powershell -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $previousInstall 'test_chat_composer_autosave.ps1') -Fixture $Fixture -Seed
    Assert ($LASTEXITCODE -eq 0) 'Seed process failed'
    # Run the restore and send assertions with the same embedded IPC functions as the installed UI.
    . (Join-Path $previousInstall 'agent_chat_ipc.ps1')
    $draftJson = [IO.File]::ReadAllText($state)
    $selfId = $snapshot.self_id
    $snapshot.self_id = $null
    New-ChatWindow
    $seat = $buttons['Дімасік']
    Assert (-not $seat.Checked -and -not $send.Enabled) 'Recipient enabled before roster arrived'
    $snapshot.self_id = $selfId
    Update-Seats
    Assert ($composerExpanded -and $draft.Text -ceq $body -and $seat.Checked -and $send.Enabled) 'Process restart lost state'
    Assert ($pendingAttachment.Path -ceq $source -and $pendingAttachment.Name -ceq 'source [1].txt') 'Attachment reference changed'
    [IO.File]::Move($source,"$source.moved")
    Restart-Window
    Assert ($pendingAttachment -and -not $send.Enabled -and $draftFileName.Text.StartsWith('Файл недоступний')) 'Missing source allowed send'
    Set-DraftAttachment $null
    $draft.Clear()
    Restart-Window
    Assert (-not $draft.TextLength -and -not $pendingAttachment -and -not [IO.File]::Exists($state)) 'Cleared draft returned'
    Assert ([IO.File]::ReadAllText("$source.moved") -ceq 'original') 'Removing attachment modified source'
    [IO.File]::Move("$source.moved",$source)
    foreach ($change in 'replacement','rotation','untrusted','conflict') {
        $peer.id='ABCDEF02'; $peer.fingerprint='A1'*32; $peer.trusted=$true; $snapshot.candidates=@()
        switch ($change) {
            replacement { $peer.id='ABCDEF03' }
            rotation { $peer.fingerprint='C3'*32 }
            untrusted { $peer.trusted=$false }
            conflict { $snapshot.candidates=@(@{id=$peer.id;fingerprint='C3'*32}) }
        }
        [IO.File]::WriteAllText((Get-TrustBindingPath $peer.id),($peer | ConvertTo-Json))
        [IO.File]::WriteAllText($state,$draftJson)
        Restart-Window
        Assert ($draft.Text -ceq $body -and -not $buttons['Дімасік'].Checked -and -not $send.Enabled) "Unsafe restoration: $change"
    }
    $snapshot.candidates=@()
    Restart-Window
    $buttons['Дімасік'].Checked=$true
    $lock=[IO.File]::Open($source,'Open','Read','None')
    try { Submit-Draft } finally { $lock.Dispose() }
    Restart-Window
    Assert ($pendingAttachment -and $send.Enabled) 'Failed send lost unsent attachment'
    $sendAttachment = ${function:New-ChatAttachmentDraft}
    function New-ChatAttachmentDraft {
        $script:intent = Read-ChatJson $state
        & $sendAttachment @args
    }
    try { Submit-Draft } finally { ${function:New-ChatAttachmentDraft} = $sendAttachment }
    $queued = @(Get-ChildItem -LiteralPath (Join-Path $Fixture outbox) -Filter '*.json')
    Assert ($queued.Count -eq 1 -and -not [IO.File]::Exists($state)) 'Send retained snapshot'
    Assert ([IO.File]::ReadAllText($source) -ceq 'original') 'Send modified source'
    # Replay the exact crash window after enqueue and before deleting the saved intent.
    Assert ($intent.sending_id -ceq $queued[0].BaseName) 'Persisted send ID differs from published envelope'
    $intent.recovered_id = [guid]::NewGuid().ToString()
    $failed = [IO.Directory]::CreateDirectory((Join-Path $Fixture failed)).FullName
    $origin = Join-Path $failed "$($intent.recovered_id).json"
    Write-ChatObject $origin @{id=$intent.recovered_id;recipient_ids=@($peer.id);text=$body}
    Write-ChatObject $state $intent
    Restart-Window
    Assert (-not $draft.TextLength -and -not $pendingAttachment -and -not [IO.File]::Exists($state)) 'Published draft returned'
    Assert (-not [IO.File]::Exists($origin)) 'Published retry left its old envelope available for another manual send'
    $originalRow = Get-JournalMessages @(Get-JournalFiles) | Where-Object id -eq "sent-$($intent.recovered_id)"
    Assert ($originalRow.text -ceq $body) 'Published replacement lost legacy history after restart'
    foreach ($folder in 'failed','deliveries') {
        $archive = [IO.Directory]::CreateDirectory((Join-Path $Fixture $folder)).FullName
        $archived = Join-Path $archive $queued[0].Name
        [IO.File]::Move($queued[0].FullName,$archived)
        Write-ChatObject $state $intent
        Restart-Window
        Assert (-not $draft.TextLength -and -not [IO.File]::Exists($state) -and [IO.File]::Exists($archived)) "Replay after handoff to $folder"
        [IO.File]::Move($archived,$queued[0].FullName)
    }
    $board.Checked=$true
    Restart-Window
    Assert ($board.Checked -and -not $send.Enabled) 'Recipient-only draft lost'
    $draft.Text='board message'
    Submit-Draft
    Restart-Window
    Assert (-not $draft.TextLength -and -not $board.Checked) 'Sent text draft returned'
    $id = [guid]::NewGuid().ToString()
    $message = @{id=$id;recipient_ids=@($peer.id,'board');text='group original'}
    $origin = Join-Path $failed "$id.json"
    Write-ChatObject $origin $message
    $journal = [IO.Directory]::CreateDirectory((Join-Path $Fixture deliveries)).FullName
    Write-ChatObject (Join-Path $journal "$id.json") @{id=$id;digest=(Get-ChatDraftDigest $message);text=$message.text
        targets=@(@{id=$peer.id;state='failed'},@{id='board';state='delivered'})}
    $snapshotIntent = @{version=1;text=$message.text;recovered_id=$id;recipients=@(@{id='board'})}
    foreach ($phase in 'failed','retrying','edited') {
        if ($phase -eq 'retrying') { [IO.File]::Move($origin,(Join-Path $Fixture "outbox/$id.json")) }
        if ($phase -eq 'edited') { $snapshotIntent.text = 'keep my edits' }
        Write-ChatObject $state $snapshotIntent
        Restart-Window
        Assert ($lastDelivery.id -eq $id -and !$recoveredPath -and !$send.Enabled) "Duplicate submission possible during $phase"
        if ($phase -eq 'edited') {
            Assert ($draft.Text -ceq $snapshotIntent.text -and !$board.Checked) 'Edited recovery lost text or retained recipients'
        } else {
            Assert (!$draft.TextLength -and ![IO.File]::Exists($state)) 'Unedited recovery returned as a new draft'
        }
    }
    'Composer draft persistence passed.'
} finally {
    if ($form) { $form.Dispose() }
    if ([IO.Directory]::Exists($Fixture) -and [IO.Path]::GetDirectoryName($Fixture) -ieq $env:TEMP -and
        [IO.Path]::GetFileName($Fixture) -match '^composer-autosave-[0-9a-f-]{36}$') { [IO.Directory]::Delete($Fixture,$true) }
}
