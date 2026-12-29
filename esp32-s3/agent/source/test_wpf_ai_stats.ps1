#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestExe,[string]$ScreenshotDirectory)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$app.Root=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('attention-input-'+[guid]::NewGuid()))).FullName
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
function Field($name) {$type.GetField($name,$flags).GetValue($app)}
function Invoke-Composer($name,[object[]]$parameters=@()) {
    $type.GetMethod($name,$flags).Invoke($app,$parameters)
}
function Check($condition,$reason) {if (!$condition) {throw $reason}}
$serializer=[Web.Script.Serialization.JavaScriptSerializer]::new()
function Data($value) {$serializer.DeserializeObject(($value | ConvertTo-Json -Depth 8 -Compress))}
function Snapshot { (Invoke-Composer ComposerSnapshot @('')) | ConvertFrom-Json }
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
        $surface.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Render)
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
try {
    Invoke-Composer BuildComposer
    $type.GetField('threadLoading',$flags).SetValue($app,$true)
    $window=Field composerWindow
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    $window.ShowInTaskbar=$false
    $window.ShowActivated=$false
    $window.Width=900
    $window.Show()
    $now=[DateTimeOffset]::UtcNow
    $week=$type.GetMethod('AiMonday',[Reflection.BindingFlags]'NonPublic,Static').Invoke($null,@($now)).ToString('yyyyMMdd')
    $t=$now.ToUnixTimeSeconds()
    $people=@('Влад','Олексій','Дімасік','Саша','Микола','Олег')
    $seats=@(foreach($i in 1..6){
        $id=$i.ToString('X8')
        $stats="$week,$(56000000*$i),$(2300000*(7-$i)),$(1570000014L*$i),650009992,38,59,$t"
        if($i -eq 4){$stats=''}
        if($i -eq 3){$stats="$week,0,-1,1000000,-1,-1,-1,$t"}
        @{id=$id;name=$people[$i-1];fingerprint=('AB'*32);enabled=($i -ne 2);status='У мережі';ai_stats=$stats}
    })
    $seats[4].status='Не на роботі'
    $seats[4].ai_stats="$week,280000000,4600000,7850000070,650009992,1,2,$t"
    $type.GetField('edgeEnabled',$flags).SetValue($app,$true)
    $roster=@{ready=$true;self_id=$seats[1].id;seats=$seats;map_seats=$seats;activity_expires_ms=$now.AddSeconds(30).ToUnixTimeMilliseconds()}
    Invoke-Composer ApplyComposerRoster @((Data $roster))
    Invoke-Composer SetOfficeView @($true)
    $window.UpdateLayout()
    $button=Control $window 'AiStatsButton'
    Check ($button.IsVisible) 'Stats missing'
    $boardPage=Control $window 'BoardPageLink'
    Check ($boardPage.IsVisible -and $boardPage.IsEnabled -and $boardPage.IsTabStop) 'Board link missing from office'
    $offline=@(Invoke-Composer AiUsers | Where-Object Id -eq '00000005')[0]
    Check ($offline.SavedCodex -and $offline.LimitCodex -eq -1 -and $offline.LimitClaude -eq -1) 'Offline stats revived limits'
    Capture $window.Content 'office.png'
    Click $button
    $popup=Field aiPopup
    Check ($popup.IsOpen) 'Stats did not open'
    Capture $popup.Child 'ai.png'
    Check ((Control $popup.Child 'AiLimit1').Text -ceq '38%') 'Codex quota'
    Check ((Control $popup.Child 'AiLimit2').Text -ceq '59%') 'Claude quota'
    $body=Field aiBody
    Check ([Windows.Automation.AutomationProperties]::GetAutomationId($body.Children[3]) -eq 'AiRank00000006') 'Combined ranking'
    Click (Control $popup.Child 'AiTab2')
    Check ([Windows.Automation.AutomationProperties]::GetAutomationId($body.Children[3]) -eq 'AiRank00000001') 'Claude ranking'
    $popup.IsOpen=$false
    $desk=Control $window 'MapSeat00000002'
    Check ($desk.ToolTip -and [Windows.Controls.ToolTipService]::GetShowOnDisabled($desk)) 'Disabled desk lacks tooltip'
    $tip=$desk.ToolTip
    $tip.PlacementTarget=$desk
    $tip.IsOpen=$true
    Capture $tip 'tip.png'
    Check ($tip.Content.Children.Count -ge 6) 'Missing personal totals'
    $count=[Windows.Forms.Screen]::AllScreens.Length
    Check ((Control $tip.Content 'OwnDeskDisplays').Text.StartsWith("$count екран")) 'Wrong display count'
    $directions=(Control $tip.Content 'OwnDeskDirections').Text
    Check ($directions.Contains('← Влад') -and $directions.Contains('→ Саша') -and $directions.Contains('↗ Нестор')) 'Wrong desk directions'
    $tip.IsOpen=$false
    foreach($seat in $seats){$seat.ai_stats="$week,1,2,3,4,0,0,$($t-600)"}
    Invoke-Composer ApplyComposerRoster @((Data $roster))
    $window.Width=520
    $window.UpdateLayout()
    Check ($boardPage.IsVisible -and $boardPage.ActualWidth -ge 120) 'Board link clipped'
    Capture $window.Content 'narrow.png'
    Click $button
    Check ((Control $popup.Child 'AiLimit1').Text -ceq '—') 'Stale limits'
    $popup.IsOpen=$false
    'PASS AI dashboard, stale limits, sorting, own desk tooltip'
} finally {
    $type.GetField('composerExit',$flags).SetValue($app,$true)
    if($window){$window.Close()}
    [IO.Directory]::Delete($app.Root,$true)
}
