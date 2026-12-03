#requires -Version 5.1
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ("chat-window-refresh-" + [guid]::NewGuid())
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $root

function Assert($ok,$message) { if (-not $ok) { throw $message } }
function Write-Fixture($path,$value) {
    [IO.File]::WriteAllText($path,($value | ConvertTo-Json -Depth 5 -Compress))
}
function Measure-Median($action,[int]$count) {
    $times = for ($i = 0; $i -lt $count; $i++) {
        (Measure-Command { & $action }).TotalMilliseconds
    }
    ($times | Sort-Object)[$count -shr 1]
}

try {
    Initialize-Mailbox
    [void][IO.Directory]::CreateDirectory((Join-Path $root trusted))
    $agents = @(for ($i = 0; $i -lt $seats.Count; $i++) {
        $peer = @{id=('{0:X8}' -f ($i+1)); name=$seats[$i].Aliases[0]; fingerprint=('{0:X2}' -f ($i+1))*32; trusted=$true; online=$true}
        Write-Fixture (Get-TrustBindingPath $peer.id) $peer
        $peer
    })
    $snapshot = @{self_id='FFFFFFFF'; self_fingerprint='FF'*32; agents=$agents; candidates=@()}
    $roster = Join-Path $root roster.json
    Write-Fixture $roster $snapshot
    [Windows.Forms.Application]::EnableVisualStyles()
    $build = (Measure-Command { New-ChatWindow }).TotalMilliseconds
    $script:invalidations = 0
    $grid.Add_Invalidated({ $script:invalidations++ })
    $script:gridPaints = 0
    $grid.Add_Paint({ $script:gridPaints++ })
    $first = (Measure-Command {
        Open-ChatWindow
        Assert ($gridPaints -gt 0) 'Cold open returned before the recipient grid painted'
        [Windows.Forms.Application]::DoEvents()
    }).TotalMilliseconds
    $firstInvalidations = $invalidations
    $script:invalidations = 0
    $reopen = Measure-Median {
        $form.Hide()
        $script:gridPaints = 0
        Open-ChatWindow
        Assert ($gridPaints -gt 0) 'Warm reopen returned before the recipient grid painted'
        [Windows.Forms.Application]::DoEvents()
    } 11
    $reopenInvalidations = $invalidations
    $script:invalidations = 0
    $poll = Measure-Median { Update-Seats; Update-DeliveryView; [Windows.Forms.Application]::DoEvents() } 31
    'Build {0:F2} ms, first open {1:F2} ms, hide/reopen {2:F2} ms, poll {3:F2} ms. Grid invalidations {4}/first, {5}/11 reopens, {6}/31 polls.' -f $build,$first,$reopen,$poll,$firstInvalidations,$reopenInvalidations,$invalidations

    $target = $agents[0]
    $button = $buttons[$seats[0].Name]
    $binding = Get-TrustBindingPath $target.id
    $button.Checked = $true
    Set-ComposerMode $true
    $draft.Text = 'fixture message'
    Assert $send.Enabled 'Verified recipient should permit sending'
    $stamp = [IO.File]::GetLastWriteTimeUtc($binding)
    $replacement = $target.Clone()
    $replacement.fingerprint = 'EE'*32
    Write-Fixture $binding $replacement
    [IO.File]::SetLastWriteTimeUtc($binding,$stamp)
    Submit-Draft
    Assert (-not $button.Checked -and -not $button.Enabled -and $draft.Text -ceq 'fixture message') 'Submission missed a changed binding'
    $outbox = Join-Path $root outbox
    Assert (@([IO.Directory]::GetFiles($outbox)).Count -eq 0) 'Stale selection wrote an envelope'
    Write-Fixture $binding $target
    Update-Seats
    Assert ($button.Enabled -and -not $button.Checked) 'Restored trust must require reselection'
    $button.Checked = $true
    $form.Hide()
    $snapshot.candidates = @($replacement)
    Write-Fixture $roster $snapshot
    Open-ChatWindow
    Assert (-not $button.Enabled -and -not $button.Checked) 'Reopen missed a conflicting candidate'
    $snapshot.candidates = @()
    $duplicate = $target.Clone()
    $duplicate.name = 'unassigned seat'
    $snapshot.agents = $agents + @($duplicate)
    Write-Fixture $roster $snapshot
    Update-Seats
    Assert (-not $button.Enabled) 'Duplicate ID outside the seating chart enabled a recipient'
    $snapshot.agents = $agents
    Write-Fixture $roster $snapshot
    Update-Seats
    $button.Checked = $true
    Submit-Draft
    $files = @([IO.Directory]::GetFiles($outbox))
    Assert ($files.Count -eq 1) 'Expected exactly one queued envelope'
    $queued = Read-ChatJson $files[0]
    Assert ($queued.recipient_ids.Count -eq 1 -and $queued.recipient_ids[0] -ceq $target.id -and $queued.text -ceq 'fixture message' -and $draft.TextLength -eq 0) 'Wrong queued message or draft state'
} finally {
    if ($form) { $form.Dispose() }
    $resolved = [IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($resolved) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($resolved) -like 'chat-window-refresh-*' -and [IO.Directory]::Exists($resolved)) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
