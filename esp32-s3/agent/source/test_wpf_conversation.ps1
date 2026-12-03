#requires -Version 5.1
# Exercise WPF layout and dispatcher behavior with a deterministic, isolated Bridge.
param([string]$Fixture)
$ErrorActionPreference='Stop'
if (!$Fixture) {
    $dir=Join-Path ([IO.Path]::GetTempPath()) ("office-thread-"+[guid]::NewGuid())
    try {
        & "$PSScriptRoot/wpf/build.ps1" -OutputDirectory $dir
        $packed=[IO.File]::ReadAllText((Join-Path $dir 'agent_chat_ui.ps1'))
        $encoded=[regex]::Match($packed,'(?m)^\s*\$packedExe = ''([A-Za-z0-9+/=]+)''').Groups[1].Value
        [IO.File]::WriteAllBytes((Join-Path $dir 'OfficeChat.exe'),[Convert]::FromBase64String($encoded))
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -Fixture $dir
        if($LASTEXITCODE){throw "Conversation fixture failed ($LASTEXITCODE)"}
    } finally {
        $actual=[IO.Path]::GetFullPath($dir)
        if([IO.Path]::GetDirectoryName($actual) -ine [IO.Path]::GetTempPath().TrimEnd('\') -or
            [IO.Path]::GetFileName($actual) -notmatch '^office-thread-[a-f0-9-]{36}$'){throw 'Unexpected fixture path'}
        if(Test-Path -LiteralPath $actual){Remove-Item -LiteralPath $actual -Recurse -Force}
    }
    return
}

Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$dispatcher=[Windows.Threading.Dispatcher]::CurrentDispatcher
[Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new($dispatcher))
function Pump {
    $frame=[Windows.Threading.DispatcherFrame]::new()
    $null=$dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{$frame.Continue=$false})
    [Windows.Threading.Dispatcher]::PushFrame($frame)
}
function Until([scriptblock]$condition,[string]$failure) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do { Pump; if (& $condition) {return}; Start-Sleep -Milliseconds 15 } while($timer.Elapsed.TotalSeconds -lt 12)
    throw "$failure ($((Field 'threadError').Text))"
}
function Check($value,[string]$failure){if(!$value){throw $failure}}
function Field($name){ ,$type.GetField($name,'Instance,NonPublic').GetValue($app) }
function SelectPeer($peer){
    $type.GetProperty('ConversationId').GetSetMethod($true).Invoke($app,@($peer))
    $app.RefreshConversation()
}
function ById($element,$id) {
    if([Windows.Automation.AutomationProperties]::GetAutomationId($element) -ceq $id){return $element}
    for($i=0;$i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($element);$i++){
        $found=ById ([Windows.Media.VisualTreeHelper]::GetChild($element,$i)) $id
        if($found){return $found}
    }
}
function Click($button){$button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))}
$type=[Reflection.Assembly]::LoadFrom((Join-Path $Fixture 'OfficeChat.exe')).GetType('OfficeChat.ChatApp')
$app=[Activator]::CreateInstance($type,$true)
$app.Root=$Fixture
$peer='12345678'
$other='AABBCCDD'
$sent='sent-'+[guid]::NewGuid().ToString()
$transferId=[guid]::NewGuid().ToString()
$read=[Collections.Concurrent.ConcurrentDictionary[string,int]]::new()
$calls=[Collections.Concurrent.ConcurrentDictionary[string,int]]::new()
$rows=@(foreach($i in 1..46){
    @{id=[guid]::NewGuid().ToString();conversation_id=$peer;sender_name='Робоче місце';text="Повідомлення $i";
      received=[datetimeoffset]::Now.AddMinutes($i-100).ToString('o');unread=$true;outgoing=$false}
})
$rows[44]=@{id='sent-'+[guid]::NewGuid().ToString();conversation_id=$peer;sender_name='Ви';text='Чернетка';
    received=[datetimeoffset]::Now.AddSeconds(-20).ToString('o');outgoing=$true;can_recover=$true;items=@(@{name='archive.zip';kind='file'})}
$rows+=@{id=$sent;conversation_id=$peer;sender_name='Ви';text='Надіслано';received=[datetimeoffset]::Now.ToString('o');
    outgoing=$true;targets=@(@{id=$peer;state='failed';can_retry=$true;file_error='peer-offline'});
    items=@(@{name='report.pdf';key='0';kind='file'})}
