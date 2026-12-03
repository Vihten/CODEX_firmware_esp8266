#requires -Version 5.1
param([string]$PreviewDirectory)
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('attachment-ui-' + [guid]::NewGuid())
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $root
function Assert($ok,$reason) { if (-not $ok) { throw $reason } }
function Get-ChatDownloadsDirectory { $root }
function Save-Preview($window,$name) {
    if (-not $PreviewDirectory) { return }
    $bitmap = [Drawing.Bitmap]::new($window.Width,$window.Height)
    try {
        $window.DrawToBitmap($bitmap,[Drawing.Rectangle]::new([Drawing.Point]::Empty,$window.Size))
        $bitmap.Save((Join-Path $PreviewDirectory "$name.png"))
    } finally { $bitmap.Dispose() }
}
try {
    Initialize-Mailbox
    $peer = @{id='00000002';name='Dimasik';online=$true;trusted=$true;fingerprint='A1'*32}
    $snapshot = @{self_id='00000001';self_name='Oleksii';self_fingerprint='B2'*32;agents=@($peer,@{id='board';online=$true})}
    function Get-TrustRoster { $snapshot }
    [void][IO.Directory]::CreateDirectory((Join-Path $root trusted))
    [IO.File]::WriteAllText((Get-TrustBindingPath $peer.id),($peer | ConvertTo-Json))
    New-ChatWindow
    $form.Show()
    Set-ComposerMode $true
    $buttons['Дімасік'].Checked = $true
    $path = Join-Path $root 'Схема [3] & заміри.txt'
    [IO.File]::WriteAllText($path,'v1')
    $board.Checked = $true
    Select-DraftAttachment $path
    Assert ($board.Checked -and -not $pendingAttachment) 'Board recipients silently changed'
    $board.Checked = $false
    $drop = [Windows.Forms.DataObject]::new()
    $drop.SetFileDropList([Collections.Specialized.StringCollection]@($path))
    $event = [Windows.Forms.DragEventArgs]::new($drop,1,0,0,'Copy','None')
    $flags = [Reflection.BindingFlags]'NonPublic,Instance'
    $draft.GetType().GetMethod('OnDragEnter',$flags).Invoke($draft,@($event))
    Assert ($event.Effect -eq 'Copy') 'Editor rejected file drop'
    $draft.GetType().GetMethod('OnDragDrop',$flags).Invoke($draft,@($event))
    Assert ($draftFileRow.Visible -and $send.Enabled -and -not $board.Enabled) 'File-only composer unavailable'
    Assert ($draftFileName.Text -ceq [IO.Path]::GetFileName($path)) 'Wrong draft filename'
    Assert ($draft.Bottom -le $draftFileRow.Top) 'Draft overlaps file'
    Save-Preview $form composer
    [IO.File]::Delete($path)
    Update-Send
    Assert (-not $send.Enabled -and $draftFileName.Text.StartsWith('Файл недоступний')) 'Missing source allowed send'
    $draftFileRow.Controls[1].PerformClick()
    Assert (-not $draftFileRow.Visible -and $board.Enabled) 'Remove did not restore recipients'
    [IO.File]::WriteAllText($path,'v2')
    $resize = [IO.File]::OpenWrite($path)
    try { $resize.SetLength(100MB + 1) } finally { $resize.Dispose() }
    Select-DraftAttachment $path
    Assert ($pendingAttachment.Path -ceq $path -and $send.Enabled) 'Large file selection failed'
    Submit-Draft
    $largeQueue = @(Get-ChildItem -LiteralPath (Join-Path $root outbox) -Filter '*.json')
    Assert (!$pendingAttachment -and $largeQueue.Count -eq 1) 'Large file submission failed'
    $large = Read-ChatJson $largeQueue[0].FullName
    Assert ($large.attachment.size -eq 100MB + 1) 'Large file queue size changed'
    $journal = Join-Path $root "deliveries/$($large.id).json"
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($journal))
    Write-ChatObject $journal @{id=$large.id;targets=@(@{id=$peer.id;state='failed';file_error='peer-update-required'})}
    Update-DeliveryView
    Assert ($deliveryResults.Controls[$peer.id].Text.Contains('оновіть агент на ПК отримувача')) 'Missing peer update guidance'
    [IO.File]::Delete($largeQueue[0].FullName)
    [IO.File]::Delete((Get-ChatAttachmentPath $root $large.id $large.attachment))
    $buttons['Дімасік'].Checked = $true
    Select-DraftAttachment $path
    [IO.File]::WriteAllText($path,'v2')
    $locked = [IO.File]::Open($path,'Open','Write','None')
    try {
        Submit-Draft
        Assert ($pendingAttachment -and $status.Text -ceq 'Інша програма блокує читання файлу.') "Wrong sharing violation reason ($($status.Text))"
        Assert (@(Get-ChildItem -LiteralPath (Join-Path $root outbox) -Filter '*.json').Count -eq 0) 'Locked file queued'
    } finally { $locked.Dispose() }
    $writer = [IO.File]::Open($path,'Append','Write','Read')
    try {
        $writer.WriteByte(33)
        $writer.Flush()
        Submit-Draft
        $writer.WriteByte(63)
        $writer.Flush()
    } finally { $writer.Dispose() }
    $queued = @(Get-ChildItem -LiteralPath (Join-Path $root outbox) -Filter '*.json')
    Assert ($queued.Count -eq 1 -and -not $pendingAttachment) "File-only send failed ($($status.Text))"
    $message = Read-ChatJson $queued[0].FullName
    Assert ($message.attachment.name -ceq [IO.Path]::GetFileName($path) -and $message.text -ceq '') 'Wrong attachment envelope'
    $staged = Get-ChatAttachmentPath $root $message.id $message.attachment
    Assert ($message.attachment.size -eq 3 -and [IO.File]::ReadAllText($staged) -ceq 'v2!') 'Live log snapshot changed after send'
    [IO.File]::Copy($staged,$path,$true)
    $failed = [IO.Directory]::CreateDirectory((Join-Path $root failed))
    [IO.File]::Move($queued[0].FullName,(Join-Path $failed.FullName $queued[0].Name))
    Restore-ChatDraft
    Assert ($pendingAttachment.Name -ceq $message.attachment.name -and [IO.File]::Exists($pendingAttachment.Path)) 'Failed attachment recovery'
    $message.attachment | Add-Member path $path
    $message | Add-Member sender_id $peer.id
    $message | Add-Member sender_name 'Дімасік'
    $popup = Show-Incoming $message
    $file = $popup.Controls['ReceivedFile']
    $data = Get-ReceivedFileDrop $file
    $script:opened = @()
    function Open-ReceivedFile([string]$path) { $script:opened += $path }
    function Send-FileMouse($label,$event,$button) {
        $mouse = [Windows.Forms.MouseEventArgs]::new($button,1,3,3,0)
        $method = [Windows.Forms.Control].GetMethod("OnMouse$event",[Reflection.BindingFlags]'Instance,NonPublic')
        $method.Invoke($label,@($mouse))
    }
    $label = $file.Controls['FileName']
    Send-FileMouse $label Down Left
    Assert ($opened.Count -eq 0) 'Pressed file opened before release'
    Send-FileMouse $label Up Left
    Send-FileMouse $label Up Left
    Send-FileMouse $label Down Right
    Send-FileMouse $label Up Right
    Assert ($opened.Count -eq 1 -and $opened[0] -ceq $path) 'File click opened the wrong path or opened twice'
    Assert ($file.Visible -and $data.GetFileDropList().Count -eq 1 -and $data.GetFileDropList()[0] -ceq $path) 'Native file drop did not contain downloaded file'
    Assert (-not $popup.Controls['MessageBody'].Visible -and $file.Top -ge $popup.CaptionStrip.Bottom) 'File-only toast layout'
    Save-Preview $popup toast
    [IO.File]::WriteAllText((Join-Path $root "seen/$($message.id).json"),($message | ConvertTo-Json -Depth 4))
    Show-History
    [Windows.Forms.Application]::DoEvents()
    $row = $historyFeed.Controls[$message.id]
    $file = $row.Controls['ReceivedFile']
    Assert ($file.Visible -and $file.Controls['CopyFile'].Enabled -and $file.Controls['FileName'].Text -ceq $message.attachment.name) 'History lost attachment name or file action'
    $drop = Get-ReceivedFileDrop $file
    Assert ($drop.GetFileDropList().Count -eq 1 -and $drop.GetFileDropList()[0] -ceq $path) 'Journal drag resolved a different file'
    Send-FileMouse $file.Controls['FileName'] Down Left
    Send-FileMouse $file.Controls['FileName'] Up Left
    Assert ($opened.Count -eq 2 -and $opened[1] -ceq $path) 'Journal file action opened the wrong attachment'
    Save-Preview $historyWindow history
    [IO.File]::Delete($path)
    $file.Controls['CopyFile'].PerformClick()
    Assert (-not $file.Controls['CopyFile'].Enabled -and $file.Controls['FileName'].Text.StartsWith('Файл недоступний')) 'Stale history action survived deletion'
    Assert (-not (Get-ReceivedFileDrop $popup.Controls['ReceivedFile'])) 'Missing toast file produced drag payload'
    'Attachment composer, toast, history and recovery passed.'
} finally {
    foreach ($window in $popup,$historyWindow,$form) { if ($window) { $window.Dispose() } }
    if ([IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($root) -match '^attachment-ui-[a-f0-9-]{36}$' -and [IO.Directory]::Exists($root)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
