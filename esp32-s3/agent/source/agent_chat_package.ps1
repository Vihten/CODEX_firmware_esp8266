function Get-AgentChatIpcInstallBytes([string]$SourceDirectory) {
    $ipcPath = Join-Path $SourceDirectory 'agent_chat_ipc.ps1'
    Assert-AgentPlainPath $ipcPath
    $encoding = [Text.UTF8Encoding]::new($true, $true)
    $source = [IO.File]::ReadAllText($ipcPath, $encoding)
    $lines = [regex]::Split($source, '\r?\n')
    if ($lines -ccontains '# Release-embedded agent_chat_peer.ps1' -and
        $lines -ccontains '# Release-embedded agent_chat_audio.ps1') {
        return ,([IO.File]::ReadAllBytes($ipcPath))
    }
    foreach ($name in 'agent_chat_peer.ps1','agent_chat_audio.ps1') {
        $include = ". (Join-Path `$PSScriptRoot '$name')"
        $position = [Array]::IndexOf($lines, $include)
        if ($position -lt 0 -or $position -ne [Array]::LastIndexOf($lines,$include)) { throw "Expected one include for $name" }
        $path = Join-Path $SourceDirectory $name
        Assert-AgentPlainPath $path
        $module = [IO.File]::ReadAllText($path, $encoding)
        if ([string]::IsNullOrWhiteSpace($module)) { throw "Empty source: $name" }
        $lines[$position] = "# Release-embedded $name`n$module"
    }
    $combined = $lines -join "`n"
    $tokens = $null
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseInput($combined, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw "Invalid embedded IPC source: $($errors[0].Message)" }
    return ,([byte[]]($encoding.GetPreamble() + $encoding.GetBytes($combined)))
}
