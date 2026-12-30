#requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory,[switch]$CompactWallpaper)
$ErrorActionPreference = 'Stop'
$source = Split-Path $PSScriptRoot -Parent
. (Join-Path $source 'agent_update.ps1')
$out = [IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if ($out -ieq [IO.Path]::GetFullPath($source).TrimEnd('\')) { throw 'Choose a staging directory outside the runtime source directory' }
Assert-AgentPlainPath $out
[void][IO.Directory]::CreateDirectory($out)
$temp = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('office-chat-build-' + [guid]::NewGuid()))).FullName
try {
    $fx = [Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
    $csc = Join-Path $fx 'csc.exe'
    if (-not [IO.File]::Exists($csc)) { $fx = Join-Path $env:SystemRoot 'Microsoft.NET/Framework64/v4.0.30319'; $csc = Join-Path $fx 'csc.exe' }
    $exe = Join-Path $temp 'OfficeChat.exe'
    $ico = Join-Path $temp 'office-chat.ico'
    [IO.File]::WriteAllBytes($ico,(Get-AgentChatIconBytes))
    $refs = @('System','System.Core','System.Drawing','System.Windows.Forms','System.Web.Extensions','System.Xaml','System.Xml','System.IO.Compression','System.Security') |
        ForEach-Object { "/reference:$fx/$_" + '.dll' }
    $refs += @('WindowsBase','PresentationCore','PresentationFramework','UIAutomationClient','UIAutomationTypes') | ForEach-Object { "/reference:$fx/WPF/$_" + '.dll' }
    $psDll = Join-Path $env:SystemRoot 'Microsoft.NET/assembly/GAC_MSIL/System.Management.Automation/v4.0_3.0.0.0__31bf3856ad364e35/System.Management.Automation.dll'
    $refs += "/reference:$psDll"
    $files = @('Program.cs','MaterialIcons.cs','Motion.cs','AeroTheme.cs','AeroCaption.cs','Common.cs','Composer.cs','BoardSettings.cs','BoardSoundPads.cs','Typing.cs','EmojiPicker.cs','Journal.cs','InlineImages.cs','Conversation.cs','Pins.cs','LinkPreview.cs','PreviewHttp.cs','AiStatistics.cs','TaskbarLimits.cs','TransferIndicator.cs','OfficeMap.cs','GreyCompanionSprite.cs','GreyCompanion.cs','Avatars.cs','Reactions.cs','GifLibrary.cs','Replies.cs','ColorEmojiInput.cs','ClipboardAttachments.cs','ClipboardPreview.cs','Urgent.cs','Effects.cs','UploadAnim.cs','LiquidDrop.cs') | ForEach-Object { (Get-Item -LiteralPath (Join-Path $PSScriptRoot $_)).FullName }
    $files += (Join-Path $PSScriptRoot 'CommonsGifs.cs')
    $files += (Join-Path $PSScriptRoot 'DeskDrop.cs')
    $files += (Join-Path $PSScriptRoot 'EdgeDrop.cs')
    $files += (Join-Path $PSScriptRoot 'AirDropLayout.cs')
    $files += (Join-Path $PSScriptRoot 'AirDropWave.cs')
    $files += (Join-Path $PSScriptRoot 'AirDropWall.cs')
    $files += (Join-Path $PSScriptRoot 'AirDropLens.cs')
    $files += (Join-Path $PSScriptRoot 'AirDropBackdrop.cs')
    $files += (Join-Path $PSScriptRoot 'EdgeMotion.cs')
    $files += (Join-Path $PSScriptRoot 'EdgeReceipt.cs')
    $files += (Join-Path $PSScriptRoot 'ReceiptIcon.cs')
    $files += (Join-Path $PSScriptRoot 'EdgePrompt.cs')
    $files += (Join-Path $PSScriptRoot 'AirDropSettings.cs')
    $files += (Join-Path $PSScriptRoot 'AirDropShell.cs')
    . (Join-Path $source 'agent_chat_audio.ps1')
    $soundSource = Join-Path $temp 'BoardSounds.cs'
    [IO.File]::WriteAllText($soundSource,(Get-AgentBoardSoundsSource))
    $files += $soundSource
    $bridge = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'Bridge.ps1'))
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Bridge.ps1'),[ref]$null,[ref]$errors)
    if (-not $bridge.Length -or $errors.Count) { throw "Invalid WPF bridge: $errors" }
    $wallpaper = if ($CompactWallpaper) { 'neo-aero.jpg' } else { 'neo-aero-hd.png' }
    $wallpaperPath = Join-Path $PSScriptRoot $wallpaper
    if (-not [IO.File]::Exists($wallpaperPath)) { throw "Wallpaper asset not found: $wallpaper" }
    $emojiCatalog = Join-Path $PSScriptRoot 'emoji-catalog.tsv.gz'
    if (-not [IO.File]::Exists($emojiCatalog)) { throw 'Emoji catalog asset not found' }
    $resources = @("/resource:$wallpaperPath,OfficeChat.NeoAero","/resource:$emojiCatalog,OfficeChat.EmojiCatalog")
    $gifLibrary = Join-Path $PSScriptRoot 'gif-library.zip'
    $resources += "/resource:$gifLibrary,OfficeChat.GifLibrary"
    if (-not $CompactWallpaper) {
        $emojiArt = Join-Path $PSScriptRoot 'twemoji-picker.zip'
        if (-not [IO.File]::Exists($emojiArt)) { throw 'Twemoji picker asset not found' }
        $resources += "/resource:$emojiArt,OfficeChat.EmojiArt"
    }
    & $csc /nologo /langversion:5 /target:winexe /platform:anycpu /optimize+ /codepage:65001 "/out:$exe" "/win32icon:$ico" @resources @refs @files
    if ($LASTEXITCODE -ne 0) { throw "WPF compilation failed ($LASTEXITCODE)" }
    $wrapper = [IO.File]::ReadAllText((Join-Path $source 'agent_chat_ui.ps1'))
    # Keep the legacy single-file installer, but index the large literal so
    # long-lived runspaces can parse only the script around it.
    $start = $wrapper.IndexOf('@@OFFICE_CHAT_EXE@@',[StringComparison]::Ordinal)
    $prefix = [Text.Encoding]::UTF8.GetByteCount($wrapper.Substring(0,$start))
    $size = (Get-Item -LiteralPath $exe).Length
    $encodedLength = 4 * [math]::Ceiling($size / 3)
    $digest = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
    $wrapper = "# LFUI1 $prefix $encodedLength $digest`n" + $wrapper
    foreach ($entry in @{OFFICE_CHAT_EXE=[IO.File]::ReadAllBytes($exe);OFFICE_CHAT_BRIDGE=$bridge}.GetEnumerator()) {
        $marker = '@@' + $entry.Key + '@@'
        if ([regex]::Matches($wrapper,[regex]::Escape($marker)).Count -ne 1) { throw "Expected one $marker in UI wrapper" }
        $wrapper = $wrapper.Replace($marker,[Convert]::ToBase64String($entry.Value))
    }
    [void][Management.Automation.Language.Parser]::ParseInput($wrapper,[ref]$null,[ref]$errors)
    if ($errors.Count) { throw "Invalid packed UI: $errors" }
    $utf8 = [Text.UTF8Encoding]::new($true)
    Write-AgentDurable (Join-Path $out 'agent_chat_ui.ps1') ([byte[]]($utf8.GetPreamble() + $utf8.GetBytes($wrapper)))
} finally {
    foreach ($name in 'office-chat.ico','OfficeChat.exe','OfficeChat.pdb','BoardSounds.cs') { [IO.File]::Delete((Join-Path $temp $name)) }
    [IO.Directory]::Delete($temp)
}
