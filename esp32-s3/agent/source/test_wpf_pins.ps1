#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestExe,[string]$ScreenshotDirectory)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$app.Root=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('pin-fixture-'+[guid]::NewGuid()))).FullName
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
function Field($name) {,$type.GetField($name,$flags).GetValue($app)}
function Invoke-Composer($name,[object[]]$parameters=@()) {
    $type.GetMethod($name,$flags).Invoke($app,$parameters)
}
function Check($condition,$reason) {if (!$condition) {throw $reason}}
$serializer=[Web.Script.Serialization.JavaScriptSerializer]::new()
function ConvertTo-FixtureData($value) {$serializer.DeserializeObject(($value | ConvertTo-Json -Depth 8 -Compress))}
function Click($button) {$button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))}
function Control($node,$id) {
    if ([Windows.Automation.AutomationProperties]::GetAutomationId($node) -ceq $id) { return $node }
    for ($i=0; $i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($node); $i++) {
        $found=Control ([Windows.Media.VisualTreeHelper]::GetChild($node,$i)) $id
        if ($null -ne $found) {return $found}
    }
}
function Capture($surface,$name) {
    # Let the picker animation settle before rendering its transparent child.
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $surface.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
        Start-Sleep -Milliseconds 16
    } while ($clock.ElapsedMilliseconds -lt 450)
    $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new([int]$surface.ActualWidth,[int]$surface.ActualHeight,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($surface)
    if (!$ScreenshotDirectory) {return}
    [void][IO.Directory]::CreateDirectory($ScreenshotDirectory)
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $ScreenshotDirectory $name))
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}
$rs=[RunspaceFactory]::CreateRunspace()
$rs.Open()
$init=[PowerShell]::Create()
$init.Runspace=$rs
$null=$init.AddScript({
    function global:Invoke-WpfChatAction($Action,$Arguments) {
        @{ok=$true;data=@{}} | ConvertTo-Json -Compress
    }
},$false).Invoke()
$init.Dispose()
$type.GetField('backend',$flags).SetValue($app,$rs)
try {
    Invoke-Composer BuildComposer
    $type.GetField('threadLoading',$flags).SetValue($app,$true)
    $window=Field composerWindow
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    $window.ShowInTaskbar=$false
    $window.ShowActivated=$false
    $window.Width=900
    $window.Show()
    $people=@('Влад','Олексій','Дімасік','Саша','Микола','Олег')
    $seats=@(foreach($i in 1..6){
        $id=$i.ToString('X8')
        @{id=$id;name=$people[$i-1];fingerprint=('AB'*32);enabled=($i -ne 2);status='У мережі'}
    })
    $roster=@{ready=$true;self_id=$seats[1].id;seats=$seats;map_seats=$seats}
    Invoke-Composer ApplyComposerRoster @((ConvertTo-FixtureData $roster))
    Invoke-Composer SetOfficeView @($false)
    $window.UpdateLayout()
    $peer=$seats[0].id
    Invoke-Composer SelectConversation @($peer)
    $type.GetField('composerApplying',$flags).SetValue($app,$true)
    (Field officeMap).Visibility='Collapsed'
    (Field conversationSurface).Visibility='Visible'
    (Field conversationSurface).Opacity=1
    $type.GetField('threadPeer',$flags).SetValue($app,$peer)
    $type.GetField('threadRevision',$flags).SetValue($app,'fixture')
    $items=Field threadMessages
    $url='https://example.org/news/office-chat'
    foreach($i in 1..55){
        $body=if($i -eq 55){$url}else{"Повідомлення $i"}
        $row=ConvertTo-FixtureData @{id=[guid]::NewGuid().ToString();text=$body;sender_name='Колега';conversation_id=$peer;received=[DateTimeOffset]::Now.AddMinutes($i).ToString('o')}
        $item=[Activator]::CreateInstance($items.GetType().GetGenericArguments()[0],[object[]]@($row))
        $items.Add($item)
    }
    Invoke-Composer PaintThread @($true,0,-1)
    $window.UpdateLayout()
    Invoke-Composer TogglePin @($items[0])
    $target=(Field threadCards)[$items[54].Entry.Id]
    Invoke-Composer ShowTapbacks @($target,$items[54])
    $menu=Field tapbackBar
    $menu.Child.UpdateLayout()
    Click (Control $menu.Child 'TogglePin')
    Check ((Field currentPin) -eq $items[54].Entry.Id) 'Newest pin'
    $type.GetField('pins',$flags).SetValue($app,$null)
    Check (@(Invoke-Composer PinsFor @($peer)).Count -eq 2) 'Saved pins'
    Check (@(Invoke-Composer PinsFor @($seats[3].id)).Count -eq 0) 'Pins crossed conversations'
    $editor=Field composerText
    $editor.Text=$url
    Invoke-Composer UpdateComposerControls
    $window.UpdateLayout()
    (Field threadScroll).ScrollToEnd()
    Capture $window.Content 'pins.png'
    Check ((Field pinnedStrip).IsVisible) 'Pin banner not visible'
    Check ((Field draftPreview).Child -ne $null) 'Missing draft preview'
    $editor.Text=''
    Check ((Field draftPreview).Visibility -eq 'Collapsed') 'Stale draft'
    Click (Field nextPin)
    Check ((Field currentPin) -eq $items[0].Entry.Id) 'Cycle'
    Invoke-Composer JumpPin
    Check ((Field threadCards).ContainsKey($items[0].Entry.Id)) 'Jump to earlier history'
    $window.Width=600
    Capture $window.Content 'narrow-pins.png'
    Invoke-Composer TogglePin @($items[0])
    Invoke-Composer TogglePin @($items[54])
    Check ((Field pinnedStrip).Visibility -eq 'Collapsed') 'Unpin'
    'PASS multiple pins, restart, isolation, jump across pages, draft preview and removal'
} finally {
    $type.GetField('composerExit',$flags).SetValue($app,$true)
    if($window){$window.Close()}
    $rs.Dispose()
    [IO.Directory]::Delete($app.Root,$true)
}
