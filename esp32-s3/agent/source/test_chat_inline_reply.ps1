#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('inline-reply-' + [guid]::NewGuid())
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $root
function Assert($condition,$reason) { if (-not $condition) { throw $reason } }
function Save-Fixture($relative,$value) {
    [IO.File]::WriteAllText((Join-Path $root $relative),($value | ConvertTo-Json -Depth 5))
}
function Open-TestReply($window) {
    $link = $window.Controls['ReplyLink']
    $before = $window.Bounds
    $graphics = $window.CreateGraphics()
    try { $growth = [int][Math]::Round(32 * $graphics.DpiY / 96) } finally { $graphics.Dispose() }
    Assert ($link.Visible -and $link.Text -ceq 'ВІДПОВІСТИ' -and $link.TextAlign -eq 'MiddleRight') 'Reply action appearance'
    ([Windows.Forms.IButtonControl]$link).PerformClick()
    [Windows.Forms.Application]::DoEvents()
    $field = $window.Controls['ReplyDraft']
    $action = $window.Controls['ReplySend']
    Assert ($window.Height -eq $before.Height + $growth -and $window.Bottom -eq $before.Bottom -and $window.Width -eq $before.Width) 'Compose expansion moved bottom or changed width'
    Assert ($field.Focused -and !$link.Visible -and $action.Visible -and !$action.Enabled) 'Reply focus or empty state'
    Assert ($field.Right -eq $action.Left -and $action.Right -eq $link.Right -and $field.Width -gt 40 -and
        $window.ClientRectangle.Contains($field.Bounds) -and $window.ClientRectangle.Contains($action.Bounds)) 'Reply row clipped'
    Assert ($field.BorderStyle -eq 'None' -and $field.BackColor -eq $window.BackColor -and $field.HintColor -eq $chatColors.Muted -and
        [OfficeChatDraft]::Hint -ceq 'Повідомлення…' -and $field.TextLength -eq 0) 'Draft surface or placeholder mismatch'
    Assert ($action.Glyph -ceq 'Send' -and $action.AccessibleName -ceq 'Надіслати' -and $action.ForeColor -eq $chatColors.Accent) 'Send glyph appearance or accessible name'
    $bitmap = [Drawing.Bitmap]::new($field.Width,$field.Height)
    try {
        $field.DrawToBitmap($bitmap,$field.ClientRectangle)
        $painted = $false
        for ($x=4; $x -lt $bitmap.Width -and !$painted; $x++) {
            for ($y=0; $y -lt $bitmap.Height; $y++) {
                if ($bitmap.GetPixel($x,$y).ToArgb() -ne $field.BackColor.ToArgb()) { $painted = $true; break }
            }
        }
        Assert $painted 'Empty focused draft painted no placeholder'
    } finally { $bitmap.Dispose() }
}
try {
    Initialize-Mailbox
    [void][IO.Directory]::CreateDirectory((Join-Path $root trusted))
    $peer = @{id='00000002';name='Peer';fingerprint='AB'*32;trusted=$true;online=$false}
    $roster = @{self_id='00000001';self_fingerprint='CD'*32;agents=@($peer)}
    Save-Fixture roster.json $roster
    Save-Fixture "trusted\$($peer.id).json" $peer
    $msg = @{id=[guid]::NewGuid().ToString();sender_name='Alias';sender_id=$peer.id;sender_fingerprint=$peer.fingerprint;text='Hello'}
    $anon = ([string][char]0x2063) + '⟦a⟧' + [char]0x2063
    $hidden = $msg.Clone()
    $hidden.text = $anon + 'Hello'
    $legacy = Show-Incoming $hidden
    Assert (!$legacy.Controls['ReplyLink']) 'Anonymous popup offered direct reply'
    $legacy.Dispose()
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
    foreach ($width in 320,192) {
        $sample = [OfficeChatToast]::new()
        try {
            $sample.FormBorderStyle = 'None'
            $sample.Font = Get-ChatFont Body
            $sample.BackColor = $chatColors.Surface
            $sample.ClientSize = [Drawing.Size]::new($width,100)
            Add-ToastReply $sample $msg 12 60 ($width - 24) 28
            $sample.Show()
            Open-TestReply $sample
            Assert ($sample.Controls['ReplyLink'].Right -eq $width - 12 -and $sample.Controls['ReplyDraft'].Left -eq 12) 'Reply row margins'
        } finally { $sample.Dispose() }
    }
    $prior = [Windows.Forms.Form]::new()
    $inputBox = [Windows.Forms.TextBox]::new()
    $prior.Controls.Add($inputBox)
    $prior.Show()
    $prior.Activate()
    [void]$inputBox.Focus()
    [Windows.Forms.Application]::DoEvents()
    Assert $inputBox.Focused 'Fixture textbox did not acquire keyboard focus'
    Save-Fixture "inbox\$($msg.id).json" $msg
    Receive-Incoming
    [Windows.Forms.Application]::DoEvents()
    $link = $popup.Controls['ReplyLink']
    Assert $inputBox.Focused "Passive notification took keyboard focus (active form $([Windows.Forms.Form]::ActiveForm), toast child $($popup.ActiveControl.Name))"
    Assert ($link.Visible -and $link.Top -ge $popup.Controls['MessageBody'].Bottom) "Reply placement failed. Last error: $($Error[0])"
    Open-TestReply $popup
    $field = $popup.Controls['ReplyDraft']
    $sendReply = $popup.Controls['ReplySend']
    $composeBounds = $popup.Bounds
    $field.Text = 'Дякую'
    $next = $msg.Clone()
    $next.id = [guid]::NewGuid().ToString()
    Save-Fixture "inbox\$($next.id).json" $next
    $script:hideAt = [datetime]::MinValue
    Receive-Incoming
    Assert ($popup.Tag -ceq $msg.id -and $field.Text -ceq 'Дякую' -and (Test-Path (Join-Path $root "inbox\$($next.id).json"))) 'Incoming interrupted composition'
    Save-Fixture "seen/$($msg.id).json" $hidden
    $sendReply.PerformClick()
    Assert ($popup.Controls['ReplyError'].Visible -and !(Get-ChildItem (Join-Path $root outbox))) 'Stale click queued an anonymous reply'
    Save-Fixture "seen/$($msg.id).json" $msg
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
    Assert (!$popup.Controls['ReplyError'].Visible -and $popup.Bounds -eq $composeBounds -and $field.Focused) 'Editing did not safely clear the error and restore compose bounds'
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
