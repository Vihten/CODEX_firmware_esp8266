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
    throw "$failure (active=$($window.IsActive), read=$($read.Count), offset=$((Field 'threadScroll').VerticalOffset), $((Field 'threadError').Text))"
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
      received=([datetimeoffset][datetime]::Today.AddDays(-2).AddHours(12).AddMinutes($i)).ToString('o');unread=$true;outgoing=$false}
})
# Older history spans several windows and includes variable-height bubbles.
$rows[0].received=([datetimeoffset][datetime]::Today.AddDays(-4)).ToString('o')
$rows+=@(foreach($i in 1..100){
    @{id=[guid]::NewGuid().ToString();conversation_id=$peer;sender_name='Peer';text=("older $i " * (1+$i%12));
      received=([datetimeoffset][datetime]::Today.AddDays(-3).AddMinutes($i)).ToString('o');unread=$true;outgoing=$false}
})
$rows[44]=@{id='sent-'+[guid]::NewGuid().ToString();conversation_id=$peer;sender_name='Ви';text='Чернетка';
    received=[datetimeoffset]::Now.AddSeconds(-20).ToString('o');outgoing=$true;can_recover=$true;items=@(@{name='archive.zip';kind='file'})}
$rows+=@{id=$sent;conversation_id=$peer;sender_name='Ви';text=([string][char]0x2063+'⟦a⟧'+[char]0x2063+'Надіслано');received=[datetimeoffset]::Now.ToString('o');
    outgoing=$true;targets=@(@{id=$peer;state='failed';can_retry=$true;file_error='peer-offline'});
    items=@(@{name='report.pdf';key='0';kind='file'})}
$group=[guid]::NewGuid().ToString()
$rows+=@{id=$group;conversation_id='all';sender_name='Колега';text='Усі';received=[datetimeoffset]::Now.ToString('o');unread=$true}
$rows+=@{id=$other;conversation_id=$other;sender_name='Інший';text='Приватне';received=[datetimeoffset]::Now.ToString('o');unread=$true}
$boardCopy='sent-'+[guid]::NewGuid().ToString()
$legacyCopy='sent-'+[guid]::NewGuid().ToString()
$rows+=@{id=$boardCopy;conversation_id=$other;outgoing=$true;text='Копія';received=[datetimeoffset]::Now.ToString('o');targets=@(
    @{id=$other;name='ПК';state='delivered';read=$true},@{id='board';name='Табло';state='failed';can_retry=$true})}
$rows+=@{id=$legacyCopy;conversation_id=$other;outgoing=$true;text='Архів';received=[datetimeoffset]::Now.ToString('o');
    status=@('ПК — доставлено','Табло — не доставлено')}
