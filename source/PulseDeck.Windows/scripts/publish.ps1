#Requires -Version 7
<#
.SYNOPSIS
  Builds a portable PulseDeck for Windows folder: PulseDeck.exe (self-contained WPF app) and
  pulsedeck-hook.exe (native AOT hook helper). Refuses to overwrite an existing output folder.
#>
param(
    [string]$Output = (Join-Path $PSScriptRoot '..\artifacts\PulseDeck-win-x64'),
    [ValidateSet('win-x64', 'win-arm64')][string]$Runtime = 'win-x64'
)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..')
$Output = [System.IO.Path]::GetFullPath($Output)
if (Test-Path -LiteralPath $Output) { throw "Refusing to overwrite existing output: $Output" }

function Invoke-Checked([string[]]$Arguments) {
    & dotnet @Arguments
    if ($LASTEXITCODE -ne 0) { throw "dotnet $($Arguments -join ' ') failed with exit code $LASTEXITCODE" }
}

Invoke-Checked @('test', "$root\tests\PulseDeck.Core.Tests\PulseDeck.Core.Tests.csproj", '-c', 'Release')
Invoke-Checked @('test', "$root\tests\PulseDeck.App.Tests\PulseDeck.App.Tests.csproj", '-c', 'Release')

Invoke-Checked @('publish', "$root\src\PulseDeck.App\PulseDeck.App.csproj", '-c', 'Release', '-r', $Runtime,
    '--self-contained', 'true', '-p:PublishSingleFile=true', '-p:IncludeNativeLibrariesForSelfExtract=true',
    '-p:EnableCompressionInSingleFile=true', '-o', $Output)

# Native AOT: small, fast-starting helper because Claude Code runs it on every hook event.
Invoke-Checked @('publish', "$root\src\PulseDeck.Hook\PulseDeck.Hook.csproj", '-c', 'Release', '-r', $Runtime, '-o', $Output)

Get-ChildItem -LiteralPath $Output -Filter *.pdb | Remove-Item
foreach ($required in 'PulseDeck.exe', 'pulsedeck-hook.exe') {
    if (-not (Test-Path -LiteralPath (Join-Path $Output $required))) { throw "Missing $required in $Output" }
}

Get-ChildItem -LiteralPath $Output -File | ForEach-Object {
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash.ToLowerInvariant()
    '{0}  {1}  ({2:N1} MB)' -f $hash, $_.Name, ($_.Length / 1MB)
}
"Published PulseDeck for Windows ($Runtime): $Output"
