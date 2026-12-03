#requires -Version 5.1
param([Parameter(Mandatory)][int]$UiPid,[Parameter(Mandatory)][string]$PeerId,
    [ValidateSet('Send','Broadcast','Reply','Review','MapSubset','MapGroup','MapAll','MapBoard','BoardReceipt','RecentThread')][string]$Action='Send',[Parameter(Mandatory)][string]$Text,[string]$FilePath,
    [string]$OutgoingText,[string]$Screenshot,[string]$NotificationText,[switch]$CaptureTransfer,
    [string]$NarrowScreenshot,[string]$NarrowText,[string]$SecondPeer,[string]$ExcludedPeer,[string]$ExpectedFileSize)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class FixtureDialog {
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr parent,int id);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window,uint message,IntPtr w,IntPtr l);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr window,IntPtr dc,uint flags);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int left,top,right,bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window,out Rect rect);
}
'@
trap {Write-Output $_.InvocationInfo.PositionMessage;throw $_}
[void][FixtureDialog]::SetProcessDPIAware()
function Find-Widget([string]$automationId,$scope=$null) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while($clock.Elapsed.TotalSeconds -lt 20) {
        $pidCondition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,$UiPid)
        $windows=if($scope){$scope}else{[Windows.Automation.AutomationElement]::RootElement.FindAll('Children',$pidCondition)}
        $match=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,$automationId)
        foreach($window in $windows) {
            try {
                foreach($control in $window.FindAll('Descendants',$match)){
                    if($control.Current.IsEnabled -and !$control.Current.IsOffscreen){return $control}
                }
            } catch [Windows.Automation.ElementNotAvailableException] { }
        }
        Start-Sleep -Milliseconds 150
    }
    $available=foreach($window in $windows){
        foreach($item in $window.FindAll('Descendants',[Windows.Automation.Condition]::TrueCondition)){
            if(!$item.Current.IsOffscreen -and ($item.Current.Name -or $item.Current.AutomationId)){
                "$($item.Current.AutomationId) $($item.Current.Name)"
            }
        }
    }
    throw "Fixture control not available: $automationId. Visible: $($available -join ', ')"
}
function Press($id) {
    $control=Find-Widget $id
    $pattern=$null
    if($control.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern,[ref]$pattern)){$pattern.Invoke()}
    elseif($control.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern,[ref]$pattern)){$pattern.Toggle()}
    else{throw "No action for $id"}
}
function Get-ControlWindow($control) {
    while($control -and $control.Current.ControlType -ne [Windows.Automation.ControlType]::Window){
        $control=[Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($control)
    }
    if(!$control -or $control.Current.ProcessId -ne $UiPid){throw 'Missing fixture window'}
    return $control
}
function Save-FixtureWindow($window,[string]$path) {
    Add-Type -AssemblyName System.Drawing
    $hwnd=[IntPtr]$window.Current.NativeWindowHandle
    $rect=New-Object FixtureDialog+Rect
    if(![FixtureDialog]::GetWindowRect($hwnd,[ref]$rect)){throw 'Cannot measure fixture window'}
    $bitmap=[Drawing.Bitmap]::new($rect.right-$rect.left,$rect.bottom-$rect.top)
    try {
        $graphics=[Drawing.Graphics]::FromImage($bitmap)
        try {
            $dc=$graphics.GetHdc()
            try {if(![FixtureDialog]::PrintWindow($hwnd,$dc,2)){throw 'Cannot capture fixture window'}}
            finally {$graphics.ReleaseHdc($dc)}
        } finally {$graphics.Dispose()}
        $bitmap.Save($path,[Drawing.Imaging.ImageFormat]::Png)
    } finally {$bitmap.Dispose()}
}
function Assert-MapSelection([string[]]$expected) {
    foreach($id in @($PeerId,$SecondPeer,$ExcludedPeer,'board')){
        $control=Find-Widget ("MapSeat"+$id)
        $selected=$control.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -eq 'On'
        if($selected -ne ($expected -contains $id)){throw "Unexpected map selection for $id"}
    }
}
function Select-Thread($id) {
    $button=Find-Widget ("Seat"+$id)
    $toggle=$button.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
    if($toggle.Current.ToggleState -ne 'On'){$toggle.Toggle()}
}
function Assert-WindowControls($window,[string[]]$ids) {
    $bounds=$window.Current.BoundingRectangle
    foreach($id in $ids){
        $box=(Find-Widget $id $window).Current.BoundingRectangle
        if($box.IsEmpty -or $box.Width -lt 1 -or $box.Left -lt $bounds.Left -or $box.Right -gt $bounds.Right -or
            $box.Top -lt $bounds.Top -or $box.Bottom -gt $bounds.Bottom){throw "$id clipped at $($bounds.Width)px"}
    }
}
if($Action -eq 'BoardReceipt'){
    Select-Thread 'board'
    $pane=Find-Widget 'ConversationScroll'
    $body=Find-Widget 'MessageBody' $pane
    if($body.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -cne $Text){
        throw 'Board history opened the wrong message'
    }
    $timer=[Diagnostics.Stopwatch]::StartNew()
    while((Find-Widget 'TargetStatus' $pane).Current.Name -notmatch 'доставлено'){
        if($timer.Elapsed.TotalSeconds -gt 12){throw 'Delivered board bubble missing receipt'}
        Start-Sleep -Milliseconds 150
    }
    Press 'NewBroadcast'
    return
}
if($Action -eq 'RecentThread'){
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        $top=(Find-Widget ("Seat"+$ExcludedPeer)).Current.BoundingRectangle.Top
        $others=@(foreach($id in @('SeatAll','Seatboard',("Seat"+$PeerId),("Seat"+$SecondPeer))){
            (Find-Widget $id).Current.BoundingRectangle.Top
        })
        if(!@($others | Where-Object {$_ -le $top}).Count){break}
        if($timer.Elapsed.TotalSeconds -gt 20){throw 'Newest conversation did not move to the top of the persistent rail'}
        Start-Sleep -Milliseconds 150
    } while($true)
    Select-Thread $ExcludedPeer
    $scroll=Find-Widget 'ConversationScroll'
    $body=Find-Widget 'MessageBody' $scroll
    if($body.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -cne $Text){
        throw 'Newest rail entry opened the wrong message'
    }
    return
}
if($Action -in 'MapSubset','MapGroup','MapAll','MapBoard'){
    if($Action -eq 'MapSubset'){
        $window=Get-ControlWindow (Find-Widget 'ConversationScroll')
        $initial=$window.Current.BoundingRectangle
        Press 'NewBroadcast'
        $null=Find-Widget 'OfficeMap' $window
        if(!$initial.Equals($window.Current.BoundingRectangle)){throw 'Broadcast entry changed window bounds'}
        Assert-WindowControls $window @('SeatAll',("Seat"+$PeerId),("Seat"+$ExcludedPeer))
        Assert-MapSelection @()
        if($Screenshot){Save-FixtureWindow $window $Screenshot}
        Press ("MapSeat"+$PeerId)
        Press ("MapSeat"+$SecondPeer)
        Press 'MapSeatboard'
        $expected=@($PeerId,$SecondPeer,'board')
    } elseif($Action -eq 'MapGroup'){
        Press 'MapAllPeers'
        $expected=@($PeerId,$SecondPeer,$ExcludedPeer)
    } elseif($Action -eq 'MapBoard'){
        Press 'MapSeatboard'
        $expected=@('board')
    } else {
        Press 'MapAllWithBoard'
        $expected=@($PeerId,$SecondPeer,$ExcludedPeer,'board')
    }
    Assert-MapSelection $expected
    (Find-Widget 'MessageText').GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Text)
    if($Action -eq 'MapSubset'){
        Select-Thread $ExcludedPeer
        $null=Find-Widget 'ConversationScroll'
        $other=Find-Widget ("Seat"+$ExcludedPeer)
        if($other.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne 'On'){
            throw 'Excluded peer chat did not open'
        }
        $sendId=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,'SendMessage')
        foreach($button in (Get-ControlWindow $other).FindAll('Descendants',$sendId)){
            if($button.Current.IsEnabled -and !$button.Current.IsOffscreen){throw 'Map draft can be sent from excluded peer chat'}
        }
        if(!$initial.Equals($window.Current.BoundingRectangle)){throw 'Opening a conversation changed window bounds'}
        Press 'NewBroadcast'
        Assert-MapSelection $expected
        if((Find-Widget 'MessageText').GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -cne $Text){
            throw 'Map draft changed after visiting another chat'
        }
        if($Screenshot){
            $selected=Join-Path ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Screenshot))) (([IO.Path]::GetFileNameWithoutExtension($Screenshot))+'-selected.png')
            Save-FixtureWindow (Get-ControlWindow (Find-Widget 'SendMessage')) $selected
        }
        if($NarrowScreenshot){
            $transform=$window.GetCurrentPattern([Windows.Automation.TransformPattern]::Pattern)
            $transform.Resize(520,$initial.Height)
            if([Math]::Abs($window.Current.BoundingRectangle.Width-520) -gt 1){throw 'Broadcast window did not resize to 520px'}
            Assert-WindowControls $window @('SeatAll',("Seat"+$ExcludedPeer),("MapSeat"+$SecondPeer),'MapSeatboard',
                'MapAllPeers','MapAllWithBoard','MessageText','SendMessage')
            Save-FixtureWindow $window $NarrowScreenshot
            $node=Find-Widget ("MapSeat"+$PeerId)
            $pattern=$null
            while($node){
                if($node.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern,[ref]$pattern) -and
                    $pattern.Current.HorizontallyScrollable){break}
                $node=[Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($node)
            }
            if(!$node){throw 'Cannot scroll the narrow seating map to its far desks'}
            $pattern.SetScrollPercent(100,-1)
            $farId=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,'MapDeskОлег')
            $far=$node.FindFirst('Descendants',$farId)
            if(!$far -or $far.Current.IsOffscreen -or $far.Current.BoundingRectangle.Right -gt $node.Current.BoundingRectangle.Right){
                throw 'Far desk unreachable at 520px'
            }
            $pattern.SetScrollPercent(0,-1)
            $transform.Resize($initial.Width,$initial.Height)
        }
    }
    Press 'SendMessage'
    return
}
if($Action -eq 'Review'){
    $window=Get-ControlWindow (Find-Widget 'MessageText')
    $scroll=Find-Widget 'ConversationScroll' $window
    $filter=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,'MessageBody')
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        $bodies=@(foreach($body in $scroll.FindAll('Descendants',$filter)){
            try {if(!$body.Current.IsOffscreen){$body.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value}}
            catch [Windows.Automation.ElementNotAvailableException] {}
        })
        if($bodies -ccontains $OutgoingText -and $bodies -ccontains $Text){break}
        if($timer.Elapsed.TotalSeconds -gt 20){throw "Expected both visible message bodies. Found: $($bodies -join ', ')"}
        Start-Sleep -Milliseconds 150
    } while($true)
    if($ExpectedFileSize){
        $actualSize=(Find-Widget 'AttachmentSize' $scroll).Current.Name
        if($actualSize -cne $ExpectedFileSize){throw "Expected file size '$ExpectedFileSize', found '$actualSize'"}
    }
    if($Screenshot){Save-FixtureWindow $window $Screenshot}
    if($NarrowScreenshot){
        $transform=$window.GetCurrentPattern([Windows.Automation.TransformPattern]::Pattern)
        $transform.Resize(520,$window.Current.BoundingRectangle.Height)
        (Find-Widget 'MessageText' $window).GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($NarrowText)
        $send=Find-Widget 'SendMessage' $window
        $bounds=$window.Current.BoundingRectangle
        if([Math]::Abs($bounds.Width-520) -gt 1){throw "Expected 520px width, got $($bounds.Width)"}
        Assert-WindowControls $window @('SeatAll','ConversationScroll','MessageText','AttachFile','AttachFolder','SendMessage','NewBroadcast')
        Save-FixtureWindow $window $NarrowScreenshot
        $send.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
    $window.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
    return
}
$timer=[Diagnostics.Stopwatch]::StartNew()
do {
    $toast=Find-Widget 'ToastText'
    if($toast.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -ceq $NotificationText){break}
    if($timer.Elapsed.TotalSeconds -gt 25){throw 'Expected fixture notification did not appear'}
    Start-Sleep -Milliseconds 100
} while($true)
if($Action -in 'Send','Broadcast'){
    if($Action -eq 'Send'){
        Select-Thread $PeerId
    } else {
        Press 'ToastSender'
    }
    $seat=Find-Widget "Seat$PeerId"
    $selection=$seat.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
    if($selection.Current.ToggleState -ne 'On'){throw 'Unexpected active conversation'}
    if($Action -eq 'Broadcast'){
        Press 'SeatAll'
        $group=Find-Widget 'SeatAll'
        if($group.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne 'On'){
            throw 'Group selection did not activate'
        }
    }
    $editor='MessageText';$send='SendMessage'
}
else{Press 'ToastReply';$editor='ReplyText';$send='SendReply'}
(Find-Widget $editor).GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Text)
if($FilePath) {
    Press 'AttachFile'
    $name=Find-Widget '1148'
    $edits=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Edit)
    $edit=$name.FindFirst('Descendants',$edits)
    if(!$edit){$edit=$name}
    $edit.SetFocus()
    $pattern=$edit.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern)
    $pattern.SetValue($FilePath)
    $dialog=$name
    while($dialog.Current.ClassName -ne '#32770'){
        $dialog=[Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($dialog)
        if(!$dialog){throw 'The fixture file picker has no native dialog'}
    }
    $dialogHandle=[IntPtr]$dialog.Current.NativeWindowHandle
    $open=[FixtureDialog]::GetDlgItem($dialogHandle,1)
    if($open -eq [IntPtr]::Zero -or ![FixtureDialog]::PostMessage($dialogHandle,0x111,[IntPtr]1,$open)){throw 'Unable to confirm the fixture picker'}
    # Wait for the asynchronous local-file check and the composer's attachment row.
    $caption=[IO.Path]::GetFileName($FilePath)
    $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$caption)
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        $sendControl=Find-Widget $send
        $hostWindow=[Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($sendControl)
        while($hostWindow -and $hostWindow.Current.ControlType -ne [Windows.Automation.ControlType]::Window){
            $hostWindow=[Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($hostWindow)
        }
        if($hostWindow -and $hostWindow.FindFirst('Descendants',$condition)){break}
        if($timer.Elapsed.TotalSeconds -gt 10){
            $names=$hostWindow.FindAll('Descendants',[Windows.Automation.Condition]::TrueCondition) |
                ForEach-Object {$_.Current.Name} | Where-Object {$_}
            throw ("Missing selected fixture attachment. Visible controls: "+($names -join ', '))
        }
        Start-Sleep -Milliseconds 100
    } while($true)
}
Press $send

if($CaptureTransfer){
    $window=Get-ControlWindow (Find-Widget 'SeatAll')
    $group=Find-Widget 'SeatAll' $window
    if($group.Current.Name -notmatch '1$'){throw 'Unread group badge missing before transfer capture'}
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        $bar=Find-Widget 'TransferProgress' $window
        try {
            $range=$bar.GetCurrentPattern([Windows.Automation.RangeValuePattern]::Pattern).Current
            if($range.Value -gt 0 -and $range.Value -lt $range.Maximum){
                Save-FixtureWindow $window $Screenshot
                Write-Output ("Transfer captured at {0} of {1} bytes" -f $range.Value,$range.Maximum)
                break
            }
        } catch [Windows.Automation.ElementNotAvailableException] {}
        if($timer.Elapsed.TotalSeconds -gt 25){throw 'No partial FILE2 transfer visible'}
        Start-Sleep -Milliseconds 80
    } while($true)
}
