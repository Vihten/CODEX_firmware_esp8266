#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Package')]
param([Parameter(Mandatory,ParameterSetName='Package')][string]$PackageDirectory,
      [Parameter(Mandatory,ParameterSetName='Executable')][string]$TestExe,[string]$CellScreenshot)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
if (!$TestExe) {
    $wrapper=[IO.File]::ReadAllText((Join-Path $PackageDirectory 'agent_chat_ui.ps1'))
    $packed=[regex]::Match($wrapper,'\$packedExe = ''([A-Za-z0-9+/=]+)''')
    if (!$packed.Success) {throw 'Office map test needs a packed WPF build'}
    $stage=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('map-cell-build-'+[guid]::NewGuid()))).FullName
    try {
        $exe=Join-Path $stage 'OfficeChat.exe'
        [IO.File]::WriteAllBytes($exe,[Convert]::FromBase64String($packed.Groups[1].Value))
        $capture=if ($CellScreenshot) {@('-CellScreenshot',$CellScreenshot)} else {@()}
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -TestExe $exe @capture
        if ($LASTEXITCODE) {throw "Office map cell fixture failed ($LASTEXITCODE)"}
    } finally {[IO.Directory]::Delete($stage,$true)}
    return
}
$assembly=[Reflection.Assembly]::LoadFrom($TestExe)
$type=$assembly.GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$app.Root=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('map-cell-'+[guid]::NewGuid()))).FullName
$flags=[Reflection.BindingFlags]'Instance,NonPublic'

function Check($ok,$message) {if (!$ok) {throw $message}}
function Descendants($parent) {
    for ($i=0;$i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($parent);$i++) {
        $child=[Windows.Media.VisualTreeHelper]::GetChild($parent,$i)
        $child
        Descendants $child
    }
}
try {
    $type.GetMethod('BuildComposer',$flags).Invoke($app,@())
    $window=$type.GetField('composerWindow',$flags).GetValue($app)
    $type.GetMethod('SetOfficeView',$flags).Invoke($app,@($true))
    $window.WindowStartupLocation='Manual'
    $window.Left=-24000
    $window.ShowInTaskbar=$false
    $window.Width=1040
    $window.Height=720
    $window.Show()
    $window.UpdateLayout()
    $desks=$type.GetField('mapDesks',$flags).GetValue($app)
    $alex=($desks | Where-Object Name -ceq 'Олексій').Button
    $grid=$alex.Parent
    $cats=@($grid.Children | Where-Object { [Windows.Automation.AutomationProperties]::GetAutomationId($_) -ceq 'GreyCatDesk' })
    Check ($cats.Count -eq 1) 'Expected exactly one GreyCatDesk on the map'
    $cat=$cats[0]
    Check ([Windows.Controls.Grid]::GetColumn($cat) -eq 1 -and [Windows.Controls.Grid]::GetRow($cat) -eq 1 -and
        [Windows.Controls.Grid]::GetColumn($alex) -eq 1 -and [Windows.Controls.Grid]::GetRow($alex) -eq 2) 'Грей must sit directly above Олексій'
    Check ($cat.IsVisible -and !$cat.IsHitTestVisible -and !$cat.Focusable -and $desks.Name -cnotcontains 'Грей') 'Грей must be scenery, outside recipient selection'
    Check ([Windows.Automation.AutomationProperties]::GetName($cat) -ceq 'Грей') 'Missing accessible cat name'
    $children=@(Descendants $cat)
    Check (@($children | Where-Object { $_ -is [Windows.Controls.TextBlock] -and $_.IsVisible -and $_.Text -ceq 'Грей' }).Count -eq 1) 'Missing visible cat name'
    Check (@($children | Where-Object { $_ -is [Windows.Controls.Image] -and $_.IsVisible -and $_.Source -and $_.ActualWidth -gt 0 }).Count -eq 1) 'Missing cat portrait'
    Check (!($children | Where-Object { $_.Focusable -or $_.HasAnimatedProperties })) 'Cat contains a focusable or animated visual'
    $empty=@($grid.Children | Where-Object { [Windows.Automation.AutomationProperties]::GetName($_) -ceq 'Вільний стіл' })
    Check ($empty.Count -eq 1 -and [Windows.Controls.Grid]::GetColumn($empty[0]) -eq 0 -and
        [Windows.Controls.Grid]::GetRow($empty[0]) -eq 1 -and !$empty[0].Child) 'The adjacent empty desk changed'

    if ($CellScreenshot) {
        $surface=$window.Content
        $cell=[Windows.Rect]::new($grid.ColumnDefinitions[0].ActualWidth,$grid.RowDefinitions[0].ActualHeight,
            $grid.ColumnDefinitions[1].ActualWidth,$grid.RowDefinitions[1].ActualHeight)
        $bounds=$grid.TransformToAncestor($surface).TransformBounds($cell)
        Check (([Windows.Rect]::new($surface.RenderSize)).Contains($bounds)) 'Cat cell clipped outside the composer'
        $scale=2
        $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new([int][Math]::Ceiling($surface.ActualWidth*$scale),
            [int][Math]::Ceiling($surface.ActualHeight*$scale),96*$scale,96*$scale,[Windows.Media.PixelFormats]::Pbgra32)
        $bitmap.Render($surface)
        $x=[int][Math]::Floor($bounds.Left*$scale)
        $y=[int][Math]::Floor($bounds.Top*$scale)
        $area=[Windows.Int32Rect]::new($x,$y,[int][Math]::Ceiling($bounds.Right*$scale)-$x,[int][Math]::Ceiling($bounds.Bottom*$scale)-$y)
        $crop=[Windows.Media.Imaging.CroppedBitmap]::new($bitmap,$area)
        $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($crop))
        $file=[IO.File]::Create($CellScreenshot)
        try {$encoder.Save($file)} finally {$file.Dispose()}
    }
    'PASS static Грей cell above Олексій, separate from recipients, adjacent empty desk retained'
} finally {
    if ($window) {$type.GetField('composerExit',$flags).SetValue($app,$true);$window.Close()}
    [IO.Directory]::Delete($app.Root,$true)
}
