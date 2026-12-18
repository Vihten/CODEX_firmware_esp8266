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
$meta=Invoke-LinkMethod PreviewMetadata '<title>HTML</title><meta name="description" content="fallback"><meta property="og:title" content="Headline"><meta name="twitter:description" content="Intro"><meta property="og:image" content="/cover.png?a=1&amp;b=2">'
Check ($meta[0] -eq 'Headline' -and $meta[1] -eq 'Intro' -and $meta[2] -eq '/cover.png?a=1&b=2') 'OG metadata'
$imageMethod=$type.GetMethod('PreviewImageUri',[Reflection.BindingFlags]'NonPublic,Static')
Check ($imageMethod.Invoke($null,@([uri]'https://example.com/items/',$meta[2])).AbsoluteUri -eq 'https://example.com/cover.png?a=1&b=2') 'Relative image'
foreach($bad in 'file:///a','http://example.com/test','//localhost/test','https://10.1.1.1/p.png','https://user@host.com/a') {
    Check ($null -eq $imageMethod.Invoke($null,@([uri]'https://example.com/',$bad))) 'Unsafe image URL'
}
function Read-Fixture($wire,$image=$false) {
    $stream=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($wire))
    try {
        $method=$type.GetMethod('ReadPreviewResponse',[Reflection.BindingFlags]'NonPublic,Static')
        $bytes=$method.Invoke($null,@($stream,$image,[Threading.CancellationToken]::None,$null))
        if($bytes){ [Text.Encoding]::UTF8.GetString($bytes) }
    } finally { $stream.Dispose() }
}
$ok="HTTP/1.1 200 OK`r`nContent-Type: text/html; charset=utf-8`r`n"
Check ((Read-Fixture "$ok`r`n<title>Fixture</title></head>") -eq '<title>Fixture</title></head>') 'HTML'
Check ((Read-Fixture "${ok}Transfer-Encoding: chunked`r`n`r`n4`r`nTest`r`n0`r`n`r`n") -eq 'Test') 'Chunked'
Check ($null -eq (Read-Fixture "HTTP/1.1 200 OK`r`nContent-Type: image/png`r`nContent-Length: 3000000`r`n`r`nData" $true)) 'Image limit'
Check ($null -eq (Read-Fixture "$ok`r`nData" $true)) 'HTML as image'
$card=Invoke-LinkMethod LinkCard 'See (https://Example.com/read-me?q=1). http://other.com'
$card.Measure([Windows.Size]::new(220,500))
Check ($card.Child.ToolTip -ceq 'https://example.com/read-me?q=1') 'First URL'
Check ($card.Child.Content.Children[1].Children[1].Text -ceq 'read me' -and $card.DesiredSize.Width -le 220) 'Card layout'
Check ($card.Child -is [Windows.Controls.Button] -and $card.Child.Content.Children.Count -eq 2) 'Single open action'
'PASS offline WPF automatic link preview'
