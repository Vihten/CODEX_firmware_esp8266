#requires -Version 5.1
param([string]$TestExe)
$ErrorActionPreference='Stop'
if (!$TestExe) {
    $stage=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('avatar-test-'+[guid]::NewGuid()))).FullName
    try {
        & (Join-Path $PSScriptRoot 'wpf/build.ps1') -OutputDirectory $stage
        $wrapper=[IO.File]::ReadAllText((Join-Path $stage 'agent_chat_ui.ps1'))
        $encoded=[regex]::Match($wrapper, '\$packedExe = ''([A-Za-z0-9+/=]+)''').Groups[1].Value
        if (!$encoded) {throw 'Missing packed WPF executable'}
        $exe=Join-Path $stage 'OfficeChat.exe'
        [IO.File]::WriteAllBytes($exe,[Convert]::FromBase64String($encoded))
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -TestExe $exe
        if ($LASTEXITCODE) {throw "Composer test failed ($LASTEXITCODE)"}
    } finally {
        [IO.Directory]::Delete($stage,$true)
    }
    return
}

Add-Type -AssemblyName PresentationFramework,System.Web.Extensions
$type=[Reflection.Assembly]::LoadFrom($TestExe).GetType('OfficeChat.ChatApp',$true)
$app=[Activator]::CreateInstance($type)
$app.Root=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('avatar-input-'+[guid]::NewGuid()))).FullName
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
function Field($name) {$type.GetField($name,$flags).GetValue($app)}
function Invoke-Composer($name,[object[]]$parameters=@()) {
    $type.GetMethod($name,$flags).Invoke($app,$parameters)
}
function Check($condition,$reason) {if (!$condition) {throw $reason}}
function Pump([scriptblock]$until) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{},'Background')
        if (& $until) {return}
        Start-Sleep -Milliseconds 10
    } while ($timer.Elapsed.TotalSeconds -lt 8)
    throw 'WPF dispatcher timed out'
}
$serializer=[Web.Script.Serialization.JavaScriptSerializer]::new()
function BridgeData($value) {$serializer.DeserializeObject(($value | ConvertTo-Json -Depth 8 -Compress))}
try {
    Invoke-Composer BuildComposer
    $window=Field composerWindow
    $peer=@{id='00000002';name='Нестор';status='У мережі';fingerprint=('AB'*32);enabled=$true;ai_working=$true}
    $self=@{id='00000ABC';name='Влад';status='Ви';enabled=$false}
    $idle=@{id='00000003';name='Олег';status='У мережі';fingerprint=('CD'*32);enabled=$true}
    $roster=@{ready=$true;self_id=$self.id;self_ai_working=$true;seats=@($peer,$idle,$self);map_seats=@($peer,$idle,$self)}
    function SelectHeader($id) {
        $type.GetProperty('ConversationId').GetSetMethod($true).Invoke($app,@($id))
        Invoke-Composer UpdateComposerControls
    }
    function Publish($milliseconds) {
        $roster.activity_expires_ms=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()+$milliseconds
        Invoke-Composer ApplyComposerRoster @((BridgeData $roster))
    }
    function CheckAvatars($remote,$local) {
        foreach ($view in $seat.Avatar,$desk.Avatar,(Field headerFigure)) {
            Check ($view.Figure.Child.Tag.On -eq $remote) 'Incorrect remote avatar posture'
        }
        foreach ($view in (Field selfViews)) {
            Check ($view.Figure.Child.Tag.On -eq $local -and $view.Halo.Working -eq $local) 'Incorrect self avatar telemetry'
        }
    }
    Publish 30000
    $type.GetProperty('ConversationId').GetSetMethod($true).Invoke($app,@($peer.id))
    Invoke-Composer UpdateComposerControls
    $seat=(Field composerSeats) | Where-Object Id -ceq $peer.id
    $desk=(Field mapDesks) | Where-Object Name -ceq $peer.name
    CheckAvatars $true $true
    $idleSeat=(Field composerSeats) | Where-Object Id -ceq $idle.id
    $idleDesk=(Field mapDesks) | Where-Object Name -ceq $idle.name
    $header=Field headerStatus
    function CheckInline($peerText,$headerText) {
        foreach ($control in $seat.Caption,$desk.Detail) {
            Check ($control.Text -ceq $peerText -and $control.Visibility -eq 'Visible') "Sender status should be '$peerText'"
        }
        foreach ($control in $idleSeat.Caption,$idleDesk.Detail) {
            Check ($control.Text -ceq $idle.status -and $control.Visibility -eq 'Visible') 'Typing leaked to idle peer'
        }
        Check ($header.Text -ceq $headerText -and $header.Visibility -eq 'Visible') "Selected header should be '$headerText'"
    }
    CheckInline $peer.status $peer.status  # AI activity alone leaves presence labels intact.
    $peer.typing_expires_ms=[DateTimeOffset]::UtcNow.AddSeconds(2).ToUnixTimeMilliseconds()
    Publish 30000
    CheckInline 'Друкує' 'Друкує'
    SelectHeader $idle.id
    CheckInline 'Друкує' $idle.status
    SelectHeader $peer.id
    CheckInline 'Друкує' 'Друкує'

    # Only pump WPF. The unchanged snapshot must age out without another roster read.
    Pump { $seat.Caption.Text -ceq $peer.status -and $desk.Detail.Text -ceq $peer.status -and $header.Text -ceq $peer.status }
    Check ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $peer.typing_expires_ms) 'Typing expired before its deadline'
    CheckInline $peer.status $peer.status
    CheckAvatars $true $true
    $peer.Remove('typing_expires_ms')
    $type.GetProperty('ConversationId').GetSetMethod($true).Invoke($app,@('all'))
    Invoke-Composer UpdateComposerControls
    Check (!(Field headerFigure).Figure.Child.Tag.On) 'Previous peer animated behind group header'
    $type.GetProperty('ConversationId').GetSetMethod($true).Invoke($app,@($peer.id))
    Publish 700
    # Exercise the dispatcher timer without polling or writing a new snapshot.
    Pump { !$seat.Avatar.Figure.Child.Tag.On }
    CheckAvatars $false $false
    $type.GetField('aiLastWriteTicks',$flags).SetValue($app,[datetime]::UtcNow.Ticks)
    $roster.self_ai_working=$false
    $peer.status='Не на роботі'
    Publish 30000
    CheckAvatars $false $false
    $roster.Remove('self_ai_working')
    Publish 30000
    CheckAvatars $false $true
    'PASS inline peer typing, idle peer isolation, selected header, dispatcher expiry, avatar telemetry and legacy fallback'
} finally {
    if ($window) {$type.GetField('composerExit',$flags).SetValue($app,$true);$window.Close()}
    [IO.Directory]::Delete($app.Root,$true)
}
