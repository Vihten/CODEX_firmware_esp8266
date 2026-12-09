#requires -Version 5.1
$ErrorActionPreference='Stop'
$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'codex_lan_agent.ps1'),[ref]$null,[ref]$errors)
if ($errors) {throw $errors[0]}
foreach ($name in 'Initialize-Session','Read-NewSessionContent') {
    $fn=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}
$offsets=@{}; $remainders=@{}; $sessionActive=@{}; $sessionLastWrite=@{}
$observedRecords=[Collections.Generic.List[string]]::new()
function Apply-SessionLine($path,$line,$live) { $observedRecords.Add("${live}:$line") }
$path=[IO.Path]::GetTempFileName()
try {
    # The logical offset exceeds Int32.MaxValue even after subtracting the 4 MiB tail.
    & fsutil.exe sparse setflag $path | Out-Null
    if ($LASTEXITCODE) { throw 'Fixture requires a volume supporting sparse files' }
    $stream=[IO.File]::OpenWrite($path)
    try {
        $stream.Position=2GB+8MB
        $tail=[Text.Encoding]::UTF8.GetBytes("`nlast-record`n")
        $stream.Write($tail,0,$tail.Length)
    } finally {$stream.Dispose()}
    Read-NewSessionContent (Get-Item -LiteralPath $path)
    if ($observedRecords.Count -ne 1 -or $observedRecords[0] -cne 'False:last-record' -or $offsets[$path] -ne (Get-Item -LiteralPath $path).Length) {
        throw 'Large session tail or initial offset incorrect'
    }
    [IO.File]::AppendAllText($path,"next-record`n")
    Read-NewSessionContent (Get-Item -LiteralPath $path)
    if ($observedRecords.Count -ne 2 -or $observedRecords[1] -cne 'True:next-record') {throw 'Incremental read lost or duplicated a record'}
    'PASS large Codex session initialization and subsequent append'
} finally {[IO.File]::Delete($path)}
