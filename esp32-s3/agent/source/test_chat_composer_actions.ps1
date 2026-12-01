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
    $seat = $buttons['Дімасік']
    $click = $seat.GetType().GetMethod('OnClick',[Reflection.BindingFlags]'Instance,NonPublic')
    $seat.Checked = $true
    Update-Seats
    Assert (-not $composerExpanded) 'Programmatic selection or refresh opened composer'
    $seat.Checked = $false
    $click.Invoke($seat,@([EventArgs]::Empty))
    Assert ($seat.Checked -and $draft.Visible -and $draft.Focused) 'First seat activation did not open editor'
    $draft.Text = 'abcd'
    $draft.Select(1,2)
    [void]$board.Focus()
    $click.Invoke($board,@([EventArgs]::Empty))
    Assert ($seat.Checked -and $board.Checked -and $board.Focused) 'Additional selection replaced a recipient or stole focus'
    $peer.online = $true
    Update-Seats
    Assert ($seat.Checked -and $board.Focused -and $draft.SelectedText -ceq 'bc') 'Online refresh disturbed selection, focus or caret'
    $click.Invoke($board,@([EventArgs]::Empty))
    $click.Invoke($seat,@([EventArgs]::Empty))
    Assert ($draft.Visible -and $draft.Text -ceq 'abcd' -and -not $send.Enabled) 'Last deselection discarded draft or allowed send'
    Set-ComposerMode $false
    $click.Invoke($board,@([EventArgs]::Empty))
    Assert ($draft.Visible -and $board.Checked -and -not $seat.Checked -and $send.Enabled) 'Board-only selection failed to reopen draft'
    $writeAll.PerformClick()
    $chosen = @($buttons.Values | Where-Object Checked | ForEach-Object Tag | Sort-Object)
    Assert (($chosen -join ',') -ceq '00000002,board') 'Wrong broadcast recipients'
    $writePeers.PerformClick()
    $chosen = @($buttons.Values | Where-Object Checked | ForEach-Object Tag)
    Assert (($chosen -join ',') -ceq '00000002') 'Peer-only broadcast retained board or included self'
    Assert ($draft.Visible -and $draft.Text -ceq 'abcd' -and $send.Enabled) 'Broadcast lost draft'
    Assert (-not @(Get-ChildItem (Join-Path $root outbox)).Count) 'Broadcast queued prematurely'
    Assert ($emojiButton.Glyph -ceq 'Emoji' -and $emojiButton.Text -ceq 'Емодзі' -and $emojiButton.AccessibleName -ceq 'Емодзі') 'Emoji trigger accessibility'
    Assert ($emojiButton.Parent.Parent -eq $draft.Parent) 'Emoji trigger outside editor'
    $draftEdge = $draft.PointToScreen([Drawing.Point]::new($draft.Width,0))
    Assert ($emojiButton.PointToScreen([Drawing.Point]::Empty).X -ge $draftEdge.X) 'Emoji trigger overlaps draft'
    $draft.Select(1,2)
    $emojiButton.PerformClick()
    $picker = $emojiButton.Tag
    $items = $picker.Items
    function Press-PickerKey([Windows.Forms.Keys]$key) {
        $message = [Windows.Forms.Message]::Create($picker.Handle,0x100,[IntPtr][int]$key,[IntPtr]::Zero)
        Assert ($picker.PreProcessMessage([ref]$message)) "Unhandled picker key $key"
    }
    Assert ($picker.Visible -and $items[0].Selected -and $items.Count -eq 6) 'Picker did not open on first emoji'
    Assert (($items.AccessibleName -join ',') -ceq 'Усмішка,Подобається,Готово,Привіт,Серце,Святкування') 'Ukrainian emoji labels'
    for ($i=0; $i -lt 6; $i++) {
        $cell = $items[$i].Bounds
        Assert ($cell.X -eq $items[0].Bounds.X + ($i % 3)*$cell.Width -and
            $cell.Y -eq $items[0].Bounds.Y + [Math]::Floor($i / 3)*$cell.Height -and
            $picker.ClientRectangle.Contains($cell)) "Emoji cell $i outside grid"
    }
    Press-PickerKey Right
    Press-PickerKey Down
    Assert ($items[4].Selected) 'Right/down grid navigation'
    Press-PickerKey Left
    Press-PickerKey Up
    Assert ($items[0].Selected) 'Left/up grid navigation'
    Press-PickerKey Escape
    Assert (-not $picker.Visible -and $draft.Focused -and $draft.Text -ceq 'abcd' -and $draft.SelectedText -ceq 'bc') 'Escape lost draft selection'
    $emojiButton.PerformClick()
    Press-PickerKey Enter
    Assert ($draft.Text -ceq ('a' + $items[0].Tag + 'd') -and $draft.SelectionStart -eq 3 -and $draft.Focused) 'Selection replacement or caret failed'
    $emojiButton.PerformClick()
    $items[0].PerformClick()
    Assert ($draft.Text -ceq ('a' + $items[0].Tag + $items[0].Tag + 'd')) 'Insertion at caret failed'
    $draft.Text = 'x' * 508
    $draft.Select(508,0)
    $emojiButton.PerformClick()
    Press-PickerKey Space
    Assert ($send.Enabled -and $counter.Text -like '512 /*') 'Valid 512-byte draft rejected'
    $emojiButton.PerformClick()
    Press-PickerKey Right
    Press-PickerKey Down
    Press-PickerKey Enter
    Assert (-not $send.Enabled -and $counter.Text -like '518 /*') 'Heart plus variation selector counted incorrectly'
    $draft.Text = 'test'
    $snapshot.candidates = @(@{id=$peer.id;fingerprint='C3'*32})
    $send.PerformClick()
    Assert (-not @(Get-ChildItem (Join-Path $root outbox)).Count) 'Changed identity accepted'
    $snapshot.candidates = @()
    $script:recoveredPath = 'recovery-fixture'
    $script:lastDelivery = @{states=@{board='delivered';'00000002'='pending'}}
    Update-Seats
    Assert (-not $board.Enabled -and -not $board.Checked) 'Delivered board remained selectable on retry'
    $seat.Checked = $false
    Set-ComposerMode $false
    $click.Invoke($seat,@([EventArgs]::Empty))
    Assert ($draft.Visible -and $seat.Checked -and $draft.Text -ceq 'test' -and $send.Enabled) 'Individual retry lost draft or eligible recipient'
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
