#requires -Version 5.1
# Run with Windows PowerShell -STA. Builds the actual WPF layer into a private mailbox fixture.
param([string]$FixtureDirectory)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Web.Extensions
$fixture=if($FixtureDirectory){$FixtureDirectory}else{Join-Path ([IO.Path]::GetTempPath()) ("office-journal-"+[guid]::NewGuid())}
$null=[IO.Directory]::CreateDirectory($fixture)
function Check($value,[string]$message) { if(!$value){throw $message} }
function Field($object,$name) { $object.GetType().GetField($name,'Instance,NonPublic,Public').GetValue($object) }
function InvokeFixture($object,$method,[object[]]$arguments) {
    $object.GetType().GetMethod($method,[Reflection.BindingFlags]'Instance,NonPublic').Invoke($object,$arguments)
}
function FindControl($element,[string]$id) {
    if([Windows.Automation.AutomationProperties]::GetAutomationId($element) -eq $id){ return $element }
    for($i=0;$i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($element);$i++){
        $found=FindControl ([Windows.Media.VisualTreeHelper]::GetChild($element,$i)) $id
        if($found){return $found}
    }
}
try {
    if(!$FixtureDirectory){
        & (Join-Path $PSScriptRoot 'wpf/build.ps1') -OutputDirectory $fixture
        $packed=[IO.File]::ReadAllText((Join-Path $fixture 'agent_chat_ui.ps1'))
        $exe=Join-Path $fixture 'OfficeChat.exe'
        $encoded=[regex]::Match($packed,"(?m)^\s*\`$packedExe = '([A-Za-z0-9+/=]+)'").Groups[1].Value
        [IO.File]::WriteAllBytes($exe,[Convert]::FromBase64String($encoded))
        & (Join-Path $PSHOME 'powershell.exe') -STA -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -FixtureDirectory $fixture
        if($LASTEXITCODE){throw "WPF fixture failed ($LASTEXITCODE)"}
        return
    }
    $asm=[Reflection.Assembly]::LoadFrom((Join-Path $fixture 'OfficeChat.exe'))
    $type=$asm.GetType('OfficeChat.ChatApp')
    $app=[Activator]::CreateInstance($type,$true)
    $mailbox=Join-Path $fixture 'mailbox'
    $downloads=Join-Path $fixture 'Downloads'
    $app.Root=$mailbox
    $rs=[RunspaceFactory]::CreateRunspace()
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('InstallDirectory',$PSScriptRoot)
    $rs.SessionStateProxy.SetVariable('MailboxRoot',$mailbox)
    $rs.SessionStateProxy.SetVariable('fixtureDownloads',$downloads)
    $bootstrap=[PowerShell]::Create()
    $bootstrap.Runspace=$rs
    $null=$bootstrap.AddScript({
        $ErrorActionPreference='Stop'
        . (Join-Path $InstallDirectory 'agent_chat_ui.ps1') -MailboxRoot $MailboxRoot
        . (Join-Path $InstallDirectory 'wpf/Bridge.ps1')
        Initialize-ChatMailbox $MailboxRoot
        # Redirect only the Downloads location through the production resolver's fixture argument.
        $global:downloadsResolver=(Get-Command Get-ChatDownloadsDirectory).ScriptBlock
        function global:Get-ChatDownloadsDirectory { & $global:downloadsResolver $fixtureDownloads }
    },$false).Invoke()
    if($bootstrap.HadErrors){throw ($bootstrap.Streams.Error -join [Environment]::NewLine)}
    $type.GetField('backend','NonPublic,Instance').SetValue($app,$rs)
    $id=[guid]::NewGuid().ToString()
    $batch=Join-Path $downloads "Офісний чат/Transfer $id"
    $folder=Join-Path $batch 'project'
    $null=[IO.Directory]::CreateDirectory((Join-Path $folder 'nested'))
    $leaf='release, notes.tar.gz'
    $file=Join-Path $batch $leaf
    [IO.File]::WriteAllText($file,'test')
    [IO.File]::WriteAllText((Join-Path $folder 'nested/readme.txt'),'fixture')
    $progress=Join-Path $mailbox 'incoming-progress.json'
    $state=@{id=$id;sender_id='12345678';sender_name='Peer';phase='receiving';file_bytes=128;file_total=2048;bytes_per_second=64.5}
    [IO.File]::WriteAllText($progress,(ConvertTo-Json @{transfers=@($state)}))
    $app.ShowJournal($null)
    $journal=Field $app 'journalWindow'
    $app.PollInbox()
    $journalLabel=Field $app 'journalProgress'
    Check ($journalLabel.Text -like 'Peer · Отримання*') 'Journal is missing active incoming transfer'
    $toast=Field $app 'inboxToast'
    Check $toast 'Expected incoming transfer toast'
    $label=FindControl $toast 'ToastTransferProgress'
    Check ($label.Text -eq ('Отримання · '+$type::FormatTransferProgress(128,2048,64.5))) 'Progress lost phase, speed or ETA'
    $state.phase='saving'
    $state.file_bytes=2048
    [IO.File]::WriteAllText($progress,(ConvertTo-Json @{transfers=@($state)}))
    [IO.File]::SetLastWriteTimeUtc($progress,[datetime]::UtcNow.AddSeconds(1))
    $app.PollInbox()
    Check ($label.Text -eq ('Збереження · '+$type::FormatTransferProgress(2048,2048,64.5))) 'Toast did not update in place'

    $hash=(Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant()
    $row=@{id=$id;sender_name='Peer';sender_id='12345678';sender_fingerprint=('A'*64);text='Fixture group';
        manifest_sha256=('a'*64);attachment=$null;attachments=@(
            @{name=$leaf;size=4;sha256=$hash;path=$file;directory=$false},
            @{name='project';size=7;sha256=$null;path=$folder;directory=$true})}
    $row.attachment=$row.attachments[0]
    [IO.File]::WriteAllText((Join-Path $mailbox "inbox/$id.json"),(ConvertTo-Json $row -Depth 6))
    $app.PollInbox()
    $group=Field $app 'inboxToast'
    Check ($group -and $group -ne $toast -and !$toast.IsVisible) 'Completion must replace the progress toast'
    $group.UpdateLayout()
    Check ([IO.File]::Exists((Join-Path $mailbox "seen/$id.json"))) 'InboxShown did not acknowledge receipt'
    Check ([IO.File]::Exists((Join-Path $mailbox "unread/$id.json"))) 'Toast did not create an unread ticket'
    Check ($journalLabel.Text -eq '') 'Receipt must supersede its progress snapshot immediately'
    $list=$group.Content.Child.Children | Where-Object {$_ -is [Windows.Controls.ListBox]}
    Check ($list.Items.Count -eq 2) 'Expected two roots in one toast'
    foreach($index in 0,1) {
        $item=$list.Items[$index]
        $container=$list.ItemContainerGenerator.ContainerFromIndex($index)
        Check ($container.Content.Children.Count -eq 3) 'Missing copy, reveal, or open control'
        Check ($container.Content.Children[2].Content.ActualWidth -gt 0) 'Filename did not render'
        $path=InvokeFixture $app 'JournalFilePath' @($id,$item)
        Check ($path -eq (Join-Path $batch $item.Name)) 'Action lost original filename or folder'
    }
    $fileCaption=$list.ItemContainerGenerator.ContainerFromIndex(0).Content.Children[2].Content
    Check ($fileCaption.Children[0].Text -eq '.gz') 'Filename extension must remain visible'
    # Reveal a generated file without opening it. Verify the shell selection using Explorer automation.
    $shell=New-Object -ComObject Shell.Application
    $existing=@($shell.Windows() | ForEach-Object { $_.HWND })
    $reveal=$list.ItemContainerGenerator.ContainerFromIndex(0).Content.Children[1]
    $reveal.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        foreach($window in $shell.Windows()){
            try {
                if($window.Document.Folder.Self.Path -ieq $batch){
                    if($existing -notcontains $window.HWND){$fixtureExplorer=$window}
                    $selected=@($window.Document.SelectedItems() | ForEach-Object { $_.Path })
                    if($selected -contains $file){break}
                }
            } catch [Runtime.InteropServices.COMException] {}
        }
        if($selected -contains $file){break}
        Start-Sleep -Milliseconds 100
    } while($timer.Elapsed.TotalSeconds -lt 10)
    Check ($selected -contains $file) 'Explorer did not select the received file'
    $app.ShowJournal($id)
    $journal.UpdateLayout()
    $card=FindControl $journal $id
    $roots=$card.Child.Children | Where-Object {$_ -is [Windows.Controls.ListBox]}
    Check ($roots.Items.Count -eq 2) 'Journal split the transfer or lost roots'
    $group.Close()
    [IO.File]::SetLastWriteTimeUtc($progress,[datetime]::UtcNow.AddSeconds(2))
    $app.PollInbox()
    Check (!(Field $app 'inboxToast')) 'Completed transfer toast reappeared'
    Check ($journalLabel.Text -eq '') 'Rewritten snapshot resurrected an acknowledged transfer'
    [IO.File]::Delete($progress)
    $app.PollInbox()
    Check ($journalLabel.Text -eq '') 'Journal retained stale transfer after snapshot removal'
    Check ([IO.File]::Exists((Join-Path $mailbox "read/$id.json"))) 'Journal did not mark receipt read'
    $legacyId=[guid]::NewGuid().ToString()
    $legacyPath=Join-Path $downloads 'legacy (1).txt'
    [IO.File]::WriteAllText($legacyPath,'test')
    $legacy=@{id=$legacyId;sender_name='Peer';sender_id='12345678';text='';
        attachment=@{name='legacy.txt';path=$legacyPath;size=4;sha256=$hash}}
    [IO.File]::WriteAllText((Join-Path $mailbox "inbox/$legacyId.json"),(ConvertTo-Json $legacy -Depth 5))
    $app.PollInbox()
    $app.ShowJournal($legacyId)
    $entry=Field (FindControl $journal $legacyId).Tag 'Message'
    Check ($entry.Items.Count -eq 1 -and $entry.Items[0].Legacy) 'Legacy envelope lost attachment'
    Check ((InvokeFixture $app 'JournalFilePath' @($legacyId,$entry.Items[0])) -eq $legacyPath) 'Legacy collision suffix lost'
    Write-Output 'Journal transfer WPF checks passed.'
} finally {
    if($app){$window=Field $app 'inboxToast'; if($window){$window.Close()}}
    if($journal){$journal.Close()}
    if($fixtureExplorer -and $fixtureExplorer.Document.Folder.Self.Path -ieq $batch){$fixtureExplorer.Quit()}
    if($bootstrap){$bootstrap.Dispose()}
    if($rs){$rs.Dispose()}
    if(!$FixtureDirectory){
        $actual=[IO.Path]::GetFullPath($fixture)
        if([IO.Path]::GetDirectoryName($actual) -ine [IO.Path]::GetTempPath().TrimEnd('\') -or
            [IO.Path]::GetFileName($actual) -notmatch '^office-journal-[a-f0-9-]{36}$'){throw 'Unexpected test directory'}
        Remove-Item -LiteralPath $actual -Recurse -Force
    }
}
