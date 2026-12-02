#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('inline-reply-' + [guid]::NewGuid())
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $root
function Assert($condition,$reason) { if (-not $condition) { throw $reason } }
function Save-Fixture($relative,$value) {
    [IO.File]::WriteAllText((Join-Path $root $relative),($value | ConvertTo-Json -Depth 5))
}
try {
    Initialize-Mailbox
    [void][IO.Directory]::CreateDirectory((Join-Path $root trusted))
    $peer = @{id='00000002';name='Peer';fingerprint='AB'*32;trusted=$true;online=$false}
    $roster = @{self_id='00000001';self_fingerprint='CD'*32;agents=@($peer)}
    Save-Fixture roster.json $roster
    Save-Fixture "trusted\$($peer.id).json" $peer
    $msg = @{id=[guid]::NewGuid().ToString();sender_name='Alias';sender_id=$peer.id;sender_fingerprint=$peer.fingerprint;text='Hello'}
    foreach ($invalid in 'board',$roster.self_id,'00000003') {
        $copy = $msg.Clone()
        $copy.sender_id = $invalid
        Assert (-not (Test-ToastReplySender $copy)) "Accepted sender $invalid"
    }
    $copy = $msg.Clone()
    $copy.Remove('sender_fingerprint')
    $legacy = Show-Incoming $copy
    Assert ($legacy.Controls['MessageBody'].Text -ceq 'Hello' -and -not $legacy.Controls['ReplyLink']) 'Legacy message eligibility'
    $legacy.Dispose()
    $prior = [Windows.Forms.Form]::new()
    $inputBox = [Windows.Forms.TextBox]::new()
    $prior.Controls.Add($inputBox)
    $prior.Show()
    $prior.Activate()
    [void]$inputBox.Focus()
    Save-Fixture "inbox\$($msg.id).json" $msg
    Receive-Incoming
    [Windows.Forms.Application]::DoEvents()
    $link = $popup.Controls['ReplyLink']
    Assert ($inputBox.Focused -and $link.Visible -and $link.Top -ge $popup.Controls['MessageBody'].Bottom) 'Passive notification focus or reply placement'
    ([Windows.Forms.IButtonControl]$link).PerformClick()
    [Windows.Forms.Application]::DoEvents()
    $field = $popup.Controls['ReplyDraft']
    $sendReply = $popup.Controls['ReplySend']
    Assert ($field.Focused -and !$link.Visible -and $sendReply.Visible -and !$sendReply.Enabled) 'Reply focus or empty state'
    Assert ($popup.Width -eq 220 -and $field.Width -gt 40 -and $field.Right -lt $sendReply.Left -and
        $popup.ClientRectangle.Contains($field.Bounds) -and $popup.ClientRectangle.Contains($sendReply.Bounds)) "Narrow reply layout: $($popup.ClientRectangle), field $($field.Bounds), send $($sendReply.Bounds)"
    $caption = [Windows.Forms.TextRenderer]::MeasureText($sendReply.Text,$sendReply.Font)
    Assert ($sendReply -is [OfficeChatButton] -and $sendReply.Width -ge $caption.Width -and $sendReply.Height -ge $caption.Height) 'Material send caption clipped'
    $field.Text = 'Дякую'
    $next = $msg.Clone()
    $next.id = [guid]::NewGuid().ToString()
    Save-Fixture "inbox\$($next.id).json" $next
    $script:hideAt = [datetime]::MinValue
    Receive-Incoming
    Assert ($popup.Tag -ceq $msg.id -and $field.Text -ceq 'Дякую' -and (Test-Path (Join-Path $root "inbox\$($next.id).json"))) 'Incoming interrupted composition'
    $originalKey = $peer.fingerprint
    $peer.fingerprint = 'EF'*32
    Save-Fixture roster.json $roster
    Save-Fixture "trusted\$($peer.id).json" $peer
    $sendReply.PerformClick()
    Assert ($popup.Controls['ReplyError'].Visible -and $field.Text -ceq 'Дякую' -and !(Get-ChildItem (Join-Path $root outbox))) 'Rebound sender received draft'
    $peer.fingerprint = $originalKey
    Save-Fixture roster.json $roster
    Save-Fixture "trusted\$($peer.id).json" $peer
    $field.Text = 'я' * 257
    $sendReply.PerformClick()
    Assert ($field.Text.Length -eq 257 -and !(Get-ChildItem (Join-Path $root outbox))) 'Queue rejection lost draft'
    $field.Text = 'Дякую'
    $enter = [Windows.Forms.Message]::Create($field.Handle,0x100,[IntPtr][int][Windows.Forms.Keys]::Enter,[IntPtr]::Zero)
    Assert ($field.Focused -and $field.PreProcessMessage([ref]$enter)) 'Enter in the draft was unhandled'
    $files = @(Get-ChildItem (Join-Path $root outbox) -Filter '*.json')
    Assert ($files.Count -eq 1 -and $popup.IsDisposed) 'Offline reply did not queue once and close'
    $sent = Read-ChatJson $files[0].FullName
    Assert ($sent.recipient_ids -is [array] -and $sent.recipient_ids.Count -eq 1 -and $sent.recipient_ids[0] -ceq $peer.id -and $sent.text -ceq 'Дякую') 'Incorrect reply envelope'
    Receive-Incoming
    Assert ($popup.Tag -ceq $next.id) 'Pending notification lost'
    'Inline reply passed'
} finally {
    foreach ($window in $legacy,$popup,$prior) { if ($window) { $window.Dispose() } }
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
