#requires -Version 5.1
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$fx=[Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
$refs='System','System.Core','System.Drawing','System.Windows.Forms','System.Web.Extensions','System.Xaml','System.Xml','System.IO.Compression','System.Security' |
    ForEach-Object { "/reference:$fx$_.dll" }
$refs+='WindowsBase','PresentationCore','PresentationFramework' | ForEach-Object { "/reference:${fx}WPF\$_.dll" }
$refs+="/reference:$([Management.Automation.PSObject].Assembly.Location)"
$files=(Get-ChildItem "$PSScriptRoot/wpf/*.cs").FullName
$dll=Join-Path $env:TEMP ("LinkPreview-"+[guid]::NewGuid()+".dll")
$sound=[IO.Path]::ChangeExtension($dll,'cs')
try {
    . "$PSScriptRoot/agent_chat_audio.ps1"
    [IO.File]::WriteAllText($sound,(Get-AgentBoardSoundsSource))
    $files+=$sound
    & "${fx}csc.exe" /nologo /langversion:5 /target:library /codepage:65001 "/out:$dll" @refs @files
    if ($LASTEXITCODE) { throw 'C# compile failed' }
    $type=[Reflection.Assembly]::Load([IO.File]::ReadAllBytes($dll)).GetType('OfficeChat.ChatApp',$true)
} finally { [IO.File]::Delete($sound); if (Test-Path -LiteralPath $dll) { Remove-Item -LiteralPath $dll } }
$app=[Activator]::CreateInstance($type,$true)
function Invoke-LinkMethod($name,$value) {
    $method=$type.GetMethod($name,[Reflection.BindingFlags]'NonPublic,Instance,Static')
    $method.Invoke($app,@($value))
}
function Check($ok,$message) { if (!$ok) { throw $message } }
foreach ($bad in 'plain','javascript:alert(1)','https://user@host.com','https://localhost','https://x.local',
    'https://127.1','https://[::1]','https://host.com/%0aX','https://host.com\@other.com',('https://host.com/'+'a'*2100)) {
    Check ($null -eq (Invoke-LinkMethod LinkCard $bad)) "Accepted $bad"
}
foreach ($ip in '0.0.0.0','10.0.0.1','100.64.0.1','127.0.0.1','169.254.169.254','172.31.0.1','192.168.0.1',
    '192.0.2.1','198.18.1.1','203.0.113.1','224.0.0.1','240.0.0.1','::ffff:127.0.0.1','::1') {
    Check (!(Invoke-LinkMethod PreviewPublic ([ipaddress]$ip))) "Allowed $ip"
}
Check (Invoke-LinkMethod PreviewPublic ([ipaddress]'8.8.8.8')) 'Public IPv4 rejected'
$meta=Invoke-LinkMethod PreviewMetadata '<title> One &amp; Two </title><meta content="A &lt;b&gt;" name="description">'
Check ($meta[0] -ceq 'One & Two' -and $meta[1] -ceq 'A <b>') 'Metadata'
function Read-Fixture($status,$mime) {
    $wire="HTTP/1.0 $status`r`nContent-Type: $mime`r`n`r`n<title>Fixture</title></head>"
    $stream=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($wire))
    try {
        $method=$type.GetMethod('PreviewResponse',[Reflection.BindingFlags]'NonPublic,Static')
        $method.Invoke($null,@($stream,[Threading.CancellationToken]::None))
    } finally { $stream.Dispose() }
}
Check ((Read-Fixture '200 OK' 'text/html; charset=utf-8')[0] -eq 'Fixture') 'HTML response'
Check ($null -eq (Read-Fixture '302 Found' 'text/html')) 'Redirect'
Check ($null -eq (Read-Fixture '200 OK' 'image/png')) 'Non-HTML response'
$card=Invoke-LinkMethod LinkCard 'See (https://Example.com/read-me?q=1). http://other.com'
$card.Measure([Windows.Size]::new(220,500))
$buttons=$card.Child.Children
Check ($buttons.Count -eq 2 -and $buttons[0].ToolTip -ceq 'https://example.com/read-me?q=1') 'First URL'
Check ($buttons[0].Content.Children[1].Text -ceq 'read me' -and $card.DesiredSize.Width -le 220) 'Card layout'
foreach ($url in 'http://example.com','https://example.com:8443') {
    Check ((Invoke-LinkMethod LinkCard $url).Child.Children.Count -eq 1) 'Unexpected fetch action'
}
'PASS offline WPF link preview'
