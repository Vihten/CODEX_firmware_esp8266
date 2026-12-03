#requires -Version 5.1
param([string]$PreviewPath)
$ErrorActionPreference = 'Stop'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ("office-chat-ui-" + [guid]::NewGuid())
. (Join-Path $PSScriptRoot 'agent_chat_ui.ps1') -MailboxRoot $testRoot
function Check($condition,[string]$description) { if (-not $condition) { throw $description } }
function Select-JournalPeer([string]$peerId) {
    $matches = @($historyPeers.Items | Where-Object { $_.Id -ceq $peerId })
    Check ($matches.Count -eq 1) "Expected one sidebar entry for '$peerId'"
    $historyPeers.SelectedItem = $matches[0]
    [Windows.Forms.Application]::DoEvents()
}
function Assert-VisibleLayout($parent) {
    foreach ($child in $parent.Controls) {
        if (-not $child.Visible) { continue }
        Check ($child.Width -gt 0 -and $child.Height -gt 0 -and $parent.ClientRectangle.Contains($child.Bounds)) "Clipped $($child.GetType().Name) '$($child.Text)' $($child.Bounds) inside $($parent.ClientRectangle)"
        if ($child -is [OfficeChatGlyphButton]) {
            Check ($child.Width -ge 28 -and $child.Height -ge 28 -and $child.AccessibleName -and $child.Hint) "Icon action is too small or missing a label: $($child.Text)"
        } elseif ($child -is [Windows.Forms.Button]) {
            $label = [Windows.Forms.TextRenderer]::MeasureText($child.Text,$child.Font)
            Check ($child.ClientSize.Width -ge $label.Width+8 -and $child.ClientSize.Height -ge $label.Height+4) "Button caption clipped: $($child.Text)"
        }
        Assert-VisibleLayout $child
    }
}
function Save-ChatPreview($path,$window=$form) {
    $bitmap = New-Object Drawing.Bitmap($window.Width,$window.Height)
    try {
        $bounds = [Drawing.Rectangle]::new(0,0,$bitmap.Width,$bitmap.Height)
        $window.DrawToBitmap($bitmap,$bounds)
        if ($window.Region) {
            $graphics = [Drawing.Graphics]::FromImage($bitmap)
            try {
                $graphics.ExcludeClip($window.Region)
                $graphics.CompositingMode = 'SourceCopy'
                $graphics.FillRectangle([Drawing.Brushes]::Transparent,$bounds)
            } finally { $graphics.Dispose() }
        }
        $bitmap.Save($path)
    } finally { $bitmap.Dispose() }
}
function Write-Fixture($name,$object) {
    [IO.File]::WriteAllText((Join-Path $testRoot $name),($object | ConvertTo-Json -Depth 5))
}
try {
    Initialize-Mailbox
    [Windows.Forms.Application]::EnableVisualStyles()
    New-ChatWindow
    Check (-not $board.Enabled -and -not $send.Enabled) 'Missing snapshot enabled sending'
    $agents = @(
        @{id='00000001';name='Oleksii';online=$true}
        @{id='00000002';name='Dimasik';online=$true}
        @{id='00000003';name='Sasha';online=$false}
        @{id='00000004';name='Vlad';online=$true}
        @{id='board';name='Board';online=$true}
    )
    $pin = 'A1' * 32
    function Copy-ChatText([string]$value) {
        if ($script:clipboardBusy) { throw 'Clipboard busy' }
        $script:copiedIdentity = $value
    }
    $ownPin = 'C3' * 32
    $peer = @{id='00000002';name='Dimasik';fingerprint=$pin}
    $snapshot = @{self_id='00000001';self_fingerprint=$ownPin;agents=$agents;candidates=@($peer)}
    Write-Fixture 'roster.json' $snapshot
    Update-Seats
    Check (-not $buttons['Дімасік'].Enabled -and $board.Enabled) 'Legacy unpinned desktop became selectable'
    Show-PeerTrust
    [Windows.Forms.Application]::DoEvents()
    Assert-VisibleLayout $trustWindow
    if ($PreviewPath) {
        $trustPath = Join-Path ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($PreviewPath))) ([IO.Path]::GetFileNameWithoutExtension($PreviewPath) + '-trust.png')
        Save-ChatPreview $trustPath $trustWindow
    }
    Check ($ownFingerprint.Text -ceq (Format-PeerFingerprint $ownPin) -and $ownFingerprint.ReadOnly) 'Own fingerprint unavailable'
    $expectedCode = 'AF98 F090 F8D2'
    Check ($peerList.SelectedItem.Identity.id -ceq $peer.id -and $pairCode.Text -ceq $expectedCode) 'Pair comparison vector'
    Check (-not (Get-PeerComparisonCode $pin $pin) -and -not (Get-PeerComparisonCode 'bad' $pin)) 'Invalid pins produced a code'
    Check ((Get-PeerComparisonCode $ownPin ('A1' * 31 + 'A0')) -cne $expectedCode) 'Last byte of pin omitted'
    Check ($codesMatch.Enabled -and -not $codesMatch.Checked -and -not $approvePeer.Enabled) 'Approval requires explicit comparison'
    $copyIdentity.PerformClick()
    Check ($copiedIdentity -ceq ('ID 00000001  ' + (Format-PeerFingerprint $ownPin))) 'Clipboard identity missing ID or grouped fingerprint'
    $codesMatch.Checked = $true
    Refresh-PeerTrust
    Check (-not $codesMatch.Checked -and -not $approvePeer.Enabled) 'Refresh retained confirmation'
    $codesMatch.Checked = $true
    Check ($approvePeer.Enabled) 'Compared pair code did not enable approval'
    $other = @{id='00000006';name='Nestor';fingerprint='E5' * 32}
    $snapshot.candidates = @($other,$peer)
    Write-Fixture 'roster.json' $snapshot
    # Pump the real dialog timer. The map is still hidden.
    $deadline = [datetime]::UtcNow.AddSeconds(5)
    while ($peerList.Items.Count -ne 2 -and [datetime]::UtcNow -lt $deadline) {
        [Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 25
    }
    Check ($peerList.Items.Count -eq 2 -and $peerList.SelectedIndex -eq 1 -and $codesMatch.Checked -and $approvePeer.Enabled) 'Live discovery lost the selected peer or its comparison'
    Check (-not [IO.File]::Exists((Get-TrustBindingPath $peer.id)) -and -not [IO.File]::Exists((Get-TrustBindingPath $other.id))) 'Discovery saved trust'
    foreach ($change in 'localPin','localId','name','pin','id','conflict','removed','unreadable') {
        $savedName = $peer.name
        $savedId = $peer.id
        switch ($change) {
            'localPin' { $snapshot.self_fingerprint = '99' * 32 }
            'localId' { $snapshot.self_id = '12345678' }
            'name' { $peer.name = 'Another name' }
            'pin' { $peer.fingerprint = '88' * 32 }
            'id' { $peer.id = '12345678' }
            'conflict' { $snapshot.candidates += @{id=$peer.id;name=$peer.name;fingerprint='77' * 32} }
            'removed' { $snapshot.candidates = @($other) }
        }
        Write-Fixture 'roster.json' $snapshot
        if ($change -eq 'unreadable') { [IO.File]::WriteAllText((Join-Path $testRoot 'roster.json'),'{') }
        Refresh-PeerTrust -Automatic
        Check (-not $codesMatch.Checked -and -not $approvePeer.Enabled -and $peerList.SelectedIndex -eq -1) "Stale selection after $change"
        $snapshot.self_fingerprint = $ownPin
        $snapshot.self_id = '00000001'
        $peer.name = $savedName
        $peer.id = $savedId
        $peer.fingerprint = $pin
        $snapshot.candidates = @($other,$peer)
        Write-Fixture 'roster.json' $snapshot
        Refresh-PeerTrust -Automatic
        Check ($peerList.SelectedIndex -eq -1 -and -not $approvePeer.Enabled) "Reappearance restored approval after $change"
        $peerList.SelectedIndex = 1
        $codesMatch.Checked = $true
    }
    $snapshot.candidates = @($peer)
    Write-Fixture 'roster.json' $snapshot
    Refresh-PeerTrust -Automatic
    $bindingPath = Get-TrustBindingPath $peer.id
    $peer.fingerprint = 'B2' * 32
    Write-Fixture 'roster.json' $snapshot
    $approvePeer.PerformClick()
    Check (-not [IO.File]::Exists($bindingPath) -and -not $approvePeer.Enabled) 'Stale verification pinned a changed key'
    $peer.fingerprint = $pin
    Write-Fixture 'roster.json' $snapshot
    Refresh-PeerTrust
    $codesMatch.Checked = $true
    $approvePeer.PerformClick()
    Check ((Test-BindingMatches $peer) -and -not $approvePeer.Enabled) 'First approval did not persist once'
    Check (-not $buttons['Дімасік'].Enabled) 'Approval bypassed runtime verification'
    $agents[1].fingerprint = $pin
    $agents[1].trusted = $true
    $agents[2].fingerprint = 'D4' * 32
    $agents[2].trusted = $true
    Write-Fixture 'trusted\00000003.json' $agents[2]
    Write-Fixture 'roster.json' $snapshot
    Update-Seats
    Check ($buttons['Дімасік'].Enabled) 'Verified online peer not selectable'
    Write-Fixture 'diagnostics.json' @{peers=@(@{id=$peer.id;fingerprint=$pin;contact_utc='2026-12-03T10:11:12Z'
        agent_version='20261203091500';file_capable=$true;last_error='fixture error';verdict='У мережі.'})}
    $mouseUp = [Windows.Forms.Control].GetMethod('OnMouseUp',[Reflection.BindingFlags]'Instance,NonPublic')
    $mouseUp.Invoke($buttons['Дімасік'],@([Windows.Forms.MouseEventArgs]::new('Right',1,2,2,0)))
    try {
        Check ($diagnosticView.Text -like '*2026-12-03*20261203091500*файлів: Так*fixture error*') 'Target report fields'
        $diagnosticWindow.Controls.Find('CopyReport',$true)[0].PerformClick()
        Check ($copiedIdentity -ceq $diagnosticView.Text) 'Copy targeted report'
        $diagnosticWindow.Controls.Find('TestPeer',$true)[0].PerformClick()
        $probe = Read-ChatJson (Join-Path $testRoot 'peer-test.json')
        Check ($probe.id -ceq $peer.id -and $probe.pin -ceq $pin -and $probe.token -cmatch $chatUuid) 'Target test request'
        Write-Fixture 'peer-test-result.json' @{id=$probe.id;pin=$pin;token=$probe.token;status='ok'}
        Update-ConnectionDiagnosticsView
        Check ($diagnosticView.Text.Contains("Зв’язок підтверджено") -and -not $buttons['Дімасік'].Checked) 'Target result or recipient selection'
    } finally { $diagnosticWindow.Dispose() }
    $buttons['Дімасік'].Checked = $true
    $peer.fingerprint = 'B2' * 32
    Write-Fixture 'roster.json' $snapshot
    Refresh-PeerTrust
    Update-Seats
    Check (-not $pairCode.Text -and -not $codesMatch.Enabled) 'Changed binding displayed a usable pairing code'
    Check (-not $approvePeer.Enabled -and -not $buttons['Дімасік'].Checked -and -not $buttons['Дімасік'].Enabled) 'Changed identity accepted'
    Check ((Read-ChatJson $bindingPath).fingerprint -ceq $pin) 'Pin overwritten'
    $peer.fingerprint = $pin
    Write-Fixture 'roster.json' $snapshot
    $snapshot.candidates = @()
    Write-Fixture 'roster.json' $snapshot
    $closedTimer = $trustWindow.Tag
    $trustWindow.Close()
    Check (-not $closedTimer.Enabled) 'Closed dialog kept polling'
    Show-PeerTrust
    Refresh-PeerTrust -Automatic
    Check ($peerList.SelectedItem.Identity.id -ceq $peer.id -and $pairCode.Text -ceq $expectedCode -and -not $codesMatch.Enabled -and -not $approvePeer.Enabled) 'Previously approved peer must still display the comparison code'
    $reverse = @{self_id=$peer.id;self_fingerprint=$pin;candidates=@(@{id=$snapshot.self_id;name='Oleksii';fingerprint=$ownPin});agents=@()}
    Write-Fixture 'roster.json' $reverse
    Refresh-PeerTrust
    Check ($codesMatch.Enabled -and -not $approvePeer.Enabled -and $pairCode.Text -ceq $expectedCode) 'Other PC did not independently display the same code'
    $codesMatch.Checked = $true
    $approvePeer.PerformClick()
    Check ((Test-BindingMatches $reverse.candidates[0]) -and $pairCode.Text -ceq $expectedCode) 'Second PC did not save full pin'
    $snapshot.candidates = @($peer)
    Write-Fixture 'roster.json' $snapshot
    $trustWindow.Close()
    Update-Seats
    Check (-not $buttons['Олексій'].Enabled -and $buttons['Олексій'].Text.EndsWith('Ви')) 'Self was selectable'
    Check ($buttons['Саша'].Enabled -and $buttons['Саша'].Text.Contains('Очікує мережу')) 'Verified offline recipient must remain selectable'
    $buttons['Саша'].Checked = $true
    Update-Seats
    Check $buttons['Саша'].Checked 'Offline roster refresh cleared selection'
    $buttons['Саша'].Checked = $false
    Check ($board.Enabled -and -not $board.Checked) 'Board must require explicit selection'
    $expected = @('0,1:Влад','1,1:Олексій','3,0:Нестор','4,0:Дімасік','3,1:Саша','4,1:Микола','6,0:Олег')
    foreach ($entry in $expected) {
        $position,$name = $entry -split ':'
        $x,$y = $position -split ','
        Check ($grid.GetControlFromPosition($x,$y) -eq $buttons[$name]) "Seat position $name"
    }
    Check ($grid.GetRowSpan($buttons['Олег']) -eq 2) 'Separate desk span'
    Check ($status.Parent.Parent.GetControlFromPosition(0,0) -eq $writePeers -and $status.Parent.Parent.GetControlFromPosition(1,0) -eq $writeAll) 'Group actions missing from footer'
    $buttons['Дімасік'].Checked = $true
    $board.Checked = $true
    Open-ChatWindow
    [Windows.Forms.Application]::DoEvents()
    Check ($board.Text -ceq 'Табло' -and $send.Parent.Controls.Count -eq 1) 'Unexpected compact map action'
    Check (-not $draft.Visible -and -not $send.Visible) 'Composer visible on initial map'
    $area = [Windows.Forms.Screen]::FromControl($form).WorkingArea
    Check ($area.Contains($form.Bounds)) 'Compact map must open on screen'
    $initialLocation = $form.Location
    Check ($form.NativeCaption -and $null -eq $form.CaptionStrip -and $form.Text -ceq 'Офісний чат') 'Main composer must use its native window title'
    Check ($null -eq $form.Region) 'Main window has a binary clipping region'
    Assert-VisibleLayout $form
    if ($PreviewPath) {
        $compactPath = Join-Path ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($PreviewPath))) ([IO.Path]::GetFileNameWithoutExtension($PreviewPath) + '-compact.png')
        Save-ChatPreview $compactPath
    }
    $compactHeight = $form.Height
    $writeAll.PerformClick()
    Check ($draft.Visible -and $send.Visible) 'Broadcast did not enter compose mode'
    Check ($board.Checked -and $buttons['Дімасік'].Checked -and $buttons['Саша'].Checked) 'Broadcast omitted eligible recipients'
    Check (-not $buttons['Олексій'].Checked -and -not @($buttons.Values | Where-Object { $_.Checked -and -not $_.Enabled }).Count) 'Broadcast included self or an ineligible recipient'
    $draft.Text = 'Текст для команди'
    $buttons['Саша'].Checked = $false
    $writeAll.PerformClick()
    Check ($buttons['Саша'].Checked -and $draft.Text -ceq 'Текст для команди' -and $send.Enabled) 'Broadcast while editing lost the draft or selection'
    Check (@(Get-ChildItem -LiteralPath (Join-Path $testRoot 'outbox') -File).Count -eq 0) 'Broadcast queued an unsolicited message'
    if ($PreviewPath) { Save-ChatPreview ([IO.Path]::ChangeExtension($PreviewPath,'broadcast.png')) }
    $buttons['Саша'].Checked = $false
    Set-ComposerMode $false
    $board.Checked = $false
    $board.GetType().GetMethod('OnClick',[Reflection.BindingFlags]'Instance,NonPublic').Invoke($board,@([EventArgs]::Empty))
    Check ($draft.Visible -and $form.Height -gt $compactHeight -and $form.Location -eq $initialLocation) 'Board selection moved the editor'
    $draft.Text = "A`tB"
    Check (-not $send.Enabled) 'Tab must not enter the transport queue'
    $draft.Text = 'ї' * 257
    Check (-not $send.Enabled) '513+ UTF-8 bytes accepted'
    $draft.Text = 'ї' * 256
    Check ($send.Enabled) '512 UTF-8 bytes rejected'
    $draft.Text = "Привіт, командо! 👋`r`nДругий рядок."
    $form.Show()
    [Windows.Forms.Application]::DoEvents()
    Check ($grid.GetControlFromPosition(0,0) -eq $board -and $grid.GetColumnSpan($board) -eq 2 -and $board.Capsule) 'Board toggle missing above left desks'
    Assert-VisibleLayout $form
    Check ($send.Visible -and $send.Text -ceq 'Надіслати' -and $form.Location -eq $initialLocation) 'Composer action or position'
    if ($PreviewPath) { Save-ChatPreview $PreviewPath }
    $script:sendResizes = 0
    $resizeProbe = [EventHandler]{ $script:sendResizes++ }
    $form.add_SizeChanged($resizeProbe)
    try { $send.PerformClick(); [Windows.Forms.Application]::DoEvents() }
    finally { $form.remove_SizeChanged($resizeProbe) }
    Check ($script:sendResizes -le 1) 'Sending a multiline draft resized the window in multiple visible steps'
    $queued = @(Get-ChildItem -LiteralPath (Join-Path $testRoot 'outbox') -File)
    Check ($queued.Count -eq 1) 'Expected exactly one committed envelope'
    $envelope = Read-ChatJson $queued[0].FullName
    Check ($envelope.id -eq $queued[0].BaseName -and $envelope.text -ceq "Привіт, командо! 👋`nДругий рядок.") 'Unicode envelope'
    Check (($envelope.recipient_ids -join ',') -ceq '00000002,board') 'Recipient IDs'
    Check ($deliveryResults.Visible -and ($deliveryResults.Controls.Text -join [Environment]::NewLine).Contains('Дімасік — очікує') -and ($deliveryResults.Controls.Text -join [Environment]::NewLine).Contains('Табло — очікує')) 'Missing queued results'
    [void][IO.Directory]::CreateDirectory((Join-Path $testRoot 'deliveries'))
    $targets = @(@{id='00000002';state='delivered'},@{id='board';state='pending'})
    Write-Fixture "deliveries/$($envelope.id).json" @{id=$envelope.id;targets=$targets}
    Update-DeliveryView
    Check (($deliveryResults.Controls.Text -join [Environment]::NewLine).Contains('Дімасік — доставлено') -and ($deliveryResults.Controls.Text -join [Environment]::NewLine).Contains('Табло — очікує')) 'Per-recipient status mismatch'
    $fileRecord = @{id=$envelope.id;digest='fixture';targets=@(
        @{id='00000002';state='pending';file_total=1000;file_bytes=400;file_phase='sending'},$targets[1])}
    Write-Fixture "deliveries/$($envelope.id).json" $fileRecord
    Update-DeliveryView
    $fileRow = $deliveryResults.Controls['00000002']
    Check ($fileRow.Text.Contains('400/1000 Б') -and -not $fileRow.TabStop) 'Live outgoing byte count or retry availability'
    $fileRecord.targets[0].state = 'uncertain'
    Write-Fixture "deliveries/$($envelope.id).json" $fileRecord
    Update-DeliveryView
    Check ($fileRow.TabStop -and $fileRow.Text.EndsWith('Повторити')) 'Missing recipient retry link'
    [void][IO.Directory]::CreateDirectory((Join-Path $testRoot attempts))
    $click = $fileRow.GetType().GetMethod('OnLinkClicked',[Reflection.BindingFlags]'NonPublic,Instance')
    $click.Invoke($fileRow,@([Windows.Forms.LinkLabelLinkClickedEventArgs]::new($fileRow.Links[0])))
    Check ([IO.File]::Exists((Join-Path $testRoot "attempts/$($envelope.id).00000002.0.retry"))) 'Retry link lost UUID or recipient'
    Write-Fixture "deliveries/$($envelope.id).json" @{id=$envelope.id;targets=$targets}
    Update-DeliveryView
    Check (-not $fileRow.TabStop -and $fileRow.LinkArea.Length -eq 0) 'Delivered row retained retry action'
    if ($PreviewPath) {
        $resultPath = Join-Path ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($PreviewPath))) ([IO.Path]::GetFileNameWithoutExtension($PreviewPath) + '-delivery.png')
        Save-ChatPreview $resultPath
    }
    $targets[1].state = 'failed'
    Write-Fixture "deliveries/$($envelope.id).json" @{id=$envelope.id;targets=$targets}
    Update-DeliveryView
    Check (($deliveryResults.Controls.Text -join [Environment]::NewLine).Contains('Дімасік — доставлено') -and ($deliveryResults.Controls.Text -join [Environment]::NewLine).Contains('Табло — не доставлено')) 'Mixed terminal receipt states'
    Set-ComposerMode $false
    Check ($form.Height -eq $compactHeight -and $deliveryLink.Visible -and -not $deliveryResults.Visible) 'Results enlarged compact map'
    Assert-VisibleLayout $form
    Show-DeliveryResults
    Assert-VisibleLayout $form
    $originalDelivery = $lastDelivery
    $oneRowHeight = $deliveryResults.Height
    $group = @(1..8 | ForEach-Object { 'agent' + $_ })
    Set-DeliveryView ([guid]::NewGuid().ToString()) $group $true
    Check ($deliveryResults.Controls.Count -eq 8 -and $deliveryResults.Height -gt $oneRowHeight) 'Long receipts did not wrap'
    Assert-VisibleLayout $deliveryResults
    $script:lastDelivery = $originalDelivery
    Update-DeliveryView
    Check ($deliveryResults.Controls.Count -eq 2 -and $deliveryResults.Height -eq $oneRowHeight) 'Old recipients remained in delivery results'
    $draft.Text = 'Чернетка'
    $agents[1].id = '00000005'
    Write-Fixture 'roster.json' $snapshot
    Submit-Draft
    Check (-not $buttons['Дімасік'].Checked -and $draft.Text -ceq 'Чернетка') 'Roster change redirected/cleared draft'
    $form.Close()
    Check (-not $form.Visible -and -not $form.IsDisposed) 'Close must hide composer'
    $snapshot.self_name = 'Vlad'
    $snapshot.agents = @($agents | Where-Object { $_.id -notin '00000001','00000004' })
    Write-Fixture 'roster.json' $snapshot
    Open-ChatWindow
    Check ($draft.Visible -and $draft.Text -ceq 'Чернетка') 'Reopen with draft visible'
    Check (-not $buttons['Влад'].Enabled -and $buttons['Влад'].Text.EndsWith('Ви')) 'Self name fallback'
    $form.Hide()
    $id = [guid]::NewGuid().ToString()
    Write-Fixture "inbox\$id.json" @{id=$id;sender_id='00000005';sender_name='Дімасік';text='Вхідне 👋'}
    Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class ChatUIFocus { [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow(); }'
    $focus = [ChatUIFocus]::GetForegroundWindow()
    Receive-Incoming
    [Windows.Forms.Application]::DoEvents()
    Check ($popup.Visible -and -not $form.Visible) 'Popup opened composer'
    Check ($focus -eq [ChatUIFocus]::GetForegroundWindow()) 'Popup stole foreground'
    $screen = [Windows.Forms.Screen]::FromControl($popup).WorkingArea
    Check ($popup.Right -eq $screen.Right-12 -and $popup.Bottom -eq $screen.Bottom-12) 'Popup corner placement'
    Check ([IO.File]::Exists((Join-Path $testRoot "seen\$id.json"))) 'Inbox consumption'
    $toastBody = $popup.Controls['MessageBody']
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class ToastCaretProbe {
    [StructLayout(LayoutKind.Sequential)]
    private struct GuiState {
        public int size, flags;
        public IntPtr active, focus, capture, menu, move, caret;
        public int left, top, right, bottom;
    }
    [DllImport("user32.dll")] private static extern bool GetGUIThreadInfo(uint thread, ref GuiState info);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    public static bool HiddenOn(IntPtr handle) {
        GuiState info = new GuiState();
        info.size = Marshal.SizeOf(typeof(GuiState));
        return GetGUIThreadInfo(GetCurrentThreadId(), ref info) && info.focus == handle && (info.flags & 1) == 0;
    }
}
"@
    [void]$toastBody.Focus()
    $toastBody.Select(0,2)
    Check ($toastBody.SelectionLength -eq 2 -and [ToastCaretProbe]::HiddenOn($toastBody.Handle)) 'Toast selection must work with a hidden caret'
    $toastBody.Select(0,0)
    Check ($toastBody.ScrollBars -eq 'None' -and -not $popup.Controls['OpenJournalMessage']) 'Short toast has scrolling or truncation'
    $shortToastHeight = $popup.Height
    $toastCopy = $popup.Controls.Find('CopyMessage',$true)[0]
    Check ($toastCopy.Visible -and $toastCopy.Text -ceq 'Копіювати') 'Missing toast Copy action'
    Check ($toastCopy.Glyph -eq 'Copy' -and $toastCopy.AccessibleDescription.Contains('все повідомлення')) 'Toast copy hint'
    $toastCopy.PerformClick()
    Check ($copiedIdentity -ceq 'Вхідне 👋') 'Toast Copy lost the full message'
    Check ($toastCopy.Glyph -eq 'Done') 'Toast copy confirmation missing'
    $toastBody.Select(0,6)
    $toastCopy.PerformClick()
    Check ($copiedIdentity -ceq 'Вхідне') 'Toast Copy ignored the selection'
    $script:clipboardBusy = $true
    try { $toastCopy.PerformClick() } finally { $script:clipboardBusy = $false }
    Check ($toastCopy.Glyph -eq 'Copy' -and $toastCopy.Hint.Contains('повторити')) 'Failed copy showed success or omitted retry'
    $toastCopy.PerformClick()
    Check ($toastCopy.Glyph -eq 'Done') 'Clipboard retry did not succeed'
    $toastBody.Select(0,0)
    $script:hideAt = [datetime]::MinValue
    Receive-Incoming
    Check (-not $popup) 'Popup did not expire'
    $queuedId = [guid]::NewGuid().ToString()
    Write-Fixture "inbox/$queuedId.json" @{id=$queuedId;sender_id='00000005';sender_name='Дімасік';text="Рядок 1`nРядок 2"}
    $menu = New-ChatTrayMenu
    $tray = [Windows.Forms.NotifyIcon]::new()
    $chatIcon = [Drawing.SystemIcons]::Application
    $unreadIcon = [Drawing.SystemIcons]::Information
    Update-JournalTray
    Check ($tray.Icon -eq $unreadIcon -and $tray.Text.Contains('(2)') -and $menu.Items['Journal'].Text.Contains('(2)')) 'Unread tray count or icon missing'
    $journalItem = New-JournalMenuItem
    try { $journalItem.PerformClick() } finally { $journalItem.Dispose() }
    [Windows.Forms.Application]::DoEvents()
    Check ($historyWindow.Visible -and $historyWindow.Text -ceq 'Журнал повідомлень' -and -not $form.Visible) 'Tray action did not open the journal independently'
    $sentId = "sent-$($envelope.id)"
    $ordered = @($historyFeed.Controls | Where-Object Tag | Sort-Object Top | ForEach-Object Name)
    Check (($ordered -join ',') -ceq "$sentId,$id,$queuedId") 'All conversations must show each incoming and group send once, oldest first'
    Check ($historyCurrentId -ceq $id -and (Get-UnreadJournalIds).Count -eq 1 -and
        (Get-UnreadJournalIds).ContainsKey($queuedId)) 'Opening the oldest unread marked another row read'
    $row = $historyFeed.Controls[$queuedId]
    $historyBody = $row.Controls['MessageBody']
    $historyCopy = $row.Controls['CopyMessage']
    Check ($row.Controls['Sender'].Visible -and $historyBody.Visible -and $historyCopy.Visible -and
        $historyBody.ReadOnly -and $historyBody.Text -ceq "Рядок 1`r`nРядок 2") 'Incoming row lost sender, selectable full text or copy action'
    $historyCopy.PerformClick()
    Check ($copiedIdentity -ceq "Рядок 1`r`nРядок 2") 'Copy whole multiline message'
    $historyBody.Select(0,5)
    $historyCopy.PerformClick()
    Check ($copiedIdentity -ceq 'Рядок') 'Copy selected fragment'
    Check ($historyCopy.Glyph -eq 'Done' -and $historyCopy.AccessibleName -ceq 'Копіювати') 'Journal confirmation changed the action name'
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($historyCopy.Glyph -eq 'Done' -and $wait.ElapsedMilliseconds -lt 3000) {
        [Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 20
    }
    Check ($historyCopy.Glyph -eq 'Copy' -and $historyBody.SelectedText -ceq 'Рядок') 'Journal feedback did not reset cleanly'
    Receive-Incoming
    Check ($historyFeed.Controls[$queuedId].Controls['MessageBody'].SelectedText -ceq 'Рядок') 'Showing a notification disturbed archive selection'
    $historyWindow.Close()
    Open-ChatWindow
    $journalLink = $form.Controls.Find('JournalLink',$true)[0]
    Check ($journalLink.Visible -and $journalLink.Text -ceq 'Журнал повідомлень') 'Compact header missing journal'
    ([Windows.Forms.IButtonControl]$journalLink).PerformClick()
    [Windows.Forms.Application]::DoEvents()
    Check ($historyFeed.Controls[$sentId] -and $historyFeed.Controls[$id] -and $historyFeed.Controls[$queuedId]) 'Reopening lost history'
    Check (!(Get-UnreadJournalIds).Count) 'Reopen left incoming messages unread'
    Check ($tray.Icon -eq $chatIcon -and $menu.Items['Journal'].Text -ceq 'Журнал повідомлень') 'Reading the last unread entry did not clear tray feedback'
    Select-JournalPeer '00000005'
    Check ($historyFeed.Controls[$id] -and $historyFeed.Controls[$queuedId] -and !$historyFeed.Controls[$sentId]) 'Sender filter included unrelated recipients or hid incoming history'
    foreach ($target in '00000002','board') {
        Select-JournalPeer $target
        $rows = @($historyFeed.Controls | Where-Object Tag)
        Check ($rows.Count -eq 1 -and $rows[0].Name -ceq $sentId -and
            $rows[0].Controls['MessageBody'].Text -ceq ($envelope.text -replace "`n","`r`n")) "Group message missing or duplicated for $target"
        $statuses = $rows[0].Controls['TargetStatus'].Text
        Check ($statuses.Contains('Табло — не доставлено') -and
            $statuses.Contains('00000002 — доставлено')) "Group filter lost the old recipient ID or individual delivery states: $statuses"
    }
    $journalPath = Join-Path $testRoot "deliveries/$($envelope.id).json"
    $retryRecord = Read-ChatObject $journalPath
    $retried = $retryRecord.targets | Where-Object state -eq 'failed' | Select-Object -First 1
    $retried.state = 'pending'
    Write-ChatObject $journalPath $retryRecord
    Update-Journal
    Check ($historyPeers.SelectedItem.Id -ceq 'board' -and
        $historyFeed.Controls[$sentId].Controls['TargetStatus'].Text.Contains('очікує')) 'Retry did not refresh the selected group in place'
    $firstJournal = $historyWindow
    Set-ComposerMode $true
    Check $journalLink.Visible 'Expanded header missing journal'
    ([Windows.Forms.IButtonControl]$journalLink).PerformClick()
    Check ([object]::ReferenceEquals($firstJournal,$historyWindow)) 'Header opened a duplicate journal'
    $historyWindow.WindowState = 'Maximized'
    Check ($historyWindow.WindowState -eq 'Maximized' -and $null -eq $historyWindow.Region) 'Journal maximize'
    $historyWindow.WindowState = 'Normal'
    Check ($historyWindow.WindowState -eq 'Normal' -and $null -eq $historyWindow.Region) 'Journal restore reintroduced a binary clipping region'
    $historyWindow.WindowState = 'Minimized'
    Check ($historyWindow.WindowState -eq 'Minimized') 'Journal minimize'
    Show-History
    Check ($historyWindow.WindowState -eq 'Normal') 'Reopening minimized journal'
    $historyWindow.Close()
    Check ($null -eq $historyWindow) 'Journal close action'
    $popup.Close()
    $emoji = '👩🏽‍💻'
    for ($i = 1; $i -lt $emoji.Length; $i++) {
        Check ([OfficeChatToast]::PreviewPrefix("А${emoji}Б",1+$i) -ceq 'А…') 'Truncation split an emoji sequence'
    }
    $wrappedMessage = ('Перевірте оновлену схему та позначення на другому аркуші. ' * 8) + $emoji
    foreach ($action in 'OpenJournalMessage','SenderName') {
        $messageId = [guid]::NewGuid().ToString()
        $sample = if ($action -eq 'SenderName') { "Початок" + ("`n" * 512) + 'Кінець' } else { $wrappedMessage }
        Write-Fixture "inbox/$messageId.json" @{id=$messageId;sender_id='00000005';sender_name='Олена Коваль';text=$sample}
        Receive-Incoming
        $previewBody = $popup.Controls['MessageBody']
        Check ($previewBody.ScrollBars -eq 'None' -and $previewBody.Text.EndsWith('…')) 'Long toast must show an explicit shortened preview'
        Check ($popup.Height -gt $shortToastHeight -and $popup.Height -le $screen.Height / 3) 'Toast did not fit the working area'
        $popup.Controls.Find('CopyMessage',$true)[0].PerformClick()
        Check ($copiedIdentity -ceq ($sample -replace '\r?\n',[Environment]::NewLine)) 'Copy lost text beyond the preview'
        $previewBody.Select(0,4)
        $popup.Controls.Find('CopyMessage',$true)[0].PerformClick()
        Check ($copiedIdentity -ceq $previewBody.SelectedText) 'Long toast ignored selected text'
        if ($historyWindow) { Select-JournalPeer 'board' }
        ([Windows.Forms.IButtonControl]$popup.Controls.Find($action,$true)[0]).PerformClick()
        Check ($popup.IsDisposed -and $historyCurrentId -ceq $messageId -and
            $historyFeed.Controls[$messageId].Controls['MessageBody'].Text -ceq ($sample -replace '\r?\n',[Environment]::NewLine)) "Wrong or truncated journal message via $action"
    }
    $historyWindow.Close()
    $form.Hide()
    [void][IO.Directory]::CreateDirectory((Join-Path $testRoot 'failed'))
    $failedId = [guid]::NewGuid().ToString()
    Write-Fixture "failed/$failedId.json" @{id=$failedId;recipient_ids=@('00000005','board');text='recover me'}
    Write-Fixture "deliveries/$failedId.json" @{id=$failedId;targets=@(@{id='00000005';state='uncertain'},@{id='board';state='delivered'})}
    $draft.Clear()
    Restore-ChatDraft
    Check (($deliveryResults.Controls.Text -join [Environment]::NewLine).Contains('Табло — доставлено') -and ($deliveryResults.Controls.Text -join [Environment]::NewLine).Contains('доставку не підтверджено') -and -not $board.Enabled) 'Partial recovery hid or allowed resending delivered recipient'
    Check ($draft.Text -ceq 'recover me' -and -not $board.Checked -and -not $send.Enabled) 'Failed send recovery'
    Check $writeAll.Enabled 'Recovered draft with eligible peers disabled broadcast'
    $writeAll.PerformClick()
    Check ($buttons['Саша'].Checked -and -not $board.Checked -and -not $buttons['Олексій'].Checked) 'Recovered broadcast selected incorrect recipients'
    Check ($draft.Text -ceq 'recover me' -and $lastDelivery.id -ceq $failedId -and $lastDelivery.states.board -ceq 'delivered' -and [IO.File]::Exists($recoveredPath)) 'Broadcast lost the recovered draft or delivery state'
    Check (@(Get-ChildItem -LiteralPath (Join-Path $testRoot 'outbox') -File).Count -eq 1) 'Recovered broadcast queued another envelope'
    Submit-Draft
    $legacy = Get-JournalMessages @(Get-JournalFiles) | Where-Object id -eq "sent-$failedId"
    Check ($legacy.text -ceq 'recover me' -and $legacy.status.Count -eq 2 -and
        ![IO.File]::Exists((Join-Path $testRoot "failed/$failedId.json"))) 'Legacy resubmission lost original body or group results'
    $stop = New-Object Threading.ManualResetEvent($true)
    try { & (Join-Path $PSScriptRoot 'agent_chat_ui.ps1') -MailboxRoot $testRoot -ChatStopEvent $stop }
    finally { $stop.Dispose() }
    'Windows tray chat UI tests passed'
} finally {
    if ($tray) { $tray.Dispose() }
    if ($menu) { $menu.Dispose() }
    if ($trustWindow) { $trustWindow.Dispose() }
    if ($popup) { $popup.Dispose() }
    if ($form) { $form.Dispose() }
    $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if ([IO.Path]::GetDirectoryName($testRoot).TrimEnd('\') -eq $temp.TrimEnd('\') -and
        [IO.Path]::GetFileName($testRoot) -match '^office-chat-ui-[0-9a-f-]{36}$' -and [IO.Directory]::Exists($testRoot)) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