$group=[guid]::NewGuid().ToString()
$rows+=@{id=$group;conversation_id='all';sender_name='Колега';text='Усі';received=[datetimeoffset]::Now.ToString('o');unread=$true}
$rows+=@{id=$other;conversation_id=$other;sender_name='Інший';text='Приватне';received=[datetimeoffset]::Now.ToString('o');unread=$true}
$progress=@{id=$transferId;sender_id=$peer;sender_name='Колега';file_total=100000;file_bytes=30000;bytes_per_second=12500}
[IO.File]::WriteAllText((Join-Path $Fixture 'incoming-progress.json'),'{}')
$rs=[RunspaceFactory]::CreateRunspace()
try {
    $rs.Open()
    foreach($key in 'rows','read','calls','progress'){$rs.SessionStateProxy.SetVariable($key,(Get-Variable $key -ValueOnly))}
    $init=[PowerShell]::Create(); $init.Runspace=$rs
    $null=$init.AddScript({
        function global:Invoke-WpfChatAction($Action,$Arguments) {
            $calls[$Action]=1+$calls[$Action]
            switch($Action){
                ConversationSnapshot {
                    foreach($row in $rows){if($read.ContainsKey($row.id)){$row.unread=$false}}
                    $data=@{messages=$rows}
                }
                IncomingProgress {$data=@{transfers=@($progress)}}
                MarkRead {$read[$Arguments[0]]=1;$data=@{}}
                'composer-retry' {$calls[($Arguments -join '/')]=1;$data=@{}}
                default {throw "Unexpected action $Action"}
            }
            @{ok=$true;data=$data} | ConvertTo-Json -Depth 8 -Compress
        }
    },$false).Invoke()
    $init.Dispose()
    $type.GetField('backend','NonPublic,Instance').SetValue($app,$rs)
    $pane=$app.BuildConversationPane()
    $window=[Windows.Window]::new(); $window.Content=$pane; $window.Width=420; $window.Height=340
    SelectPeer $peer
    Until { (Field 'threadCards').ContainsKey($sent) -and !(Field 'threadLoading') } 'Initial snapshot missing'
    Check ($read.Count -eq 0) 'Hidden pane acknowledged unread rows'
    $window.Show(); $null=$window.Activate()
    Until { $read.Count -gt 0 -and !(Field 'threadLoading') -and !(Field 'threadMarking') } 'Active viewport did not acknowledge read'
    Check (!$read.ContainsKey($rows[0].id) -and !$read.ContainsKey($other) -and !$read.ContainsKey($group)) 'Read leaked outside selected viewport'
    $cards=Field 'threadCards'
    $out=$cards[$sent]; $scroll=Field 'threadScroll'
    Check ($out.HorizontalAlignment -eq 'Right' -and $cards[$rows[45].id].HorizontalAlignment -eq 'Left') 'Wrong bubble alignment'
    Check ($out.ActualWidth -le $scroll.ViewportWidth) 'Bubble overflows narrow pane'
    $actionable=$out.Child.Children | Where-Object {$_ -is [Windows.Controls.DockPanel]} | Select-Object -Last 1
    Check (@($actionable.Children | Where-Object {$_ -is [Windows.Controls.Button]}).Count -ge 2) 'Outgoing keyed attachment lost its actions'
    $legacy=$cards[$rows[44].id]
    Check (ById $legacy 'RecoverDraft') 'Legacy failed bubble lacks recovery action'
    $oldFile=$legacy.Child.Children | Where-Object {$_ -is [Windows.Controls.DockPanel]} | Select-Object -Last 1
    Check (@($oldFile.Children | Where-Object {$_ -is [Windows.Controls.Button]}).Count -eq 0) 'Unkeyed outgoing attachment offered a file action'
    $bar=ById $pane 'TransferProgress'
    Check ($bar.Value -eq 30000 -and $bar.Maximum -eq 100000) 'Missing transfer fraction'
    Check ([Windows.Automation.AutomationProperties]::GetName($bar) -match 'КБ/с') 'Missing humanized transfer speed'
    $body=ById $out 'MessageBody'
    $null=$body.Focus(); $body.Select(0,3)
    $before=$calls['ConversationSnapshot']; $offset=$scroll.VerticalOffset
    1..4 | ForEach-Object {$app.RefreshConversation(); Pump}
    Check ($calls['ConversationSnapshot'] -eq $before -and $body.IsKeyboardFocused -and $body.SelectionLength -eq 3 -and
        $scroll.VerticalOffset -eq $offset) 'Idle refresh changed snapshot, scroll, selection or focus'
    $null=[IO.Directory]::CreateDirectory((Join-Path $Fixture 'inbox'))
    $app.RefreshConversation()
    Until {$calls['ConversationSnapshot'] -gt $before -and !(Field 'threadLoading')} 'Changed mailbox did not refresh'
    Check ($body.IsKeyboardFocused -and $body.SelectionLength -eq 3 -and $out -eq $cards[$sent] -and
        $scroll.VerticalOffset -eq $offset) 'Mailbox refresh displaced an unchanged bubble'
    $retry=ById $out ("Retry"+$peer); Check $retry 'Retry action missing'; Click $retry
    Until {$calls.ContainsKey(($sent.Substring(5)+'/'+$peer))} 'Retry routed to wrong target'
    Until {!(Field 'threadLoading') -and !(Field 'threadMarking')} 'Retry refresh pending'
    $window.Width=840; $window.UpdateLayout()
    Check ($out.ActualWidth -le 580) 'Wide layout lost its line-length limit'
    $scroll.ScrollToTop()
    Until {$cards.ContainsKey($rows[0].id)} 'Ordinary scrolling did not load older history'
    Check ($scroll.VerticalOffset -gt 0) 'Older batch displaced viewport anchor'
    SelectPeer 'all'
    Until {$cards.ContainsKey($group) -and !$cards.ContainsKey($sent)} 'Group contains direct history'
    Check (!(ById $pane 'TransferProgress')) 'Transfer leaked across threads'
    Write-Output 'Conversation pane WPF checks passed.'
} finally {
    if($window){$window.Close()}
    $rs.Dispose()
}
