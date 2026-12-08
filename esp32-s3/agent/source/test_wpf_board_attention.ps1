#requires -Version 5.1
param([string]$TestExe)
$ErrorActionPreference='Stop'
if (!$TestExe) {
    $stage=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('attention-test-'+[guid]::NewGuid()))).FullName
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
try {
    Invoke-Composer BuildComposer
    # Keep the reflection harness local to the sender controls.
    $type.GetField('threadLoading',$flags).SetValue($app,$true)
    $window=Field composerWindow
    $type.GetField('composerLoaded',$flags).SetValue($app,$true)
    $peer=@{id='00000001';fingerprint=('AB'*32);name='Нестор';enabled=$true}
    $self=@{id='00000002';fingerprint=('CD'*32);name='Влад';enabled=$true}
    $offline=@{id='00000003';fingerprint=('EF'*32);name='Саша';enabled=$false}
    $board=@{id='board';name='Табло';enabled=$true}
    $roster=@{ready=$true;self_id=$self.id;seats=@($peer,$self,$offline,$board)}
    function Publish {Invoke-Composer ApplyComposerRoster @((Data $roster))}
    Publish
    Invoke-Composer SelectConversation @('board')
    $button=Field composerAttention
    Check ($button.Visibility -eq 'Visible' -and $button.IsEnabled) 'Board picker unavailable'
    Click $button
    $menu=Field attentionMenu
    Check ($menu.Items.Count -eq 1 -and $menu.Items[0].Header -ceq $peer.name) 'Incorrect eligible peers'
    $item=$menu.Items[0]
    Check ($item.IsCheckable -and !$item.IsChecked) 'Expected unchecked peer'
    $item.IsChecked=$true
    $item.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
    $menu.IsOpen=$false
    $draft=Snapshot
    Check ($draft.attention_recipients.Count -eq 1 -and $draft.attention_recipients[0].fingerprint -ceq $peer.fingerprint -and $draft.attention_recipients[0].id -ceq $peer.id) 'Missing pinned recipient'
    Check ($draft.recipients.Count -eq 1 -and $draft.recipients[0].id -eq 'board' -and $button.Content -match '1') 'Attention changed delivery targets or count'
    Invoke-Composer SelectConversation @($peer.id)
    Check ($button.Visibility -eq 'Collapsed' -and !(Snapshot).attention_recipients) 'Selection leaked to direct draft'
    Invoke-Composer SelectConversation @('board')
    Check ((Snapshot).attention_recipients[0].id -ceq $peer.id -and (Field composerText).IsEnabled) 'Parked board selection lost'
    (Field composerText).Text='Board test'
    Check ((Field composerSend).IsEnabled) 'Restored valid draft cannot send'
    $peer.fingerprint='FE'*32
    Publish
    Check (!(Field composerSend).IsEnabled -and (Snapshot).attention_recipients[0].fingerprint -ceq ('AB'*32)) 'Changed pin accepted'
    Click $button
    $menu=Field attentionMenu
    $menu.Items[$menu.Items.Count-1].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
    $menu.IsOpen=$false
    Check (!(Snapshot).attention_recipients -and (Field composerSend).IsEnabled) 'Cannot remove stale selection'
    Invoke-Composer ApplyComposerDraft @((Data $draft))
    Invoke-Composer UpdateComposerControls
    (Field composerBoard).IsChecked=$false
    (Field composerBoard).IsChecked=$true
    Check (!(Snapshot).attention_recipients) 'Board toggle retained attention'
    Invoke-Composer ApplyComposerDraft @((Data $draft))
    Invoke-Composer ResetComposerDraft
    Check (!(Snapshot).attention_recipients) 'Reset retained attention'
    'PASS board picker eligibility, count, snapshot, parked restore, pin rotation, board toggle and reset'
} finally {
    if ($window) {$type.GetField('composerExit',$flags).SetValue($app,$true);$window.Close()}
    [IO.Directory]::Delete($app.Root,$true)
}
