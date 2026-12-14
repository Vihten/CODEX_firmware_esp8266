#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Package')]
param([Parameter(Mandatory,ParameterSetName='Package')][string]$PackageDirectory,
      [Parameter(Mandatory,ParameterSetName='Executable')][string]$TestExe,
      [double]$Minutes=8)
$ErrorActionPreference='Stop'
if ($PackageDirectory) {
    $wrapper=[IO.File]::ReadAllText((Join-Path $PackageDirectory 'agent_chat_ui.ps1'))
    $packed=[regex]::Match($wrapper,'\$packedExe = ''([A-Za-z0-9+/=]+)''')
    if (!$packed.Success) {throw 'Missing packed WPF executable'}
    $stage=[IO.Directory]::CreateDirectory((Join-Path $env:TEMP ('grey-life-'+[guid]::NewGuid()))).FullName
    try {
        $exe=Join-Path $stage 'OfficeChat.exe'
        [IO.File]::WriteAllBytes($exe,[Convert]::FromBase64String($packed.Groups[1].Value))
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -TestExe $exe -Minutes $Minutes
        if ($LASTEXITCODE) {throw "Grey life fixture failed ($LASTEXITCODE)"}
    } finally {[IO.Directory]::Delete($stage,$true)}
    return
}
Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$app.Root=[IO.Directory]::CreateDirectory((Join-Path $env:TEMP ('grey-life-chat-'+[guid]::NewGuid()))).FullName
$flags=[Reflection.BindingFlags]'NonPublic,Public,Instance'
function Field($name) {$type.GetField($name,$flags).GetValue($app)}
function Set-Field($name,$value) {$type.GetField($name,$flags).SetValue($app,$value)}
function Invoke-Chat($name,[object[]]$arguments=@()) {$plain=[object[]]@($arguments | ForEach-Object {if ($_ -is [Management.Automation.PSObject]) {$_.psobject.BaseObject} else {$_}}); $type.GetMethod($name,$flags).Invoke($app,$plain)}
function Check($ok,$why) {if (!$ok) {throw $why}}
function Pump {
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
    $window.UpdateLayout()
}
$script:clock=0
function Tick([double]$seconds=.05) {
    # The window's own timer would interleave real time with the simulated clock.
    (Field greyTimer).Stop()
    $script:clock+=$seconds
    Invoke-Chat RenderGreyPose @([double]$script:clock)
}
function Pointer($point) {
    $value=if ($null -eq $point) {$null} else {[Nullable[Windows.Point]]$point}
    Set-Field greyPointerTest $value
}
function Act {Field greyAct}
function Path {,$type.GetField('greyPath',$flags).GetValue($app)}
function Snacks {,$type.GetField('greySnacks',$flags).GetValue($app)}
# A climb is only real along a bubble's own side: the upright body touches it and at most
# the hind paws hang below its bottom edge, and his feet never rise past its rim. Anything else
# would be climbing thin air.
function On-Wall($leg) {
    $scale=(Field greyScale).ScaleX
    foreach ($ledge in @(Field greyLedges)) {
        if (!$ledge.Source) {continue}
        $box=Invoke-Chat GreyBounds @($ledge.Source)
        if ($box.IsEmpty) {continue}
        $beside=[Math]::Abs($leg.From.X+46*$scale-$box.Left) -lt 3 -or [Math]::Abs($leg.From.X+22*$scale-$box.Right) -lt 3
        if ($beside -and $leg.From.Y -le $box.Bottom+14*$scale+1.5 -and $leg.To.Y -ge $box.Top+10 -and $leg.To.Y -lt $leg.From.Y) {return $true}
    }
    return $false
}
function Moving {$null -ne (Field greyMove) -or (Path).Count -gt 0}
function Simulate([double]$seconds,[string]$label) {
    $seen=@{}
    $stage=Field greyStage
    $lastX=Field greyX; $lastFeet=Field greyFeet
    $steps=[int]($seconds/.05)
    for ($i=0;$i -lt $steps;$i++) {
        Tick
        $x=Field greyX; $feet=Field greyFeet
        $stage=Field greyStage
        $scale=(Field greyScale).ScaleX
        Check (![double]::IsNaN($x) -and ![double]::IsNaN($feet) -and ![double]::IsInfinity($x) -and ![double]::IsInfinity($feet)) "$label produced NaN"
        $top=$feet-45*$scale
        Check ($x -ge $stage.Left-.5 -and $x+68*$scale -le $stage.Right+.5 -and $top -ge $stage.Top-.5 -and $top+54*$scale -le $stage.Bottom+.5) "$label left the stage at $x,$feet in $stage"
        $jump=[Math]::Sqrt(($x-$lastX)*($x-$lastX)+($feet-$lastFeet)*($feet-$lastFeet))
        Check ($jump -lt 60) "$label teleported $jump px during $(Act): ($lastX,$lastFeet)->($x,$feet) on=$((Field greyOn).Y) src=$((Field greyOn).Source) floor=$((Field greyFloor).Y) step=$i move=$((Field greyMove).Kind)"
        $lastX=$x; $lastFeet=$feet
        $seen[(Act)]=1
        $move=Field greyMove
        if ($move) {
            $seen[$move.Kind]=1
            if (![object]::ReferenceEquals($move,$script:lastLeg)) {
                $script:lastLeg=$move
                if ($move.Kind -ceq 'climb') {
                    $script:climbs++
                    Check (On-Wall $move) "$label climbed thin air at x=$($move.From.X) from $($move.From.Y) to $($move.To.Y)"
                } elseif ($move.Kind -ceq 'jump') {
                    if ($move.From.Y-$move.To.Y -gt 40) {$script:leaps++}
                    Check ($move.From.Y-$move.To.Y -le 137) "$label leapt $($move.From.Y-$move.To.Y) px up in one bound"
                } elseif ($move.Kind -cne 'fall') {
                    Check ([Math]::Abs($move.From.Y-$move.To.Y) -lt 5) "$label walked through the air from $($move.From) to $($move.To)"
                }
            }
        }
    }
    return $seen
}
try {
    Invoke-Chat BuildComposer
    $window=Field composerWindow
    Set-Field threadLoading $true
    Set-Field composerLoaded $true
    $roster=[Web.Script.Serialization.JavaScriptSerializer]::new().DeserializeObject(
        '{"ready":true,"self_id":"00000002","seats":[{"id":"board","name":"Local fixture board","enabled":true}]}')
    Invoke-Chat ApplyComposerRoster @($roster)
    Invoke-Chat SetOfficeView @($false)
    Invoke-Chat SelectConversation @('board')
    $window.WindowStartupLocation='Manual'
    $window.Left=-24000
    $window.ShowInTaskbar=$false
    $window.Width=960
    $window.Height=720
    $window.Show()
    Pump
    $motion=$type.Assembly.GetType('OfficeChat.Motion').GetProperty('Enabled').GetValue($null)
    if (!$motion) {'SKIP Grey life needs system animations enabled.'; return}
    # Stand-in message bubbles: the thread feed is where Grey looks for ledges in a chat.
    $feed=Field threadFeed
    $cards=@()
    for ($i=0;$i -lt 7;$i++) {
        $bubble=[Windows.Controls.Border]::new()
        $bubble.Width=@(260,320,200,380,240,300,280)[$i]; $bubble.Height=@(54,70,46,90,54,62,48)[$i]
        $bubble.Margin=[Windows.Thickness]::new(0,8,0,8)
        # Runs on one side, like a real thread: Grey must not perch on top of the message above.
        $bubble.HorizontalAlignment=@('Left','Left','Left','Right','Right','Left','Right')[$i]
        $bubble.CornerRadius=[Windows.CornerRadius]::new(16)
        $bubble.Background=[Windows.Media.SolidColorBrush]::new([Windows.Media.Color]::FromRgb(220,236,252))
        [void]$feed.Children.Add($bubble); $cards+=$bubble
    }
    Pump
    (Field greyTimer).Stop()
    Set-Field greyRandom ([Random]::new(20261209))
    Pointer $null
    for ($i=0;$i -lt 20;$i++) {Tick}
    $ledges=@(Field greyLedges)
    Check (@($ledges | Where-Object {$_.Source -and $cards -contains $_.Source}).Count -ge 2) 'Ledges are not tied to message bubbles'
    $feetHeight=45*(Field greyScale).ScaleX
    # Ledges he picks for himself leave the message above uncovered; cramped ones only catch him.
    foreach ($ledge in $ledges | Where-Object {$_.Source -and !$_.Cramped}) {
        $headroom=[Windows.Rect]::new($ledge.Left,$ledge.Y-$feetHeight,$ledge.Right-$ledge.Left,$feetHeight-1)
        foreach ($card in $cards) {
            if ([object]::ReferenceEquals($card,$ledge.Source)) {continue}
            Check (!$headroom.IntersectsWith((Invoke-Chat GreyBounds @($card)))) "A ledge at $($ledge.Y) puts Grey over another bubble"
        }
    }
    # In a chat the floor is the composer's top rim, not the bottom edge of the window.
    $rim=Invoke-Chat GreyBounds @((Field composerShelf))
    Check (!$rim.IsEmpty -and [Math]::Abs((Field greyFloor).Y-($rim.Top+2)) -lt .5) "Grey's floor is not the composer rim: floor=$((Field greyFloor).Y) rim=$($rim.Top)"

    # Switching conversations: Grey climbs out from behind one of the messages on screen.
    $last=''; $ways=@{}
    for ($attempt=0;$attempt -lt 12;$attempt++) {
        Invoke-Chat GreyEnterThread
        Tick
        $way=Field greyEntry; $ways[$way]=1
        Check ((Act) -ceq 'emerge' -and $way -cne $last) "A conversation switch did not bring Grey in, or the same way twice (act=$(Act), $last then $way)"
        $last=$way
        if ($way -ceq 'walk') {Check ([object]::ReferenceEquals((Field greyOn),(Field greyFloor))) 'Walking in does not follow the floor'}
        else {Check ((Field greyOn).Source -and $cards -contains (Field greyOn).Source) "A conversation switch did not bring Grey out of a message ($way)"}
        $sprite=Field greySprite
        $hidden=$false; $x=Field greyX
        $was=(Field greyPosition).X; $from=$was; $peak=0.0
        for ($i=0;$i -lt 400 -and (Act) -ceq 'emerge';$i++) {
            Tick .016
            if ((Act) -cne 'emerge') {break}
            $at=(Field greyPosition)
            Check ([Math]::Abs($at.X-$was) -lt 12) "Grey jumped sideways while entering ($way)"
            $was=$at.X
            $peak=[Math]::Max($peak,(Field greyFeet)-45*(Field greyScale).ScaleX-$at.Y)
            # The first frame shows at most a sliver of him.
            if ($i -eq 0) {
                $cut=if ($sprite.Clip) {$sprite.Clip.Bounds} else {$null}
                $hidden=switch ($way) {
                    'clamber' {$sprite.Action -ceq 'clamber'}
                    'pop' {$cut -and $cut.Bottom -lt 15}
                    'walk' {$cut -and ($cut.Left -gt 55 -or $cut.Right -lt 13)}
                }
            }
        }
        Check $hidden "Grey was in plain view before he came in ($way)"
        Check ([Math]::Abs((Field greyPosition).X-$x) -lt 2) "The entrance ended away from his place ($way)"
        if ($way -ceq 'pop') {Check ($peak -gt 25) "Springing out he never left the ledge ($peak)"}
        if ($way -ceq 'walk') {Check ([Math]::Abs($from-$x) -gt 60) 'Walking in covered no ground'}
        for ($i=0;$i -lt 10;$i++) {Tick}
        Check ((Act) -cne 'emerge' -and $null -eq $sprite.Clip) "Grey stayed half hidden after entering ($way)"
    }
    Check ($ways.Count -eq 3) "Only these entrances were seen: $($ways.Keys -join ',')"

    $all=@{}
    $script:climbs=0; $script:leaps=0; $script:lastLeg=$null
    foreach ($size in @(@(960,720),@(620,520),@(1280,900))) {
        $window.Width=$size[0]; $window.Height=$size[1]
        Pump
        Tick 0
        $seen=Simulate ($Minutes*60/3) "$($size[0])x$($size[1])"
        foreach ($k in $seen.Keys) {$all[$k]=1}
    }
    foreach ($needed in 'sit','groom','loaf','sleep','stretch','catch','emerge','walk','jump') {
        Check ($all.ContainsKey($needed)) "Grey never did '$needed' in $Minutes simulated minutes (saw $($all.Keys -join ','))"
    }
    Check ($script:climbs+$script:leaps -ge [Math]::Max(4,[int]($Minutes/2))) "Grey went up only by $($script:climbs) climbs and $($script:leaps) leaps in $Minutes simulated minutes"
    # Distant ledges: a chain of leaps and wall scrambles up from the floor, and a drop back down.
    $window.Width=960; $window.Height=720; Pump
    for ($i=0;$i -lt 20;$i++) {Tick}
    $floor=Field greyFloor
    function Ground {
        (Path).Clear(); Set-Field greyMove $null
        Set-Field greyOn $floor; Set-Field greyFeet ([double]$floor.Y); Set-Field greyX ([double]$floor.Left+10)
    }
    function Check-Route($what) {
        foreach ($leg in @((Path).ToArray())) {
            if ($leg.Kind -ceq 'climb') {Check (On-Wall $leg) "$what climbs thin air at x=$($leg.From.X) from $($leg.From.Y) to $($leg.To.Y)"}
            elseif ($leg.Kind -ceq 'jump') {Check ($leg.From.Y-$leg.To.Y -le 137) "$what leaps $($leg.From.Y-$leg.To.Y) px up in one bound"}
            elseif ($leg.Kind -cne 'fall') {Check ([Math]::Abs($leg.From.Y-$leg.To.Y) -lt 5) "$what walks through the air from $($leg.From) to $($leg.To)"}
        }
    }
    Ground
    $far=@(Field greyLedges) | Where-Object {$_ -ne $floor -and $floor.Y-$_.Y -gt 140} | Sort-Object Y
    Check ($far) 'Fixture has no ledge far above the floor'
    # With leaps preferred he gets there bound by bound.
    Set-Field greyClimbBias ([double]0)
    $high=$far | Where-Object {Ground; Invoke-Chat GoGrey @($_,[double]$_.Left,'walk')} | Select-Object -First 1
    Check ($high) 'Grey could not plan a way up to any high bubble'
    Ground
    $null=Invoke-Chat GoGrey @($high,[double]$high.Left,'walk')
    Check (@((Path).ToArray() | Where-Object {$_.Kind -ceq 'jump' -or $_.Kind -ceq 'climb'}).Count -ge 2) 'A far bubble was reached in a single bound'
    Check-Route 'The way up'
    # With scrambling preferred the same trip goes up the sides of the bubbles themselves.
    Set-Field greyClimbBias ([double]1)
    Ground
    $null=Invoke-Chat GoGrey @($high,[double]$high.Left,'walk')
    Set-Field greyNext 'sit'
    $climb=@((Path).ToArray() | Where-Object Kind -ceq 'climb')
    Check ($climb.Count -ge 1) 'A route that prefers scrambling has no climb'
    Check-Route 'The scramble up'
    for ($i=0;$i -lt 1500 -and (Moving);$i++) {Tick}
    Set-Field greyClimbBias ([double].5)
    Check ((Field greyOn) -and [object]::ReferenceEquals((Field greyOn).Source,$high.Source) -and [Math]::Abs((Field greyFeet)-$high.Y) -lt .5) 'Grey did not arrive on the high bubble'
    Check (Invoke-Chat GoGrey @($floor,[double]$floor.Left,'walk')) 'Grey could not plan the way down'
    Set-Field greyNext 'sit'
    $kinds=((Path).ToArray() | ForEach-Object {"$($_.Kind):$([int]$_.From.Y)->$([int]$_.To.Y)"}) -join ' '
    Check (@((Path).ToArray() | Where-Object Kind -ceq 'fall').Count -eq 1) 'Way down has no drop'
    for ($i=0;$i -lt 900 -and (Moving);$i++) {Tick}
    Check ([object]::ReferenceEquals((Field greyOn),$floor)) "Grey did not get back to the floor: on=$((Field greyOn).Y) feet=$(Field greyFeet) x=$(Field greyX) moving=$(Moving) act=$(Act) floor=$($floor.Left)..$($floor.Right)@$($floor.Y) planned=$kinds"

    # Pointer play: a wiggling pointer in front of a sitting Grey earns a swat.
    $window.Width=960; $window.Height=720; Pump; Tick 0
    (Path).Clear(); Set-Field greyMove $null
    Set-Field greyOn (Field greyFloor); Set-Field greyFeet (Field greyFloor).Y
    Set-Field greyRight $true
    Invoke-Chat StartGreyAct @('sit',[double]30)
    Set-Field greySwatReady ([double]0)
    Tick
    $head=Invoke-Chat GreyHead
    $swatted=$false
    for ($i=0;$i -lt 30 -and !$swatted;$i++) {
        Pointer ([Windows.Point]::new($head.X+22+12*($i%2),$head.Y-14))
        Tick
        $swatted=(Act) -ceq 'swat'
    }
    Check $swatted 'A wiggling pointer by the head did not get a swat'
    for ($i=0;$i -lt 20;$i++) {Pointer $null; Tick}

    # Petting: a resting pointer over Grey brings hearts; lingering makes him move aside.
    (Path).Clear(); Set-Field greyMove $null
    Invoke-Chat StartGreyAct @('sit',[double]30)
    $x=Field greyX; $feet=Field greyFeet; $scale=(Field greyScale).ScaleX
    $body=[Windows.Point]::new($x+34*$scale,$feet-22*$scale)
    for ($i=0;$i -lt 30;$i++) {Pointer $body; Tick}
    Check ((Field greyHearts) -gt .5) 'Petting did not make Grey purr'
    $moved=$false
    for ($i=0;$i -lt 70 -and !$moved;$i++) {Pointer $body; Tick; $moved=Moving}
    Check $moved 'Grey stayed under a lingering pointer'
    Pointer $null
    for ($i=0;$i -lt 200 -and (Moving);$i++) {Tick}

    # A sleeping Grey wakes with a stretch when stroked.
    (Path).Clear(); Set-Field greyMove $null
    $floor=Field greyFloor
    Set-Field greyOn $floor; Set-Field greyFeet ([double]$floor.Y); Set-Field greyX ([double]$floor.Left+10)
    Invoke-Chat StartGreyAct @('sleep',[double]60)
    $x=Field greyX; $feet=Field greyFeet
    $body=[Windows.Point]::new($x+34*$scale,$feet-15*$scale)
    for ($i=0;$i -lt 40 -and (Act) -ceq 'sleep';$i++) {Pointer $body; Tick}
    Check ((Act) -ceq 'stretch') 'Stroking did not wake Grey'
    Pointer $null
    for ($i=0;$i -lt 60;$i++) {Tick}

    # A new incoming message sends Grey to it, or at least makes him look up.
    (Path).Clear(); Set-Field greyMove $null
    Set-Field greyOn (Field greyFloor); Set-Field greyFeet (Field greyFloor).Y
    Invoke-Chat StartGreyAct @('sit',[double]30)
    $reacted=$false
    for ($round=0;$round -lt 6 -and !$reacted;$round++) {
        Invoke-Chat GreyNoticeMessage @($cards[-1],$false)
        Tick
        $move=@((Path).ToArray())+@(Field greyMove) | Where-Object {$_}
        $reacted=((Act) -ceq 'perk') -or ($move | Where-Object {$_.Onto -and $_.Onto.Source -eq $cards[-1]})
    }
    Check $reacted 'A new message did not catch Grey''s attention'

    # Scrolling the bubble away from under him makes him drop, not hover in mid-air.
    for ($i=0;$i -lt 400 -and (Moving);$i++) {Tick}
    for ($i=0;$i -lt 20;$i++) {Tick}
    $on=@(Field greyLedges) | Where-Object {$_.Source -and $cards -contains $_.Source} | Select-Object -First 1
    Check ($on) 'Expected a ledge on a bubble'
    $perch=$on.Source
    (Path).Clear(); Set-Field greyMove $null
    Set-Field greyOn $on; Set-Field greyX ([double]$on.Left); Set-Field greyFeet ([double]$on.Y)
    Invoke-Chat StartGreyAct @('sit',[double]30)
    Tick
    Check ((Field greyOn) -and [object]::ReferenceEquals((Field greyOn).Source,$perch) -and !(Moving)) 'Grey would not sit on a bubble'
    $perch.Visibility='Collapsed'; Pump
    Tick
    Check ((Moving) -and (Field greyMove).Kind -ceq 'fall') 'Grey did not fall when his bubble vanished'
    for ($i=0;$i -lt 100 -and (Moving);$i++) {Tick}
    Check (!(Moving) -and [Math]::Abs((Field greyFeet)-(Field greyOn).Y) -lt .5) 'Grey did not land on something after falling'
    $perch.Visibility='Visible'; Pump

    # Carrying: a plain click leaves Grey (and the click) alone; a drag lifts him by the scruff.
    function Seat {
        for ($i=0;$i -lt 400 -and (Moving);$i++) {Tick}
        (Path).Clear(); Set-Field greyMove $null
        $base=Field greyFloor
        Set-Field greyOn $base; Set-Field greyFeet ([double]$base.Y); Set-Field greyX ([double]$base.Left+10)
        Set-Field greyRight $true
        Invoke-Chat StartGreyAct @('sit',[double]60)
        Tick
    }
    for ($i=0;$i -lt 20;$i++) {Tick}
    Seat
    $scale=(Field greyScale).ScaleX
    $body=[Windows.Point]::new((Field greyX)+34*$scale,(Field greyFeet)-22*$scale)
    Check (!(Invoke-Chat GreyPress @($body))) 'Pressing Grey swallowed the click'
    Check (!(Invoke-Chat GreyRelease @($body)) -and !(Field greyHeld)) 'A plain click picked Grey up'
    $null=Invoke-Chat GreyPress @($body)
    Check (!(Invoke-Chat GreyDrag @([Windows.Point]::new($body.X+3,$body.Y))) -and !(Field greyHeld)) 'A twitch of the mouse picked Grey up'
    $shelf=@(Field greyLedges) | Where-Object {$_.Source -and $cards -contains $_.Source} | Sort-Object Y | Select-Object -Last 1
    Check ($shelf) 'Expected a bubble to drop Grey on'
    $drop=[Windows.Point]::new(($shelf.Left+$shelf.Right)/2,$shelf.Y-70)
    Check ((Invoke-Chat GreyDrag @($drop)) -and (Field greyHeld) -and (Act) -ceq 'held') 'Dragging did not lift Grey'
    Tick
    Check ((Field greySprite).Action -ceq 'held' -and [Math]::Abs((Field greyX)+44*$scale-$drop.X) -lt 1.5) 'A carried Grey does not hang from the hand'
    $sway=[Windows.Point]::new($drop.X+30,$drop.Y)
    $null=Invoke-Chat GreyDrag @($sway); Tick
    $null=Invoke-Chat GreyDrag @($drop); Tick
    Check (Invoke-Chat GreyRelease @($drop)) 'Letting go of Grey was not handled'
    Check (!(Field greyHeld) -and (Moving)) 'A released Grey did not fall'
    for ($i=0;$i -lt 200 -and (Moving);$i++) {Tick}
    Check ((Field greyOn) -and [object]::ReferenceEquals((Field greyOn).Source,$shelf.Source) -and [Math]::Abs((Field greyFeet)-(Field greyOn).Y) -lt .5) 'Dropped Grey did not land on the bubble below'

    # Set against the side of a bubble he takes hold of it, hangs a moment and scrambles up on top.
    Seat
    for ($i=0;$i -lt 20;$i++) {Tick}
    Seat
    $scale=(Field greyScale).ScaleX
    $stageNow=Field greyStage
    $grip=$null
    foreach ($ledge in (@(Field greyLedges) | Where-Object {$_.Source -and $cards -contains $_.Source} | Sort-Object Y -Descending)) {
        $box=Invoke-Chat GreyBounds @($ledge.Source)
        if ($box.Left-46*$scale -ge $stageNow.Left+2) {$grip=@{Ledge=$ledge;Box=$box;X=$box.Left;Want=$box.Left-46*$scale}; break}
        if ($box.Right+46*$scale -le $stageNow.Right-2) {$grip=@{Ledge=$ledge;Box=$box;X=$box.Right;Want=$box.Right-22*$scale}; break}
    }
    Check ($grip) 'Fixture has no bubble with room beside it'
    $body=[Windows.Point]::new((Field greyX)+34*$scale,(Field greyFeet)-22*$scale)
    $null=Invoke-Chat GreyPress @($body)
    $hold=[Windows.Point]::new($grip.X+4,$grip.Box.Top+$grip.Box.Height/2)
    Check (Invoke-Chat GreyDrag @($hold)) 'Dragging did not lift Grey for the wall'
    Tick
    Check (Invoke-Chat GreyRelease @($hold)) 'Letting go at a wall was not handled'
    Check ((Act) -ceq 'cling' -and [Math]::Abs((Field greyX)-$grip.Want) -lt 1) "Grey did not take hold of the bubble's side (act=$(Act), x=$(Field greyX), wanted $($grip.Want))"
    Tick
    Check ((Field greySprite).Action -ceq 'climb' -and (Field greyFeet) -le $grip.Box.Bottom+14*$scale+1 -and (Field greyFeet) -ge $grip.Box.Top+10) 'A clinging Grey is not on the wall'
    for ($i=0;$i -lt 600 -and ((Act) -ceq 'cling' -or (Moving));$i++) {Tick}
    Check ((Field greyOn) -and [object]::ReferenceEquals((Field greyOn).Source,$grip.Ledge.Source) -and [Math]::Abs((Field greyFeet)-(Field greyOn).Y) -lt .5) 'Grey did not scramble from the wall onto the bubble'

    # Every message holds him: dropped onto any card he lands on it, however close the one above.
    foreach ($card in $cards) {
        $box=Invoke-Chat GreyBounds @($card)
        $stageNow=Field greyStage
        if ($box.IsEmpty -or $box.Width -lt 68*$scale*.6 -or $box.Top-45*$scale -lt $stageNow.Top+2 -or $box.Top -gt (Field greyFloor).Y-12) {continue}
        Seat
        $body=[Windows.Point]::new((Field greyX)+34*$scale,(Field greyFeet)-22*$scale)
        $null=Invoke-Chat GreyPress @($body)
        $above=[Windows.Point]::new($box.Left+$box.Width/2,$box.Top-30)
        $null=Invoke-Chat GreyDrag @($above); Tick
        $null=Invoke-Chat GreyRelease @($above)
        for ($i=0;$i -lt 300 -and (Moving);$i++) {Tick}
        Tick
        Check ([Math]::Abs((Field greyFeet)-($box.Top+1)) -lt 1.5) "Grey fell through the message at $box (feet $(Field greyFeet))"
    }

    # Scrolling carries him along with his message in the same frame.
    $scroller=Field threadScroll
    if ($scroller.ScrollableHeight -gt 30) {
        $rest=@(Field greyLedges) | Where-Object {$_.Source -and !$_.Cramped} | Sort-Object Y | Select-Object -Last 1
        (Path).Clear(); Set-Field greyMove $null
        Set-Field greyOn $rest; Set-Field greyFeet ([double]$rest.Y); Set-Field greyX ([double]$rest.Left)
        Invoke-Chat StartGreyAct @('sit',[double]60); Tick
        $was=(Invoke-Chat GreyBounds @($rest.Source)).Top
        $scroller.ScrollToVerticalOffset($scroller.VerticalOffset-[Math]::Min(18,$scroller.VerticalOffset)); Pump
        $now=(Invoke-Chat GreyBounds @($rest.Source)).Top
        Check ([Math]::Abs($now-$was) -gt 2) 'The fixture did not scroll'
        Check ([Math]::Abs((Field greyFeet)-($now+1)) -lt .6) "Grey lagged behind his message while scrolling (feet $(Field greyFeet), message top $now)"
        $scroller.ScrollToBottom(); Pump; Tick
    } else {'NOTE the fixture conversation does not scroll; the scroll check was skipped'}

    # Weight: he gathers speed, brakes before the goal and runs his speed out before turning back.
    Seat
    $scale=(Field greyScale).ScaleX
    $base=Field greyFloor
    Check ($base.Right-$base.Left -gt 320) 'Fixture floor is too short for a run'
    $goal=[double]$base.Left+230
    $null=Invoke-Chat GoGrey @($base,$goal,'run'); Set-Field greyNext 'sit'
    $speeds=@(); $leaned=0.0; $at=Field greyX
    for ($i=0;$i -lt 400 -and (Moving);$i++) {Tick .016; $speeds+=((Field greyX)-$at)/.016; $at=Field greyX; $leaned=[Math]::Max($leaned,[Math]::Abs((Field greySkew).AngleX))}
    $top=($speeds | Measure-Object -Maximum).Maximum
    Check ($top -gt 100 -and $speeds[2] -lt $top*.3 -and $speeds[-4] -lt $top*.5) "A run starts or stops dead (first $($speeds[2]), top $top, last $($speeds[-4]))"
    Check ($leaned -gt 2 -and $leaned -lt 14) "The body does not lag behind the feet (lean $leaned)"
    Check ([Math]::Abs((Field greyX)-$goal) -lt 1) "The run missed its goal by $((Field greyX)-$goal)"
    Seat
    $null=Invoke-Chat GoGrey @($base,$goal,'run')
    for ($i=0;$i -lt 45;$i++) {Tick .016}
    $turn=Field greyX
    $null=Invoke-Chat GoGrey @($base,([double]$base.Left+10),'run'); Set-Field greyNext 'sit'
    for ($i=0;$i -lt 6;$i++) {Tick .016}
    Check ((Field greyX) -gt $turn+4 -and (Field greyRight)) 'Turning back mid-run stopped him dead'
    for ($i=0;$i -lt 400 -and (Moving);$i++) {Tick .016}
    Check ([Math]::Abs((Field greyX)-$base.Left-10) -lt 1) 'He never came back after turning'

    # Held, he swings on after the hand stops; let go at rest he just drops, let go in motion he flies.
    function Lift {
        Seat
        $script:grip=[Windows.Point]::new((Field greyX)+34*$scale,(Field greyFeet)-22*$scale)
        $null=Invoke-Chat GreyPress @($script:grip)
        for ($k=1;$k -le 20;$k++) {$script:hand=[Windows.Point]::new($script:grip.X+10+6*$k,$script:grip.Y-50-$k); $null=Invoke-Chat GreyDrag @($script:hand); Tick .016}
    }
    Lift
    $trail=Field greySwing; $forward=0.0
    for ($i=0;$i -lt 40;$i++) {Tick .016; $forward=[Math]::Min($forward,(Field greySwing))}
    Check ($trail -gt 8 -and $forward -lt -5) "A carried Grey does not swing (trailing $trail, forward $forward)"
    for ($i=0;$i -lt 200;$i++) {Tick .016}
    Check ([Math]::Abs((Field greySwing)) -lt 1) 'A carried Grey never hangs still'
    $null=Invoke-Chat GreyRelease @($hand)
    Check (!(Field greyMove) -or (Field greyMove).Kind -cne 'toss') 'Letting go with a still hand threw him'
    Lift
    $from=Field greyX
    $null=Invoke-Chat GreyRelease @($hand)
    Check ((Field greyMove).Kind -ceq 'toss') 'Letting go in mid-swing did not throw him'
    $sunk=0.0
    for ($i=0;$i -lt 400 -and (Moving);$i++) {
        Tick .016
        $sunk=[Math]::Max($sunk,(Field greySquash))
        $st=Field greyStage
        Check ((Field greyX) -ge $st.Left-.5 -and (Field greyX)+68*$scale -le $st.Right+.5) 'The throw carried him off the stage'
    }
    Check ((Field greyX) -gt $from+40) "The throw had no momentum ($from to $(Field greyX))"
    Check ((Field greyOn) -and [Math]::Abs((Field greyFeet)-(Field greyOn).Y) -lt .5) 'A thrown Grey did not land on a ledge'
    Check ($sunk -gt .03) "Landing has no weight (sank $sunk)"
    # Thrown hard at the edge of the stage he glances off it and still lands.
    Lift
    Set-Field greyHandSpeed ([Windows.Vector]::new(2400,-2400))
    $null=Invoke-Chat GreyRelease @($hand)
    for ($i=0;$i -lt 600 -and (Moving);$i++) {Tick .05; $st=Field greyStage; Check ((Field greyX) -ge $st.Left-.5 -and (Field greyX)+68*$scale -le $st.Right+.5 -and (Field greyFeet)-45*$scale -ge $st.Top-.5) 'A hard throw left the stage'}
    Check (!(Moving) -and (Field greyOn) -and [Math]::Abs((Field greyFeet)-(Field greyOn).Y) -lt .5) 'A hard throw never came down'
    # Every spring comes to rest, so a sitting cat costs no more than before.
    Invoke-Chat StartGreyAct @('sit',[double]60)
    for ($i=0;$i -lt 300;$i++) {Tick .016}
    Check (!(Invoke-Chat GreySwaying)) 'Body and tail never settle'
    # Mischief, each started on purpose: which ones a short random run draws is down to luck.
    Seat
    Invoke-Chat StartGreyAct @('roll',[double]2); Tick
    Check ((Field greySprite).Action -ceq 'roll') 'Rolling over does not show the belly-up pose'
    Seat
    Invoke-Chat StartGreyAct @('peek',[double]3)
    $ducked=$false
    for ($i=0;$i -lt 60 -and !$ducked;$i++) {Tick; $clip=(Field greySprite).Clip; $ducked=$clip -and $clip.Bounds.Bottom -lt 40}
    Check $ducked 'Peeking Grey did not duck behind his ledge'
    for ($i=0;$i -lt 300 -and (Act) -ceq 'peek' -and !(Moving);$i++) {Tick}
    Tick
    # Setting off straight from the hiding place keeps the act's name until he arrives.
    Check (((Act) -cne 'peek' -or (Moving)) -and !(Field greySprite).Clip) 'Grey stayed hidden after peeking'
    Seat
    $from=Field greyX
    Invoke-Chat StartGreyAct @('wiggle',[double]1); Tick
    Check ((Field greySprite).Action -ceq 'wiggle') 'The wind-up before a pounce has no pose'
    $pounce=$null
    for ($i=0;$i -lt 120 -and !$pounce;$i++) {Tick; $pounce=Field greyMove}
    Check ($pounce -and $pounce.Kind -ceq 'jump' -and [object]::ReferenceEquals($pounce.Onto,(Field greyFloor))) 'The wiggle did not end in a pounce along the same ledge'
    for ($i=0;$i -lt 200 -and (Moving);$i++) {Tick}
    Check ((Field greyX) -gt $from+30 -and [Math]::Abs((Field greyFeet)-(Field greyFloor).Y) -lt .5) 'The pounce did not carry Grey forward along the floor'

    # Feeding: the pouch stands clear of every message and hands out treats.
    Seat
    Set-Field greyFull ([double]0)
    $pouch=Field greyPouch
    Check (!$pouch.IsEmpty -and (Field greyTreats).PouchShown) 'No treat pouch in the conversation'
    Check (!(Field greyTreats).IsHitTestVisible) 'The treat layer intercepts clicks'
    foreach ($card in $cards) {Check (!$pouch.IntersectsWith((Invoke-Chat GreyBounds @($card)))) 'The treat pouch covers a message'}
    $mouthful=[Windows.Point]::new($pouch.Left+$pouch.Width/2,$pouch.Top+$pouch.Height/2)
    Check (Invoke-Chat GreyPress @($mouthful)) 'Pressing the pouch did not take a treat'
    Check ((Field greyHandSnack) -and (Snacks).Count -eq 1) 'No treat came out of the pouch'
    # Held overhead it makes him beg; at his nose he takes it from the hand.
    $over=[Windows.Point]::new((Field greyX)+47*$scale,(Field greyFeet)-45*$scale-50)
    $begged=$false
    for ($i=0;$i -lt 40 -and !$begged;$i++) {$null=Invoke-Chat GreyDrag @($over); Tick; $begged=(Act) -ceq 'beg'}
    Check $begged 'A treat overhead did not make Grey beg'
    for ($i=0;$i -lt 30 -and (Act) -cne 'eat';$i++) {$null=Invoke-Chat GreyDrag @((Invoke-Chat GreyHead)); Tick}
    Check ((Act) -ceq 'eat' -and !(Field greyHandSnack)) 'Grey did not take the treat from the hand'
    $null=Invoke-Chat GreyRelease @((Invoke-Chat GreyHead))
    for ($i=0;$i -lt 80 -and (Act) -ceq 'eat';$i++) {Tick}
    Check ((Snacks).Count -eq 0 -and (Field greyFull) -gt .9) 'The meal left the treat behind'

    # A treat dropped on the floor: he runs over and eats it.
    Seat
    $floor=Field greyFloor
    $null=Invoke-Chat GreyPress @($mouthful)
    $far=[Windows.Point]::new([Math]::Min($floor.Right-70,(Field greyX)+260),$floor.Y-80)
    $null=Invoke-Chat GreyDrag @($far)
    Check (Invoke-Chat GreyRelease @($far)) 'Dropping a treat was not handled'
    $ate=$false
    for ($i=0;$i -lt 500 -and !$ate;$i++) {Tick; $ate=(Act) -ceq 'eat'}
    Check $ate 'Grey ignored a treat on the floor'
    for ($i=0;$i -lt 80 -and (Act) -ceq 'eat';$i++) {Tick}
    Check ((Snacks).Count -eq 0) 'The floor treat was not eaten'

    # A treat dropped over a bubble lands on it; he fetches it from there too.
    Seat
    for ($i=0;$i -lt 20;$i++) {Tick}
    $shelf=@(Field greyLedges) | Where-Object {$_.Source -and $cards -contains $_.Source} | Sort-Object Y | Select-Object -Last 1
    $null=Invoke-Chat GreyPress @($mouthful)
    $above=[Windows.Point]::new(($shelf.Left+$shelf.Right)/2,$shelf.Y-40)
    $null=Invoke-Chat GreyDrag @($above)
    $null=Invoke-Chat GreyRelease @($above)
    $snack=(Snacks)[0]
    Check ([object]::ReferenceEquals($snack.Source,$shelf.Source)) 'A treat dropped over a bubble did not aim for it'
    for ($i=0;$i -lt 900 -and (Snacks).Count -gt 0;$i++) {Tick}
    Check ((Snacks).Count -eq 0) "Grey never got the treat on the bubble (act=$(Act))"

    # Full up, he leaves the next one alone.
    Seat
    Set-Field greyFull ([double]4.6)
    $null=Invoke-Chat GreyPress @($mouthful)
    $null=Invoke-Chat GreyDrag @($far)
    $null=Invoke-Chat GreyRelease @($far)
    for ($i=0;$i -lt 120;$i++) {Tick; Check ((Act) -cne 'eat') 'A full Grey kept eating'}
    Check ((Snacks).Count -eq 1) 'A full Grey still took the treat'
    # A long history above must not crowd the visible messages out of his ledges.
    for ($i=0;$i -lt 200;$i++) {
        $old=[Windows.Controls.Border]::new()
        $old.Width=220+($i*37 % 200); $old.Height=44+($i*13 % 40)
        $old.Margin=[Windows.Thickness]::new(0,8,0,8); $old.HorizontalAlignment=@('Left','Right')[$i % 2]
        $old.CornerRadius=[Windows.CornerRadius]::new(16); $old.Background=[Windows.Media.Brushes]::LightBlue
        $feed.Children.Insert(0,$old)
    }
    Pump; (Field threadScroll).ScrollToBottom(); Pump
    Invoke-Chat ScanGreyLedges; Tick
    Check (@(@(Field greyLedges) | Where-Object Source).Count -ge 2) 'A long history left Grey without ledges on the visible messages'

    # Exercise the rendered preview at two different Viewbox scales, on both sides.
    foreach ($kind in 'photo','GIF') {
        Seat
        $feed.Children.Clear()
        $pixels=[Windows.Media.Imaging.BitmapSource]::Create(320,240,96,96,[Windows.Media.PixelFormats]::Bgra32,$null,[byte[]]::new(320*240*4),320*4)
        $encoder=if ($kind -ceq 'photo') {[Windows.Media.Imaging.PngBitmapEncoder]::new()} else {[Windows.Media.Imaging.GifBitmapEncoder]::new()}
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($pixels))
        $stream=[IO.MemoryStream]::new()
        try {
            $encoder.Save($stream); $stream.Position=0
            $image=[Windows.Controls.Image]::new()
            $image.Source=[Windows.Media.Imaging.BitmapFrame]::Create($stream,[Windows.Media.Imaging.BitmapCreateOptions]::None,[Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        } finally {$stream.Dispose()}
        [Windows.Automation.AutomationProperties]::SetAutomationId($image,'InlineImagePreview')
        $fit=[Windows.Controls.Viewbox]::new()
        $fit.Width=if ($kind -ceq 'photo') {216} else {152}
        $fit.Child=$image
        $card=[Windows.Controls.Border]::new()
        $card.Margin=[Windows.Thickness]::new(0,90,0,0)
        $card.Padding=[Windows.Thickness]::new(28,18,28,18)
        $card.HorizontalAlignment='Center'
        $card.CornerRadius=[Windows.CornerRadius]::new(16)
        $card.Background=[Windows.Media.Brushes]::LightBlue
        $card.Child=$fit
        [void]$feed.Children.Add($card)
        Pump; Tick
        $box=Invoke-Chat GreyBounds @($image)
        Check ([Math]::Abs($box.Width-$fit.Width) -lt 1 -and [Math]::Abs($box.Height-$fit.Width*.75) -lt 1) "$kind preview uses incorrect rendered dimensions ($box)"
        Seat
        $side=if ($kind -ceq 'photo') {1} else {-1}
        $x=if ($side -gt 0) {$box.Left} else {$box.Right}
        $hand=[Windows.Point]::new($x,$box.Top+$box.Height*.63)
        $body=[Windows.Point]::new((Field greyX)+34*$scale,(Field greyFeet)-22*$scale)
        $null=Invoke-Chat GreyPress @($body)
        Check (Invoke-Chat GreyDrag @($hand)) "Could not drag Grey to the $kind"
        Tick
        $before=Field greyX
        Check (Invoke-Chat GreyRelease @($hand)) "Could not release Grey at the $kind"
        Check ((Act) -ceq 'cling' -and [object]::ReferenceEquals((Field greyWall),$image) -and (Field greyWallSide) -eq $side) "Grey missed the $kind edge"
        Check ([Math]::Abs((Field greyX)-$before) -lt 1) "Grey snapped off the hand at the $kind"
        Tick .05
        Check ((Field greySprite).Action -ceq 'grip') "Grey skipped the $kind grip transition"
        for ($i=0;$i -lt 3;$i++) {Tick .05}
        $pawX=if ($side -gt 0) {46*$scale} else {22*$scale}
        Check ([Math]::Abs((Field greyX)+$pawX-$x) -lt 1) "Grey's paws missed the $kind preview"
        for ($i=0;$i -lt 20 -and (Field greyMove).Kind -cne 'climb';$i++) {Tick .04}
        Check ((Field greyMove).Kind -ceq 'climb') "Grey did not climb the $kind"
        $fit.RenderTransform=[Windows.Media.TranslateTransform]::new(8,10)
        Pump; Tick .02
        $moved=Invoke-Chat GreyBounds @($image)
        $edge=if ($side -gt 0) {$moved.Left} else {$moved.Right}
        Check ([Math]::Abs($edge-$x-8) -lt 1 -and [Math]::Abs((Field greyX)+$pawX-$edge) -lt 1) "Grey lost the $kind edge after the picture moved (paw $((Field greyX)+$pawX), edge $x to $edge, move $((Field greyMove).Kind))"
        for ($i=0;$i -lt 150 -and (Field greyMove).Kind -cne 'pullup';$i++) {Tick .02}
        Check ((Field greySprite).Action -ceq 'pullup') "Grey skipped the $kind pull-up"
        if ($kind -ceq 'GIF') {
            $image.Source=$null
            Tick .02
            Check ((Field greyMove).Kind -ceq 'fall' -or ((Path).Count -gt 0 -and (Path).Peek().Kind -ceq 'fall')) 'Grey kept climbing after the GIF pixels were unloaded'
        } else {
            for ($i=0;$i -lt 20 -and (Moving);$i++) {Tick .02}
            $box=Invoke-Chat GreyBounds @($image)
            Check ([object]::ReferenceEquals((Field greyOn).Source,$image) -and [Math]::Abs((Field greyFeet)-$box.Top-1) -lt 1) 'Grey missed the photo rim on landing'
        }
    }
    'PASS Grey grips scaled PNG and GIF preview edges, follows reflow, pulls onto the picture, and lets go when pixels unload.'
    'PASS Grey roams bubble ledges within bounds, covers every activity, swats, purrs, wakes, reacts to messages, falls when a bubble goes, rolls, peeks, pounces, can be carried and takes treats from the pouch.'
} finally {
    if ($window) {Set-Field composerExit $true; $window.Close()}
    [IO.Directory]::Delete($app.Root,$true)
}