$groupTransfer='sent-'+[guid]::NewGuid().ToString()
$secondTransfer='sent-'+[guid]::NewGuid().ToString()
foreach($transfer in $groupTransfer,$secondTransfer){
    $rows+=@{id=$transfer;conversation_id='all';sender_name='Ви';text='Звіт';received=[datetimeoffset]::Now.ToString('o');outgoing=$true;
        items=@(@{name='report.pdf';kind='file';size=2048});targets=@(
        @{id=$peer;name='Ірина';state='pending';file_phase='sending';file_bytes=1024;file_total=2048;bytes_per_second=200;can_cancel=$true},
        @{id=$other;name='Олег';state='delivered';file_total=2048;file_bytes=2048;can_cancel=$false})}
}
$sep=[string][char]0x2063
$tapback=[guid]::NewGuid().ToString()
$rows+=@{id=$tapback;conversation_id=$peer;sender_name='Робоче місце';text=($sep+'⟦r:'+$rows[45].id+':👍⟧'+$sep+'Реагує 👍');received=[datetimeoffset]::Now.AddSeconds(-30).ToString('o');unread=$true;outgoing=$false}
$otherTapback=[guid]::NewGuid().ToString()
$rows+=@{id=$otherTapback;conversation_id=$other;sender_name='Інший';text=($sep+'⟦r:'+$other+'-0000-0000-0000-000000000000:👍⟧'+$sep+'Реагує 👍');received=[datetimeoffset]::Now.ToString('o');unread=$true;outgoing=$false}
$replyId=[guid]::NewGuid().ToString()
$rows+=@{id=$replyId;conversation_id=$peer;sender_name='Робоче місце';text=($sep+'⟦q:'+$rows[45].id+'⟧'+$sep+'» Робоче місце: Повідомлення 46'+"`n"+'Так, згоден');received=[datetimeoffset]::Now.AddSeconds(-25).ToString('o');outgoing=$false}
$forwardId=[guid]::NewGuid().ToString()
$rows+=@{id=$forwardId;conversation_id=$peer;sender_name='Робоче місце';text=($sep+'⟦f⟧'+$sep+'↪ Переслано від Олег'+"`n"+'Нарада о 15:00');received=[datetimeoffset]::Now.AddSeconds(-24).ToString('o');outgoing=$false}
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
                'airdrop-pause' {$calls['pause/'+($Arguments -join '/')]=1;$data=@{}}
                'composer-cancel' {$calls['cancel/'+($Arguments -join '/')]=1;$data=@{}}
                'composer-retry' {$calls[($Arguments -join '/')]=1;$data=@{}}
                default {throw "Unexpected action $Action"}
            }
            @{ok=$true;data=$data} | ConvertTo-Json -Depth 8 -Compress
        }
    },$false).Invoke()
    $init.Dispose()
    $type.GetField('backend','NonPublic,Instance').SetValue($app,$rs)
    $pane=$app.BuildConversationPane()
    $window=[Windows.Window]::new(); $window.Content=$pane; $window.Width=420; $window.Height=500
    SelectPeer $peer
    Until { (Field 'threadCards').ContainsKey($sent) -and !(Field 'threadLoading') } 'Initial snapshot missing'
    Check ($read.Count -eq 0) 'Hidden pane acknowledged unread rows'
    $window.Show(); $null=$window.Activate()
    $window.UpdateLayout()
    $initialScroll=Field 'threadScroll'
    $initialScroll.ScrollToVerticalOffset($initialScroll.ScrollableHeight/2)
    $window.UpdateLayout()
    Until { $app.RefreshConversation(); $read.Count -gt 0 -and !(Field 'threadMarking') } 'Active viewport did not acknowledge read'
    Check (!$read.ContainsKey($rows[0].id) -and !$read.ContainsKey($other) -and !$read.ContainsKey($group)) 'Read leaked outside selected viewport'
    Check ($read.ContainsKey($tapback)) 'Tapback without a bubble stayed unread'
    Check (!$read.ContainsKey($otherTapback)) 'Tapback read outside its conversation'
    $initialScroll.ScrollToEnd(); $window.UpdateLayout(); Pump
    Until {!(Field 'threadLoading') -and !(Field 'threadMarking')} 'Viewport did not settle'
    $cards=Field 'threadCards'
    $replyCard=$cards[$replyId]; $forwardCard=$cards[$forwardId]
    Check ($replyCard -and (ById $replyCard 'MessageQuote') -and $replyCard.Tag.Entry.Text -ceq 'Так, згоден' -and
        $replyCard.Tag.Entry.QuoteId -ceq $rows[45].id.ToLowerInvariant() -and $replyCard.Tag.Entry.QuoteLine -ceq 'Робоче місце: Повідомлення 46') 'Reply quote not rendered apart from its text'
    Check ($forwardCard -and (ById $forwardCard 'MessageForwarded').Text -ceq '↪ Переслано від Олег' -and $forwardCard.Tag.Entry.Text -ceq 'Нарада о 15:00') 'Forward header not rendered apart from its text'
    $flags=[Reflection.BindingFlags]'Static,NonPublic'
    $mark=$type.GetMethod('QuoteMark',$flags).Invoke($null,@($rows[45].id,'Ірина: Привіт 👋'))
    $parts=[object[]]@(($mark+'Відповідь'),$null,$null,$null)
    $rest=$type.GetMethod('StripContext',$flags).Invoke($null,$parts)
    Check ($rest -ceq 'Відповідь' -and $parts[1] -ceq $rows[45].id -and $parts[2] -ceq 'Ірина: Привіт 👋') 'Reply mark does not round-trip'
    $parts=[object[]]@(($type.GetMethod('ForwardMark',$flags).Invoke($null,@('Олег'))),$null,$null,$null)
    $rest=$type.GetMethod('StripContext',$flags).Invoke($null,$parts)
    Check ($rest -ceq '' -and $parts[3] -ceq 'Олег') 'Forward mark without text does not round-trip'
    Check ($type.GetMethod('ShortLine',$flags).Invoke($null,@(('👍'*50),40)).Length -le 80) 'Snippet not shortened by text elements'
    $out=$cards[$sent]; $scroll=Field 'threadScroll'
    $badge=ById $out 'AnonymousMessageIcon'
    Check ($badge -and $badge.IsVisible -and $badge.ToolTip -ceq 'Надіслано анонімно' -and
        [Windows.Automation.AutomationProperties]::GetName($badge) -ceq $badge.ToolTip) 'Missing anonymous message indicator'
    Check (!(ById $forwardCard 'AnonymousMessageIcon')) 'Ordinary forward marked anonymous'
    Check ($out.HorizontalAlignment -eq 'Right' -and $cards[$rows[45].id].HorizontalAlignment -eq 'Left') 'Wrong bubble alignment'
    Check ($out.ActualWidth -le $scroll.ViewportWidth) 'Bubble overflows narrow pane'
    $actionable=ById $out 'OpenAttachment'
    Check ($actionable -and (ById $out 'RevealAttachment')) 'Outgoing keyed attachment lost its actions'
    $legacy=$cards[$rows[44].id]
    Check (ById $legacy 'RecoverDraft') 'Legacy failed bubble lacks recovery action'
    $oldFile=ById $legacy 'OpenAttachment'
    Check (!$oldFile) 'Unkeyed outgoing attachment offered a file action'
    $active=$cards["incoming-$peer-$transferId"]
    Check ($active -and $active.Parent -eq (Field 'threadFeed')) 'Incoming transfer is outside the scrollable history'
    Check ($out.Sender.Visibility -eq 'Collapsed' -and $active.Sender.Visibility -eq 'Collapsed') 'Direct bubbles expose sender names'
    Check ((ById $out 'TargetStatus').Text -notmatch $peer) 'Direct receipt shows peer name'
    Check ($out.Stamp.Text -match '^\d{2}:\d{2}$') 'Time contains a date or extra metadata'
    $days=@((Field 'threadDays').GetEnumerator() | Sort-Object Key | ForEach-Object Value)
    $today=[datetime]::Today
    Check ($days.Count -eq 2 -and $days[0].Text -ceq $today.AddDays(-2).ToString('dd.MM.yyyy') -and
        $days[1].Text -ceq 'Сьогодні') 'Expected a dated history separator and Сьогодні'
    $rollover=$type.GetMethod('RefreshThreadDays',[Reflection.BindingFlags]'Instance,NonPublic')
    $null=$rollover.Invoke($app,@($today.AddDays(1)))
    Check ($days[1].Text -ceq 'Вчора') 'Midnight did not relabel the existing today separator'
    $null=$rollover.Invoke($app,@($today.AddDays(2)))
    Check ($days[1].Text -ceq $today.ToString('dd.MM.yyyy')) 'Former yesterday did not become a date'
    $snapshotCalls=$calls['ConversationSnapshot']
    $app.RefreshConversation()
    Check ($days[1].Text -ceq 'Сьогодні' -and $calls['ConversationSnapshot'] -eq $snapshotCalls) 'Idle poll failed to update the local day in place'
    $bar=ById $active 'TransferProgress'
    Check ($bar.Value -eq 30000 -and $bar.Maximum -eq 100000) 'Missing transfer fraction'
    Check ([Windows.Automation.AutomationProperties]::GetName($bar) -match 'КБ/с') 'Missing humanized transfer speed'
    $body=ById $out 'MessageBody'
    $null=$body.Focus(); $body.Select(0,3)
    $window.UpdateLayout(); Pump
    Until {!(Field 'threadLoading') -and !(Field 'threadMarking')} 'Focused viewport still updating'
    $before=$calls['ConversationSnapshot']; $offset=$scroll.VerticalOffset
    1..4 | ForEach-Object {$app.RefreshConversation(); Pump}
    Check ($calls['ConversationSnapshot'] -eq $before -and $body.IsKeyboardFocused -and $body.SelectionLength -eq 3 -and
        $scroll.VerticalOffset -eq $offset) "Idle refresh changed snapshot ($before/$($calls['ConversationSnapshot'])), scroll ($offset/$($scroll.VerticalOffset)), selection ($($body.SelectionLength)) or focus ($($body.IsKeyboardFocused))"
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
    $feed=Field 'threadFeed'
    $limit=$type.GetField('ThreadPageSize','Static,NonPublic').GetRawConstantValue()
    $tail=Field 'threadStart'
    Check ($tail -gt 2*$limit) 'Fixture too short to test eviction'
    $testedRefresh=$false
    foreach($direction in -1,1,-1,1){
        $goal=if($direction -lt 0){0}else{$tail}
        while((Field 'threadStart') -ne $goal){
            Until {!(Field 'threadLoading') -and !(Field 'threadMarking')} 'Read refresh pending'
            $window.UpdateLayout()
            $start=Field 'threadStart'
            $ordered=@($feed.Children | Where-Object {$_.GetType().Name -eq 'ThreadCard'})
            $anchor=if($direction -lt 0){$ordered[0]}else{$ordered[-1]}
            $edge=if($direction -lt 0){0}else{$scroll.ScrollableHeight}
            $y=[Windows.Media.VisualTreeHelper]::GetOffset($anchor).Y-$edge
            $scroll.ScrollToVerticalOffset($edge)
            Until {((Field 'threadStart')-$start)*$direction -gt 0} 'Window did not advance'
            $window.UpdateLayout(); Pump
            $actual=[Windows.Media.VisualTreeHelper]::GetOffset($anchor).Y-$scroll.VerticalOffset
            Check ($anchor.Parent -eq $feed -and [Math]::Abs($actual-$y) -lt 2) "Lost anchor at $start ($y to $actual)"
            Check ($cards.Count -eq $limit -and $feed.Children.Count -eq $limit+(Field 'threadDays').Count) 'Unbounded or stale visuals'
            $history=Field 'threadHistory'
            $first=Field 'threadStart'
            for($j=0;$j -lt $limit;$j++){
                $id=$history[$first+$j].Entry.Id
                Check ($cards[$id].Parent -eq $feed) 'Gap in realized history'
            }
        }
        if($goal -eq 0){
            Check ($cards.ContainsKey($rows[0].id) -and !$cards.ContainsKey($sent) -and !$out.Parent) 'Tail not evicted'
            Check (!$read.ContainsKey($rows[0].id)) 'Offscreen older row marked read'
            if(!$testedRefresh){
                Until {!(Field 'threadLoading') -and !(Field 'threadMarking')} 'Older window still updating'
                $anchorId=$anchor.Tag.Entry.Id
                $changed=$rows | Where-Object {$_.id -eq $anchorId}
                $changed.text='Edited while reading history'
                $rows[0].text="Extra line above anchor`nSecond line`nThird line"
                $type.GetField('threadRevision','Instance,NonPublic').SetValue($app,$null)
                $app.RefreshConversation()
                Until {!(Field 'threadLoading') -and !(Field 'threadMarking')} 'Edited history did not settle'
                $window.UpdateLayout(); Pump
                $replacement=$cards[$anchorId]
                Check (!$anchor.Parent -and (ById $replacement 'MessageBody').Text -ceq $changed.text) 'Stale edited bubble'
                $actual=[Windows.Media.VisualTreeHelper]::GetOffset($replacement).Y-$scroll.VerticalOffset
                Check ([Math]::Abs($actual-$y) -lt 2 -and !$cards.ContainsKey($sent)) 'Refresh lost the rebuilt anchor'
                $testedRefresh=$true
            }
        } else {
            Check ($cards.ContainsKey($sent) -and !$cards.ContainsKey($rows[0].id)) 'Tail not restored'
        }
    }
    SelectPeer 'all'
    Until {$cards.ContainsKey($group) -and !$cards.ContainsKey($sent)} 'Group contains direct history'
    Check (!$cards.ContainsKey("incoming-$peer-$transferId")) 'Incoming transfer leaked across threads'
    Check ($cards[$group].Sender.IsVisible -and $cards[$group].Sender.Text -eq 'Колега') 'Group lost incoming attribution'
    $groupCard=$cards[$groupTransfer]
    $labels=@($groupCard.Receipts.Children | Where-Object {$_ -is [Windows.Controls.TextBlock]} | ForEach-Object Text)
    Check (@($labels -like 'Ірина · ✓ надсилання*').Count -eq 1 -and @($labels -ceq 'Олег · ✓✓ доставлено').Count -eq 1) 'Group receipts lost attribution or delivery checkmark'
    Check (@($labels -like 'Олег*КБ*').Count -eq 0 -and (ById $groupCard 'AttachmentSize').Text -match '2 КБ') 'Completed size must appear only in attachment metadata'
    Check (ById $groupCard 'TransferProgress') 'Sending bubble missing progress'
    Check (!(ById $groupCard ("CancelTransfer"+$other))) 'Completed target can be cancelled'
    Check (!(ById $groupCard ("PauseTransfer"+$other))) 'Completed peer has pause control'
    Click (ById $groupCard ("PauseTransfer"+$peer))
    Until {$calls.ContainsKey(('pause/'+$groupTransfer.Substring(5)+'/'+$peer))} 'Pause not routed to the active peer'
    Until {!(Field 'threadLoading') -and !(Field 'threadMarking')} 'Pause refresh pending'
    $groupCard=$cards[$groupTransfer]
    Click (ById $groupCard ("CancelTransfer"+$peer))
    Until {$calls.ContainsKey(('cancel/'+$groupTransfer.Substring(5)+'/'+$peer))} 'Cancel missed selected transfer or recipient'
    Check (!$calls.ContainsKey(('cancel/'+$secondTransfer.Substring(5)+'/'+$peer)) -and $calls['composer-cancel'] -eq 1) 'Cancellation leaked to another transfer'
    Until {!(Field 'threadLoading') -and !(Field 'threadMarking')} 'Group refresh pending'
    $completed=@{id=$transferId;conversation_id=$peer;sender_name='Колега';text='';received=[datetimeoffset]::Now.ToString('o');
        items=@(@{name='report.pdf';kind='file';size=100000})}
    $rs.SessionStateProxy.SetVariable('rows',($rows+@($completed)))
    $null=[IO.Directory]::CreateDirectory((Join-Path $Fixture 'seen'))
    SelectPeer $peer
    Until {$cards.ContainsKey($transferId) -and !$cards.ContainsKey("incoming-$peer-$transferId")} 'Completed receipt duplicated its active transfer'
    $finished=$cards[$transferId]
    Check (!(ById $finished 'TransferProgress') -and (ById $finished 'AttachmentSize').Text -match 'КБ') 'Completed incoming transfer still displays live progress or lost compact size'
    SelectPeer $other
    Until {$cards.ContainsKey($boardCopy) -and $cards.ContainsKey($legacyCopy)} 'Missing direct chat with a board copy'
    $mixed=$cards[$boardCopy]
    $labels=@($mixed.Receipts.Children | Where-Object {$_ -is [Windows.Controls.TextBlock]} | ForEach-Object Text)
    Check ($mixed.Sender.Visibility -eq 'Collapsed' -and $labels -ccontains 'ПК · ✓✓ прочитано' -and
        $labels -ccontains 'Табло · не доставлено') 'Direct chat lost multi-target receipt attribution'
    Check ((ById $cards[$legacyCopy] 'TargetStatus').Text -ceq ("ПК — ✓✓ доставлено"+[Environment]::NewLine+"Табло — не доставлено")) 'Legacy multi-target labels were stripped'
    $readFolder=Join-Path $Fixture ('peer-read/'+$boardCopy.Substring(5))
    $null=[IO.Directory]::CreateDirectory($readFolder)
    $revisionMethod=$type.GetMethod('JournalRevision',[Reflection.BindingFlags]'Instance,NonPublic')
    $revisionBefore=$revisionMethod.Invoke($app,@())
    [IO.File]::WriteAllText((Join-Path $readFolder "$other.json"),'{}')
    Check ($revisionMethod.Invoke($app,@()) -cne $revisionBefore) 'Nested read marker failed to invalidate conversation history'

    Until {!(Field 'threadLoading') -and !(Field 'threadMarking')} 'History still updating'
    Write-Output 'Conversation pane WPF checks passed.'
} finally {
    if($window){$window.Close()}
    $rs.Dispose()
}
