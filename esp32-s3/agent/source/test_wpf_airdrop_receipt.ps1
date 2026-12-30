#requires -Version 5.1
# STA and an isolated chat mailbox only. No worker, PC or network transfer.
param([Parameter(Mandatory)][string]$TestExe,[string]$ScreenshotDirectory,[switch]$Offscreen)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,System.Web.Extensions,System.Windows.Forms
# Keep real HWNDs and WPF layout for this isolated process, but make every
# top-level window completely transparent before it can first appear.
if($Offscreen) {
    Add-Type -ReferencedAssemblies WindowsBase,PresentationCore,PresentationFramework,System.Xaml -TypeDefinition @"
using System.Windows;
public static class ReceiptTestWindows {
    public static void Hide() {
        UIElement.OpacityProperty.OverrideMetadata(typeof(Window),
            new FrameworkPropertyMetadata(0.0, null, (d,value) => 0.0));
    }
}
"@
    [ReceiptTestWindows]::Hide()
}
# Exercise the native CF_HDROP representation Explorer consumes without injecting mouse input.
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
public static class ReceiptFileList {
    [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
    static extern uint DragQueryFile(IntPtr drop, uint index, StringBuilder value, uint capacity);
    [DllImport("ole32.dll")]
    static extern void ReleaseStgMedium(ref STGMEDIUM medium);
    public static string[] Read(object source) {
        var fmt=new FORMATETC { cfFormat=15, dwAspect=DVASPECT.DVASPECT_CONTENT, lindex=-1, tymed=TYMED.TYMED_HGLOBAL };
        STGMEDIUM medium;
        ((IDataObject)source).GetData(ref fmt,out medium);
        try {
            var result=new string[DragQueryFile(medium.unionmember,UInt32.MaxValue,null,0)];
            for(uint i=0;i<result.Length;i++) {
                uint size=DragQueryFile(medium.unionmember,i,null,0)+1;
                var path=new StringBuilder((int)size);
                DragQueryFile(medium.unionmember,i,path,size);
                result[i]=path.ToString();
            }
            return result;
        } finally { ReleaseStgMedium(ref medium); }
    }
}
"@
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('receipt-'+[guid]::NewGuid())
$MailboxRoot=$app.Root=Join-Path $fixture 'chat'
$downloads=Join-Path $fixture 'Downloads'
. (Join-Path $PSScriptRoot agent_chat_ui.ps1) -MailboxRoot $MailboxRoot
. (Join-Path $PSScriptRoot wpf/Bridge.ps1)
function Inner($obj,$key) {return ,$obj.GetType().GetField($key,$flags).GetValue($obj)}
function Check($ok,$why){if(!$ok){throw $why}}
function Pump([int]$ms=350){
    $sw=[Diagnostics.Stopwatch]::StartNew()
    do {[Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action]{},[Windows.Threading.DispatcherPriority]::Background)
        Start-Sleep -Milliseconds 15} while($sw.ElapsedMilliseconds -lt $ms)
}
function Capture($receipt,$name) {
    if(!$ScreenshotDirectory){return}
    $wave=Inner $receipt 'wave'
    $win=Inner $receipt 'window'
    $part=$win.Content
    $point=$wave.PointFromScreen($part.PointToScreen([Windows.Point]::new(0,0)))
    $draw=[Windows.Media.DrawingVisual]::new()
    $dc=$draw.RenderOpen()
    $rect=[Windows.Rect]::new($wave.RenderSize)
    $dc.DrawRectangle([Windows.Media.BrushConverter]::new().ConvertFrom('#061629'),$null,$rect)
    $dc.DrawRectangle([Windows.Media.VisualBrush]::new($wave),$null,$rect)
    $dc.DrawRectangle([Windows.Media.VisualBrush]::new($part),$null,[Windows.Rect]::new($point,$part.RenderSize))
    $dc.Close()
    $pixels=[Windows.Media.Imaging.RenderTargetBitmap]::new([int]$rect.Width,[int]$rect.Height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $pixels.Render($draw)
    SaveShot $pixels "receipt-$name"
}
function SaveShot($pixels,$name) {
    if(!$ScreenshotDirectory){return}
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($pixels))
    [void][IO.Directory]::CreateDirectory($ScreenshotDirectory)
    $stream=[IO.File]::Create((Join-Path $ScreenshotDirectory "$name.png"))
    try {$encoder.Save($stream)} finally {$stream.Dispose()}
}
$backend=[RunspaceFactory]::CreateRunspace()
try {
    Initialize-ChatMailbox $MailboxRoot
    $peers=@(
        @{id='ABCD1234';name='Vlad';fingerprint=('A'*64);online=$true;trusted=$true}
        @{id='ABCD1235';name='Nestor';fingerprint=('B'*64);online=$true;trusted=$true}
        @{id='ABCD1236';name='Sasha';fingerprint=('D'*64);online=$true;trusted=$true})
    $roster=@{self_id='FFFFFFFF';self_name='Alex';self_fingerprint=('C'*64);agents=$peers;candidates=@()}
    Write-ChatObject "$MailboxRoot/roster.json" $roster
    foreach($peer in $peers){Write-ChatObject "$MailboxRoot/trusted/$($peer.id).json" $peer}
    $backend.Open()
    $backend.SessionStateProxy.SetVariable('MailboxRoot',$MailboxRoot)
    $backend.SessionStateProxy.SetVariable('fixtureDownloads',$downloads)
    $backend.SessionStateProxy.SetVariable('project',$PSScriptRoot)
    $ps=[PowerShell]::Create()
    $ps.Runspace=$backend
    [void]$ps.AddScript({
        . "$project/agent_chat_ui.ps1" -MailboxRoot $MailboxRoot
        . "$project/wpf/Bridge.ps1"
        $global:resolver=(Get-Command Get-ChatDownloadsDirectory).ScriptBlock
        function global:Get-ChatDownloadsDirectory { & $global:resolver $fixtureDownloads }
    },$false).Invoke()
    if($ps.HadErrors){throw $ps.Streams.Error[0]}
    $type.GetField('backend',$flags).SetValue($app,$backend)
    $type.GetField('edgeEnabled',$flags).SetValue($app,$true)
    # Test gesture arbitration without launching a viewer or a real conversation.
    $receiptType=$type.GetNestedType('EdgeReceipt','NonPublic')
    $clickType=$receiptType.GetNestedType('ReceiptClicks','NonPublic')
    $script:opened=0
    $script:chats=0
    $clicks=[Activator]::CreateInstance($clickType,@([Action]{$script:opened++},[Action]{$script:chats++}))
    $clicks.Down(1); $clicks.Up()
    Check ($clicks.Pending -and !$script:opened) 'First press opened prematurely'
    $clicks.Down(2); $clicks.Up()
    Check (!$clicks.Pending -and $script:chats -eq 1) 'Double-click did not open just the chat'
    $clicks.Down(1); $clicks.Up(); $clicks.Down(2); $clicks.Cancel()
    Check (!$clicks.Pending -and $script:chats -eq 1) 'Second press dragged but triggered a click'
    $clicks.Down(1); $clicks.Up(); $clicks.Cancel()
    Pump ([Windows.Forms.SystemInformation]::DoubleClickTime+100)
    Check (!$script:opened -and $script:chats -eq 1) 'Dismissed receipt still opened a file'
    $clicks.Down(1); $clicks.Up()
    Pump ([Windows.Forms.SystemInformation]::DoubleClickTime+100)
    Check ($script:opened -eq 1 -and $script:chats -eq 1 -and !$clicks.Pending) 'Delayed single click did not open once'
    $static=[Reflection.BindingFlags]'Static,NonPublic'
    $filter=$receiptType.GetMethod('ConfirmType',$static)
    Check ($filter.Invoke($null,@('FILE.ExE')) -and $filter.Invoke($null,@('report.pdf.lnk')) -and !$filter.Invoke($null,@('report.pdf'))) 'File open confirmation policy'
    $dirs=$type.GetMethod('ReceiptDirection',[Reflection.BindingFlags]'Static,NonPublic')
    $layout=$type.GetField('OfficeLayout','Static,NonPublic').GetValue($null)
    foreach($me in $layout) {foreach($from in $layout) {
        if($me -eq $from){continue}
        $actual=$dirs.Invoke($null,@($me,$from))
        $sign=if($me.Name -in 'Нестор','Дімасік'){-1}else{1}
        Check ($actual.X -eq $sign*[Math]::Sign($from.Column-$me.Column) -and $actual.Y -eq $sign*[Math]::Sign($from.Centre-$me.Centre)) 'Seat orientation'
    }}
    foreach($case in 'left','diagonal','right','anonymous','caption','pin','disabled') {
        $peer=if($case -eq 'diagonal'){$peers[1]}elseif($case -eq 'right'){$peers[2]}else{$peers[0]}
        $id=[guid]::NewGuid().ToString().Remove(14,4).Insert(14,'8ad0')
        $saved=Join-Path $downloads 'Офісний чат'
        $batch=$case -eq 'diagonal'
        if($batch){$saved=Join-Path $saved "Transfer $id"}
        [void][IO.Directory]::CreateDirectory($saved)
        $leaf=if($case -eq 'right'){'figure.png'}else{'Креслення.pdf'}
        $path=Join-Path $saved $leaf
        if($case -eq 'left'){$path=Join-Path $saved 'Креслення (2).pdf'}
        [IO.File]::WriteAllText($path,'test')
        $files=@(@{name=$leaf;size=4;sha256=(Get-FileHash $path).Hash.ToLowerInvariant();path=$path;directory=$false})
        if($batch) {
            $dir=Join-Path $saved 'Проєкт'
            [void][IO.Directory]::CreateDirectory($dir)
            $files+=@{name='Проєкт';directory=$true;size=0;path=$dir;sha256=$null}
        }
        $text=if($case -eq 'anonymous'){$type.GetField('AnonymousMark','Static,NonPublic').GetRawConstantValue()}elseif($case -eq 'caption'){'Test caption'}else{''}
        if($case -eq 'disabled'){$type.GetField('edgeEnabled',$flags).SetValue($app,$false)}
        $row=@{id=$id;sender_id=$peer.id;sender_name=$peer.name;sender_fingerprint=$peer.fingerprint;text=$text
            manifest_sha256=('a'*64);attachment=$files[0];attachments=$files}
        if($case -eq 'pin'){$row.sender_fingerprint='E'*64}
        Write-ChatObject "$MailboxRoot/inbox/$id.json" $row
        [Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new())
        $app.PollInbox()
        Pump
        Check ((Test-Path "$MailboxRoot/seen/$id.json") -and (Test-Path "$MailboxRoot/unread/$id.json")) "Missing unread/ack $case"
        $receipts=Inner $app 'receipts'
        if($case -in 'anonymous','caption','pin','disabled'){
            $toast=Inner $app 'inboxToast'
            Check ($receipts.Count -eq 0 -and $toast.IsVisible) "No safe fallback $case"
            $toast.Close()
            Pump 350
            continue
        }
        Check ($receipts.Count -eq 1 -and !(Inner $app 'inboxToast')) "Expected receipt only $case"
        $r=$receipts[0]
        $window=Inner $r 'window'
        $wave=Inner $r 'wave'
        Check (!$window.IsActive -and $window.IsVisible -and $wave.IsVisible -and !$wave.IsHitTestVisible -and (Inner $wave 'incoming')) 'Wave or activation'
        $x=if($case -eq 'left'){-1}else{1}
        $y=if($batch){-1}else{0}
        Check ($r.Direction.X -eq $x -and $r.Direction.Y -eq $y) "Wrong direction $case"
        if($Offscreen){Check ($window.Opacity -eq 0 -and (Inner $wave 'layer').Opacity -eq 0) 'Visible test window'}
        $icons=Inner $r 'icons'
        for($tries=0;$tries -lt 30 -and (!$icons[0].Source -or ($batch -and !$icons[1].Source));$tries++){Pump 100}
        Check ($icons[0].Source.IsFrozen -and $icons[0].Source.PixelWidth -gt 0) "Missing native icon $case"
        if($batch){Check ($icons[1].Source.IsFrozen) 'Missing folder icon'}
        Capture $r $case
        $r.GetType().GetMethod('BeginPickup',$flags).Invoke($r,@())
        Pump 200
        $pickup=Inner $r 'pickup'
        Check ($pickup.IsVisible -and !$pickup.IsActive -and !$pickup.IsHitTestVisible -and (Inner $r 'badge').Opacity -eq 0) 'Drag image did not take over'
        if($Offscreen){Check ($pickup.Opacity -eq 0) 'Visible drag test'}
        $frame=[Windows.Media.Imaging.RenderTargetBitmap]::new(64,55,96,96,[Windows.Media.PixelFormats]::Pbgra32)
        $frame.Render($pickup.Content)
        $pixels=[int[]]::new(64*55)
        $frame.CopyPixels($pixels,256,0)
        Check (($pixels.Where({$_ -ne 0})).Count -gt 250) 'Drag picture is blank'
        SaveShot $frame "pickup-$case"
        $r.GetType().GetMethod('EndPickup',$flags).Invoke($r,@())
        Pump 200
        Check (!$pickup.IsVisible -and !(Inner $r 'pickup') -and (Inner $r 'badge').Opacity -eq 1) 'Cancel did not restore the icon'
        $app.PollInbox()
        Check ($receipts.Count -eq 1 -and !(Inner $app 'composerWindow')) 'Duplicate or chat opened'
        $paths=$r.GetType().GetMethod('ResolveFiles',$flags).Invoke($r,@([Threading.CancellationToken]::None))
        Check ($paths.Count -eq $files.Count -and $paths[0] -ceq $path) 'Path including collision suffix'
        $expectedOpen=if($batch){$saved}else{$path}
        Check ($receiptType.GetMethod('OpenTarget',$static).Invoke($null,(,$paths)) -ceq $expectedOpen) 'Wrong open target'
        $data=$r.GetType().GetMethod('DragData',[Reflection.BindingFlags]'Static,NonPublic').Invoke($null,(,$paths))
        Check ($data.GetDataPresent([Windows.DataFormats]::FileDrop) -and $data.GetData([Windows.DataFormats]::FileDrop)[0] -ceq $path) 'Wrong Windows drag payload'
        $native=[ReceiptFileList]::Read($data)
        Check ($native.Count -eq $paths.Count -and $native[0] -ceq $path) 'Unexpected shell file list'
        if($batch){Check ($native[1] -ceq $dir) 'Folder missing from native drag'}
        $target=Join-Path $fixture "copy-$case"
        [IO.File]::Copy($native[0],$target)
        Check ((Get-FileHash $target).Hash -eq (Get-FileHash $path).Hash) 'Original or copy changed'
        $cancelled=[Threading.CancellationToken]::new($true)
        $aborted=$false
        try {[void]$r.GetType().GetMethod('ResolveFiles',$flags).Invoke($r,@($cancelled))} catch {$aborted=$_.Exception.GetBaseException() -is [OperationCanceledException]}
        Check $aborted 'Preparation ignored cancellation'
        if($case -eq 'left'){
            [IO.File]::WriteAllText($path,'fake')
            $rejected=$false
            try {[void]$r.GetType().GetMethod('ResolveFiles',$flags).Invoke($r,@([Threading.CancellationToken]::None))}catch{$rejected=$true}
            Check $rejected 'Changed file was draggable'
        }
        $r.Dismiss()
        Pump 350
        Check (!$window.IsVisible -and !$wave.IsVisible -and !$receipts.Count -and !(Inner $r 'timeout').IsEnabled) "Receipt remained after closing window=$($window.IsVisible),wave=$($wave.IsVisible),layer=$((Inner $wave 'layer').IsVisible),receipts=$($receipts.Count),timer=$((Inner $r 'timeout').IsEnabled)"
    }
    Check (!(Get-ChildItem "$MailboxRoot/outbox")) 'Receipt unexpectedly sent a file'
    'PASS single/double/drag/cancel, file and folder icons, click-through drag preview, 42 directions, 3 incoming edge views, actual local file and folder resolution, privacy, digest, ack, hover lifecycle, fallback'
} finally {
    foreach($win in @([Windows.Application]::Current.Windows)){if($win){$win.Close()}}
    $backend.Dispose()
    if((Split-Path $fixture -Parent) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and (Split-Path $fixture -Leaf) -match '^receipt-[0-9a-f-]{36}$'){
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
