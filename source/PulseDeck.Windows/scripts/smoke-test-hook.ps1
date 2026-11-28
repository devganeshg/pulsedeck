#Requires -Version 5.1
<#
.SYNOPSIS
  Runs the published hook exactly as Claude Code does on Windows (PowerShell call operator, JSON on stdin)
  against an isolated state directory, then checks the recorded session. Never touches real user state.
#>
param([Parameter(Mandatory)][string]$PublishDirectory)
$ErrorActionPreference = 'Stop'
$hook = Join-Path ([System.IO.Path]::GetFullPath($PublishDirectory)) 'pulsedeck-hook.exe'
if (-not (Test-Path -LiteralPath $hook)) { throw "Missing $hook" }

$state = Join-Path ([System.IO.Path]::GetTempPath()) ("pulsedeck-smoke-" + [guid]::NewGuid().ToString('N'))
try {
    $payload = '{"session_id":"smoke-1","cwd":"C:\\work\\demo","hook_event_name":"Stop"}'
    $quoted = $hook.Replace("'", "''")
    $command = "& '$quoted' --pulsedeck-owned=v1 --state-directory '$state'"
    $output = $payload | powershell.exe -NoProfile -NonInteractive -Command $command
    if ($LASTEXITCODE -ne 0) { throw "Hook exited with $LASTEXITCODE" }
    if ($output) { throw "Hook must print nothing, got: $output" }

    $sessions = Get-Content -Raw -LiteralPath (Join-Path $state 'sessions.json') | ConvertFrom-Json
    $record = @($sessions.records)
    if ($record.Count -ne 1 -or $record[0].sessionId -ne 'smoke-1' -or $record[0].state -ne 'WaitingForReply') {
        throw "Unexpected session state: $($sessions | ConvertTo-Json -Depth 5)"
    }

    'not json' | powershell.exe -NoProfile -NonInteractive -Command $command
    if ($LASTEXITCODE -ne 0) { throw "Hook must exit 0 for malformed input, got $LASTEXITCODE" }

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $payload | & $hook --pulsedeck-owned=v1 --state-directory $state
    "Hook smoke test passed (direct run {0} ms)." -f $timer.ElapsedMilliseconds
}
finally {
    Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
}
