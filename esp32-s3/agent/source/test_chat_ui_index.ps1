#requires -Version 5.1
param([Parameter(Mandatory)][string]$PackageDirectory)
$ErrorActionPreference='Stop'
$d=[IO.Path]::GetFullPath($PackageDirectory)
. "$d/agent_chat_ipc.ps1"
$ui=Get-OfficeChatScript $d
if ($ui -isnot [scriptblock]) {throw "Missing packed UI index"}
if ($ui.Ast.Extent.Text.Length -gt 1MB){throw 'oversize'}
. $ui -MailboxRoot (Join-Path $env:TEMP "lf-check-$([guid]::NewGuid())")
if ((Get-Command Get-TrustRoster).ScriptBlock.File -ne (Join-Path $d "agent_chat_ui.ps1")){throw 'file'}
if ($ui.Ast.Extent.Text -notmatch 'LFUI1:(\d+):(\d+):([0-9A-F]{64})'){throw 'payload missing'}
$hash=$Matches[3]
$bytes=Read-OfficeChatExecutable $Matches[1] $Matches[2]
if([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-','') -cne $hash){throw 'hash'}
"PASS $($bytes.Length)"
