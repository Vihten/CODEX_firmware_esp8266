#requires -Version 5.1
# Run with Windows PowerShell -STA. Builds the actual WPF layer into a private mailbox fixture.
param([string]$FixtureDirectory)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Web.Extensions
$fixture=if($FixtureDirectory){$FixtureDirectory}else{Join-Path ([IO.Path]::GetTempPath()) ("office-journal-"+[guid]::NewGuid())}
$null=[IO.Directory]::CreateDirectory($fixture)
function Check($value,[string]$message) { if(!$value){throw $message} }
function Field($object,$name) { ,$object.GetType().GetField($name,'Instance,NonPublic,Public').GetValue($object) }
function InvokeFixture($object,$method,[object[]]$arguments) {
    $object.GetType().GetMethod($method,[Reflection.BindingFlags]'Instance,NonPublic').Invoke($object,$arguments)
}
function Wait-For([scriptblock]$condition,[string]$failure) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $frame=[Windows.Threading.DispatcherFrame]::new()
        [void]$dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{$frame.Continue=$false})
        [Windows.Threading.Dispatcher]::PushFrame($frame)
        $app.PollComposer()
        if(& $condition){return}
        Start-Sleep -Milliseconds 25
    } while($clock.Elapsed.TotalSeconds -lt 10)
    throw "$failure ($($app.ConversationId) $((Field $app 'composerStatus').Text) $((Field $app 'threadError').Text))"
}
function FindControl($element,[string]$id) {
    if($id -eq 'JournalItemsList' -and $element.GetType().Name -eq 'JournalItemsList'){return $element}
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
        $launch={
            $ErrorActionPreference='Stop'
            # Isolate WPF's dispatcher from the console host's message loop.
            $ui=[RunspaceFactory]::CreateRunspace()
            $ui.ApartmentState='STA'
            $ui.ThreadOptions='ReuseThread'
            $runner=[PowerShell]::Create()
            try {
                $ui.Open()
                $runner.Runspace=$ui
                [void]$runner.AddCommand($env:LF_JOURNAL_SCRIPT).AddParameter('FixtureDirectory',$env:LF_JOURNAL_FIXTURE)
                $runner.Invoke()
                if ($runner.HadErrors) { throw ($runner.Streams.Error -join [Environment]::NewLine) }
            } finally { $runner.Dispose(); $ui.Dispose() }
        }
        $env:LF_JOURNAL_SCRIPT=$PSCommandPath
        $env:LF_JOURNAL_FIXTURE=$fixture
        try {
            & (Join-Path $PSHOME 'powershell.exe') -MTA -NoProfile -ExecutionPolicy Bypass -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($launch.ToString())))
            if($LASTEXITCODE){throw "WPF fixture failed ($LASTEXITCODE)"}
        } finally { $env:LF_JOURNAL_SCRIPT=$null; $env:LF_JOURNAL_FIXTURE=$null }
        return
    }
    $dispatcher=[Windows.Threading.Dispatcher]::CurrentDispatcher
    $previousContext=[Threading.SynchronizationContext]::Current
    [Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new($dispatcher))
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
        $peer=@{id='12345678';name='Peer';fingerprint=('A'*64);trusted=$true;online=$true}
        Write-ChatObject "$MailboxRoot/roster.json" @{self_id='FFFFFFFF';self_name='Me';self_fingerprint=('C'*64);agents=@($peer);candidates=@()}
        Write-ChatObject "$MailboxRoot/trusted/12345678.json" $peer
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
    $leaf='release, notes for distributed controller validation v2026.12.tar.gz'
    $file=Join-Path $batch $leaf
    [IO.File]::WriteAllText($file,'test')
    [IO.File]::WriteAllText((Join-Path $folder 'nested/readme.txt'),'fixture')
    $progress=Join-Path $mailbox 'incoming-progress.json'
    $state=@{id=$id;sender_id='12345678';sender_name='Peer';phase='receiving';file_bytes=128;file_total=2048;bytes_per_second=64.5}
    [IO.File]::WriteAllText($progress,(ConvertTo-Json @{transfers=@($state)}))
    $app.PollInbox()
    $toast=Field $app 'inboxToast'
    Check $toast 'Expected incoming transfer toast'
    $label=FindControl $toast 'ToastTransferProgress'
    Check ($label.Text -eq ('Отримання · '+$type::FormatTransferProgress(128,2048,64.5))) 'Progress lost phase, speed or ETA'
    $bar=Field $app 'toastTransferBar'
    Check ($bar.IsVisible -and $bar.Value -eq 6.25) 'Missing visible transfer percentage'
    $state.phase='saving'
    $state.file_bytes=2048
    [IO.File]::WriteAllText($progress,(ConvertTo-Json @{transfers=@($state)}))
    [IO.File]::SetLastWriteTimeUtc($progress,[datetime]::UtcNow.AddSeconds(1))
    $app.PollInbox()
    Check ($label.Text -eq ('Збереження · '+$type::FormatTransferProgress(2048,2048,64.5))) 'Toast did not update in place'

    Check ($bar.Value -eq 100) 'Progress bar did not update in place'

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
    Check ((Field $app 'transfers').Count -eq 0) 'Receipt must supersede its progress snapshot immediately'
    $list=FindControl $group 'JournalItemsList'
    Check ($list.Items.Count -eq 2) 'Expected two roots in one toast'
    foreach($index in 0,1) {
        $item=$list.Items[$index]
        $list.ScrollIntoView($item)
        $list.UpdateLayout()
        $container=$list.ItemContainerGenerator.ContainerFromIndex($index)
        Check ($container.Content.Children.Count -eq 1) 'Toast uses a single attachment action'
        $name=FindControl $container 'AttachmentName'
        $open=FindControl $container 'OpenAttachment'
        $kind=if($index -eq 0){'FileGlyph'}else{'FolderGlyph'}
        Check ((FindControl $container $kind).IsVisible) 'Missing file or folder icon'
        Check ($name.Text.Replace(([char]0x200B).ToString(),'') -ceq $item.Name -and $name.ActualWidth -gt 0) 'Filename did not render in full'
        Check ($open.IsEnabled -and [Windows.Automation.AutomationProperties]::GetName($open) -ceq $item.Name) 'Missing named open action'
        $size=FindControl $container 'AttachmentSize'
        $expectedSize=if($index -eq 0){'4 Б'}else{'7 Б'}
        Check ($size.Text -ceq $expectedSize) "Missing attachment size for $($item.Name)"
        $path=InvokeFixture $app 'JournalFilePath' @($id,$item)
        $drag=InvokeFixture $app 'AttachmentDragData' @($id,$item)
        $paths=$drag.GetData([Windows.DataFormats]::FileDrop)
        Check ($paths.Count -eq 1 -and $paths[0] -ceq $path) 'Drag payload must contain the received root'
        Check ($path -eq (Join-Path $batch $item.Name)) 'Action lost original filename or folder'
    }
    # Exercise real measure/arrange on the toast, including a multi-part extension at narrow widths.
    foreach($width in 240,320) {
        $group.Width=$width
        $list.ScrollIntoView($list.Items[0])
        $group.UpdateLayout()
        $container=$list.ItemContainerGenerator.ContainerFromIndex(0)
        $name=FindControl $container 'AttachmentName'
        $start=$name.ContentStart.GetCharacterRect([Windows.Documents.LogicalDirection]::Forward)
        $end=$name.ContentEnd.GetCharacterRect([Windows.Documents.LogicalDirection]::Backward)
        Check ($name.Text.Replace(([char]0x200B).ToString(),'').EndsWith('.tar.gz') -and $end.Top -gt $start.Top) "Name did not wrap at width $width"
        $suffix=$name.ContentEnd.GetPositionAtOffset(-4).GetCharacterRect([Windows.Documents.LogicalDirection]::Forward)
        Check ([Math]::Abs($suffix.Top-$end.Top) -lt 1) 'Filename extension split across lines'
        Check ($end.Right -le $name.ActualWidth+1 -and $end.Bottom -le $name.ActualHeight+1) 'Wrapped extension clipped'
    }

    $sender=FindControl $group 'ToastSender'
    $sender.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $chat=Field $app 'composerWindow'
    Wait-For { $chat.IsVisible -and $app.ConversationId -ceq '12345678' -and (FindControl $chat $id) } 'Toast did not open receipt in its conversation'
    Check (!$group.IsVisible) 'Navigating to sender left receipt toast open'
    $card=FindControl $chat $id
    $roots=FindControl $card 'JournalItemsList'
    Check ($roots.Items.Count -eq 2) 'Conversation split the transfer or lost roots'
    $list=$roots
    $list.UpdateLayout()
    $reveal=FindControl ($list.ItemContainerGenerator.ContainerFromIndex(0)) 'RevealAttachment'
    Check ($reveal.Content -is [Windows.Shapes.Path] -and $reveal.ToolTip -ceq 'Показати в папці' -and
            [Windows.Automation.AutomationProperties]::GetName($reveal) -ceq $reveal.ToolTip) 'Reveal needs an icon, tooltip and accessible name'
    # Reveal a generated file without opening it. Verify the shell selection using Explorer automation.
    $shell=New-Object -ComObject Shell.Application
    $existing=@($shell.Windows() | ForEach-Object { $_.HWND })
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
    $list.ScrollIntoView($list.Items[1])
    $list.UpdateLayout()
    $folderOpen=FindControl ($list.ItemContainerGenerator.ContainerFromIndex(1)) 'OpenAttachment'
    $folderOpen.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $timer.Restart()
    do {
        foreach($window in $shell.Windows()) {
            try {
                if($window.Document.Folder.Self.Path -ieq $folder) {
                    $openedFolder=$true
                    if($existing -notcontains $window.HWND){$folderExplorer=$window}
                    break
                }
            } catch [Runtime.InteropServices.COMException] {}
        }
        if(!$openedFolder){Start-Sleep -Milliseconds 100}
    } while(!$openedFolder -and $timer.Elapsed.TotalSeconds -lt 10)
    Check $openedFolder 'Open action did not open received folder'
    [IO.File]::SetLastWriteTimeUtc($progress,[datetime]::UtcNow.AddSeconds(2))
    $app.PollInbox()
    Check (!(Field $app 'inboxToast')) 'Completed transfer toast reappeared'
    Check ((Field $app 'transfers').Count -eq 0) 'Rewritten snapshot resurrected an acknowledged transfer'
    [IO.File]::Delete($progress)
    $app.PollInbox()
    Check ((Field $app 'transfers').Count -eq 0) 'Mailbox retained stale transfer after snapshot removal'
    # Explorer took focus. Only an active conversation can send read receipts.
    [void]$chat.Activate()
    Wait-For { [IO.File]::Exists((Join-Path $mailbox "read/$id.json")) } 'Visible conversation did not mark receipt read'
    $legacyId=[guid]::NewGuid().ToString()
    $legacyPath=Join-Path $downloads 'legacy (1).txt'
    [IO.File]::WriteAllText($legacyPath,'test')
    $legacy=@{id=$legacyId;sender_fingerprint=('A'*64);sender_name='Peer';sender_id='12345678';text='';
        attachment=@{name='legacy.txt';path=$legacyPath;size=4;sha256=$hash}}
    [IO.File]::WriteAllText((Join-Path $mailbox "inbox/$legacyId.json"),(ConvertTo-Json $legacy -Depth 5))
    $app.PollInbox()
    Wait-For { $app.RefreshConversation(); FindControl $chat $legacyId } 'Legacy receipt missing in conversation'
    $entry=(Field (FindControl $chat $legacyId).Tag 'Entry')
    Check ($entry.Items.Count -eq 1 -and $entry.Items[0].Legacy) 'Legacy envelope lost attachment'
    Check ((InvokeFixture $app 'JournalFilePath' @($legacyId,$entry.Items[0])) -eq $legacyPath) 'Legacy collision suffix lost'
    Check ((FindControl (FindControl $chat $legacyId) 'AttachmentSize').Text -ceq '4 Б') 'Legacy descriptor size missing'
    $parser=[Web.Script.Serialization.JavaScriptSerializer]::new()
    $metadata=$parser.DeserializeObject('{"items":[{"name":"empty","size":0},{"name":"old.txt"},{"name":"part.bin","size":1536}]}')
    $sample=[Activator]::CreateInstance($entry.GetType(),[object[]]@($metadata))
    foreach($index in 0,1,2) {
        $caption=InvokeFixture $app 'JournalItemName' @($sample.Items[$index])
        $size=FindControl $caption 'AttachmentSize'
        if($index -eq 1){Check (!$size) 'Missing size appeared as zero'}
        else {
            $expected=if($index -eq 0){'0 Б'}else{'1,5 КБ'}
            Check ($size.Text -ceq $expected) 'Size lost zero, binary unit or locale'
        }
    }
    $sent=$parser.DeserializeObject('{"outgoing":true,"attachment_name":"sent.zip","attachment_size":2048}')
    $old=[Activator]::CreateInstance($entry.GetType(),[object[]]@($sent))
    Check ($old.Items.Count -eq 1 -and !$old.Items[0].Actionable -and $old.Items[0].Size -eq 2048) 'Legacy sent item lost size or gained a file action'
    Write-Output 'PASS WPF attachment icons, sizes, wrapping, accessible reveal, shell open, drag data, toast, progress and legacy receipt'
} finally {
    if($app){$window=Field $app 'inboxToast'; if($window){$window.Close()}}
    if($chat){$app.SaveOnExit();$chat.Close()}
    if($folderExplorer -and $folderExplorer.Document.Folder.Self.Path -ieq $folder){$folderExplorer.Quit()}
    if($fixtureExplorer -and $fixtureExplorer.Document.Folder.Self.Path -ieq $batch){$fixtureExplorer.Quit()}
    if($bootstrap){$bootstrap.Dispose()}
    if($rs){$rs.Dispose()}
    if($FixtureDirectory){[Threading.SynchronizationContext]::SetSynchronizationContext($previousContext)}
    if(!$FixtureDirectory){
        $actual=[IO.Path]::GetFullPath($fixture)
        if([IO.Path]::GetDirectoryName($actual) -ine [IO.Path]::GetTempPath().TrimEnd('\') -or
            [IO.Path]::GetFileName($actual) -notmatch '^office-journal-[a-f0-9-]{36}$'){throw 'Unexpected test directory'}
        Remove-Item -LiteralPath $actual -Recurse -Force
    }
}
