#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('chat-composer-' + [guid]::NewGuid())
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $root
function Assert($condition,$message) { if (-not $condition) { throw $message } }
try {
    Initialize-Mailbox
    New-ChatWindow
    $form.Show()
    Assert (-not $writeAll.Enabled) 'Missing roster enabled broadcast'
    $peer = @{id='00000002';name='Dimasik';online=$false;trusted=$true;fingerprint='A1'*32}
    $snapshot = @{self_id='00000001';self_name='Oleksii';self_fingerprint='B2'*32;agents=@(
        $peer, @{id='board';online=$true}, @{id='00000003';name='Sasha';online=$true}
    )}
    function Get-TrustRoster { $snapshot }
    [void][IO.Directory]::CreateDirectory((Join-Path $root trusted))
    [IO.File]::WriteAllText((Get-TrustBindingPath $peer.id),($peer | ConvertTo-Json))
    Update-Seats
    $draft.Text = 'abcd'
    $writeAll.PerformClick()
    $chosen = @($buttons.Values | Where-Object Checked | ForEach-Object Tag | Sort-Object)
    Assert (($chosen -join ',') -ceq '00000002,board') 'Wrong broadcast recipients'
    Assert ($draft.Visible -and $draft.Text -ceq 'abcd' -and $send.Enabled) 'Broadcast lost draft'
    Assert (-not @(Get-ChildItem (Join-Path $root outbox)).Count) 'Broadcast queued prematurely'
    $draft.Select(1,2)
    $emojiButton.PerformClick()
    $item = $emojiButton.ContextMenuStrip.Items[0]
    $item.PerformClick()
    $emojiButton.ContextMenuStrip.Close()
    Assert ($draft.Text -ceq ('a' + $item.Tag + 'd') -and $draft.SelectionStart -eq 3) 'Selection replacement or caret failed'
    $item.PerformClick()
    Assert ($draft.Text -ceq ('a' + $item.Tag + $item.Tag + 'd')) 'Insertion at caret failed'
    $draft.Text = 'x' * 510
    $draft.Select(510,0)
    $item.PerformClick()
    Assert (-not $send.Enabled -and $counter.Text -like '514 /*') 'Emoji bypassed byte limit'
    $draft.Text = 'test'
    $snapshot.candidates = @(@{id=$peer.id;fingerprint='C3'*32})
    $send.PerformClick()
    Assert (-not @(Get-ChildItem (Join-Path $root outbox)).Count) 'Changed identity accepted'
    $snapshot.candidates = @()
    $script:recoveredPath = 'recovery-fixture'
    $script:lastDelivery = @{states=@{board='delivered';'00000002'='pending'}}
    $writeAll.PerformClick()
    Assert (-not $board.Checked -and $buttons['Дімасік'].Checked) 'Recovery included delivered recipient or lost pending recipient'
    Assert ($lastDelivery.states[$peer.id] -ceq 'pending' -and $recoveredPath -ceq 'recovery-fixture') 'Recovery state lost'
    'Composer action tests passed.'
} finally {
    if ($form) { $form.Dispose() }
    if ((Split-Path $root -Parent) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and (Split-Path $root -Leaf) -like 'chat-composer-*') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
