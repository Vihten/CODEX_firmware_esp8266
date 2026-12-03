#requires -Version 5.1
param([Parameter(Mandatory)][int]$UiPid,[Parameter(Mandatory)][string]$PeerId,
    [ValidateSet('Send','Reply')][string]$Action='Send',[Parameter(Mandatory)][string]$Text,[string]$FilePath)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class FixtureDialog {
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr parent,int id);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window,uint message,IntPtr w,IntPtr l);
}
'@
trap {Write-Output $_.InvocationInfo.PositionMessage;throw $_}
function Find-Widget([string]$automationId) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while($clock.Elapsed.TotalSeconds -lt 20) {
        $pidCondition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,$UiPid)
        $windows=[Windows.Automation.AutomationElement]::RootElement.FindAll('Children',$pidCondition)
        $match=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,$automationId)
        foreach($window in $windows) {
            try {
                $control=$window.FindFirst('Descendants',$match)
                if($control -and $control.Current.IsEnabled -and !$control.Current.IsOffscreen){return $control}
            } catch [Windows.Automation.ElementNotAvailableException] { }
        }
        Start-Sleep -Milliseconds 150
    }
    throw "Fixture control not available: $automationId"
}
function Press($id) {
    $control=Find-Widget $id
    $pattern=$null
    if($control.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern,[ref]$pattern)){$pattern.Invoke()}
    elseif($control.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern,[ref]$pattern)){$pattern.Toggle()}
    else{throw "No action for $id"}
}
if($Action -eq 'Send'){Press "Seat$PeerId";$editor='MessageText';$send='SendMessage'}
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
