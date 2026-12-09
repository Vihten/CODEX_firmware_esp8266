#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Package')]
param([Parameter(Mandatory,ParameterSetName='Package')][string]$PackageDirectory,
      [Parameter(Mandatory,ParameterSetName='Executable')][string]$TestExe)
$ErrorActionPreference='Stop'
if ($PackageDirectory) {
    $wrapper=[IO.File]::ReadAllText((Join-Path $PackageDirectory 'agent_chat_ui.ps1'))
    $packed=[regex]::Match($wrapper,'\$packedExe = ''([A-Za-z0-9+/=]+)''')
    if (!$packed.Success) {throw 'Missing packed WPF executable'}
    $stage=[IO.Directory]::CreateDirectory((Join-Path $env:TEMP ('grey-build-'+[guid]::NewGuid()))).FullName
    try {
        $exe=Join-Path $stage 'OfficeChat.exe'
        [IO.File]::WriteAllBytes($exe,[Convert]::FromBase64String($packed.Groups[1].Value))
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -TestExe $exe
        if ($LASTEXITCODE) {throw "Grey companion fixture failed ($LASTEXITCODE)"}
    } finally {[IO.Directory]::Delete($stage,$true)}
    return
}
Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$app.Root=[IO.Directory]::CreateDirectory((Join-Path $env:TEMP ('grey-chat-'+[guid]::NewGuid()))).FullName
$flags=[Reflection.BindingFlags]'NonPublic,Public,Instance'
function Field($name) {$type.GetField($name,$flags).GetValue($app)}
function Invoke-Chat($name,[object[]]$arguments=@()) {$type.GetMethod($name,$flags).Invoke($app,$arguments)}
function Check($ok,$why) {if (!$ok) {throw $why}}
function Pump {
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
    $window.UpdateLayout()
}
function Find-Control($node,$id) {
    if ([Windows.Automation.AutomationProperties]::GetAutomationId($node) -ceq $id) {return $node}
    for ($i=0;$i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($node);$i++) {
        $child=Find-Control ([Windows.Media.VisualTreeHelper]::GetChild($node,$i)) $id
        if ($child) {return $child}
    }
}
function Visible-Sprites($node) {
    if ($node.GetType() -eq $spriteType -and $node.IsVisible) {return 1}
    $count=0
    for ($i=0;$i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($node);$i++) {
        $count+=Visible-Sprites ([Windows.Media.VisualTreeHelper]::GetChild($node,$i))
    }
    return $count
}
function Check-Surface($surface) {
    Pump
    $sprite=Field greySprite
    Check ($sprite -and $sprite.IsVisible -and $sprite.ActualWidth -gt 0 -and $sprite.ActualHeight -gt 0) 'Missing visible companion'
    Check ((Visible-Sprites $surface) -eq 1) 'Expected exactly one visible companion on this surface'
    Check ($surface.IsAncestorOf($sprite)) 'Companion is on the wrong surface'
    Check (!(Field greyHomePortrait).IsVisible) 'Home portrait duplicates the roaming companion'
    Check (!$sprite.IsHitTestVisible -and !$sprite.Focusable) 'Sprite intercepts clicks or keyboard focus'
    $point=$sprite.TranslatePoint([Windows.Point]::new($sprite.ActualWidth/2,$sprite.ActualHeight/2),$surface)
    Check (([Windows.Rect]::new($surface.RenderSize)).Contains($point)) 'Companion is outside its host'
    $target=$surface.InputHitTest($point)
    $before=$sprite.Visibility
    try {
        $sprite.Visibility='Hidden'
        $under=$surface.InputHitTest($point)
    } finally {$sprite.Visibility=$before}
    Check ($target -and [object]::ReferenceEquals($target,$under)) 'Companion changed the underlying hit target'
    Check ([bool](Field greyTimer).IsEnabled -eq $motion) 'Companion timer disagrees with system motion preference'
}
try {
    Invoke-Chat BuildComposer
    $window=Field composerWindow
    $type.GetField('threadLoading',$flags).SetValue($app,$true)
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    $roster=[Web.Script.Serialization.JavaScriptSerializer]::new().DeserializeObject(
        '{"ready":true,"self_id":"00000002","seats":[{"id":"board","name":"Local fixture board","enabled":true}]}')
    Invoke-Chat ApplyComposerRoster @($roster)
    Invoke-Chat SetOfficeView @($false)
    Invoke-Chat SelectConversation @('board')
    $window.WindowStartupLocation='Manual'
    $window.Left=-24000
    $window.ShowInTaskbar=$false
    $window.Width=960
    $window.Height=700
    $window.Show()
    Pump
    Check ($app.ConversationId -ceq 'board') 'Expected active fixture chat'
    $motion=$type.Assembly.GetType('OfficeChat.Motion').GetProperty('Enabled').GetValue($null)
    $spriteType=$type.Assembly.GetType('OfficeChat.GreyCompanionSprite',$true)
    Check-Surface $window.Content
    # Exercise the still rendering path without changing Windows accessibility settings.
    $still=Field greySprite
    $poseMotion=$type.GetField('greyMotion',$flags)
    try {
        (Field greyTimer).Stop()
        $poseMotion.SetValue($app,$false)
        # The still pose is a function of the stage and the composer's rim, so compare two frames taken
        # over the same layout; a composer hint line that appears mid-test legitimately moves that rim.
        $same=$false
        function Layout-Mark {
            $layer=(Field greyActive).Layer
            "$(Invoke-Chat GreyBounds @((Field composerShelf)))|$(Invoke-Chat GreyBounds @((Field threadLayers)))|$($layer.ActualWidth)x$($layer.ActualHeight)"
        }
        for ($attempt=0; $attempt -lt 6 -and -not $same; $attempt++) {
            # The layout is read before the first frame and after the second: a change anywhere between
            # them, including while the first frame was being drawn, voids the comparison.
            $rim=Layout-Mark
            Invoke-Chat RenderGreyPose @([double]0)
            Pump
            $position=$still.TransformToAncestor($window.Content).Transform([Windows.Point]::new(0,0))
            $art=[Windows.Markup.XamlWriter]::Save([Windows.Media.VisualTreeHelper]::GetDrawing($still))
            Invoke-Chat RenderGreyPose @([double]37)
            Pump
            $same=$position -eq $still.TransformToAncestor($window.Content).Transform([Windows.Point]::new(0,0)) -and
                $art -ceq [Windows.Markup.XamlWriter]::Save([Windows.Media.VisualTreeHelper]::GetDrawing($still))
            if (-not $same -and $rim -ceq (Layout-Mark)) { break }
        }
        Check $same 'Reduced motion changed the pose'
    } finally {Invoke-Chat SelectGreySurface}
    $sprite=Field greySprite
    $main=Field greyActive
    $trigger=Find-Control $window.Content 'BoardSettingsButton'
    Check ($trigger.IsVisible -and $trigger.IsEnabled) 'Settings trigger unavailable'
    $popup=Field boardSettingsPopup
    $trigger.IsChecked=$true
    Pump
    Check ($popup.IsOpen) 'Settings did not open'
    Check-Surface $popup.Child
    Check ([object]::ReferenceEquals($sprite,(Field greySprite)) -and !$window.Content.IsAncestorOf($sprite)) 'Popup did not take the single chat sprite'
    Check ((Visible-Sprites $window.Content) -eq 0) 'Chat retained a visible companion while settings was open'
    Check ($main.Priority -eq 1 -and (Field greyActive).Priority -eq 3 -and ![object]::ReferenceEquals($main,(Field greyActive))) 'Settings failed to take priority'
    $trigger.IsChecked=$false
    Pump
    Check (!$popup.IsOpen) 'Settings stayed open'
    Check-Surface $window.Content
    Check ([object]::ReferenceEquals($main,(Field greyActive))) 'Closing settings failed to restore chat ownership'
    $timer=Field greyTimer
    $window.Hide()
    Pump
    Check ($null -eq (Field greyActive) -and !$timer.IsEnabled -and !$sprite.Parent -and !$([Windows.PresentationSource]::FromVisual($sprite))) 'Hidden hosts retained a sprite, timer or active owner'
    'PASS Grey companion moves between chat and settings, preserves hit targets, and stops when hidden.'
} finally {
    if ($window) {$type.GetField('composerExit',$flags).SetValue($app,$true);$window.Close()}
    [IO.Directory]::Delete($app.Root,$true)
}
