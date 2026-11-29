#Requires -Version 7
<#
.SYNOPSIS
  CI-only: seeds demo sessions, launches the published PulseDeck.exe, and captures the overlay card,
  the compact capsule, and the Settings window (with an install preview, which writes nothing).
  Overwrites the current user's PulseDeck state and preferences, so never run it on a personal machine.
#>
param(
    [Parameter(Mandatory)][string]$PublishDirectory,
    [Parameter(Mandatory)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
if ($env:CI -ne 'true') { throw 'Refusing to run outside CI: this script overwrites PulseDeck state and preferences.' }

$app = Join-Path ([IO.Path]::GetFullPath($PublishDirectory)) 'PulseDeck.exe'
$out = [IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Force -Path $out | Out-Null
Add-Type -AssemblyName System.Drawing, System.Windows.Forms, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Win {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
}
'@
[Win]::SetProcessDPIAware() | Out-Null

# Demo sessions with generic project names.
$state = Join-Path $env:LOCALAPPDATA 'PulseDeck'
$prefs = Join-Path $env:APPDATA 'PulseDeck'
New-Item -ItemType Directory -Force -Path $state, $prefs | Out-Null
$now = [DateTimeOffset]::UtcNow
function Record($id, $project, $status, $minutes, $hostName) {
    $at = $now.AddMinutes(-$minutes).ToString('o')
    [ordered]@{
        id = @{ sessionId = $id; agentId = $null }; sessionId = $id; agentId = $null; parentSessionId = $null; parentAgentId = $null
        cwd = "C:\Users\dev\projects\$project"; state = $status; stateChangedAt = $at; lastActivityAt = $at
        host = $hostName; processId = $null; tty = $null; liveness = 'Unknown'; livenessChangedAt = $null
    }
}
@{ version = 1; records = @(
    (Record '7f3a91c2-web' 'web-app' 'WaitingForPermission' 2 'VisualStudioCode'),
    (Record '2b81d4e0-api' 'api-server' 'WaitingForReply' 5 'VisualStudioCode'),
    (Record 'c45e0a17-doc' 'docs-site' 'WaitingForReply' 18 'WindowsTerminal'),
    (Record '9d02b6f3-cli' 'cli-tools' 'Running' 1 $null)
) } | ConvertTo-Json -Depth 5 | Set-Content -Encoding utf8 (Join-Path $state 'sessions.json')

# A gradient "desktop" behind the translucent overlay, like the original UI mockup.
$backdrop = Start-Process pwsh -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', @'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$f = New-Object Windows.Forms.Form
$f.FormBorderStyle = 'None'; $f.WindowState = 'Maximized'; $f.ShowInTaskbar = $false
$f.Add_Paint({ param($s, $e)
    $b = New-Object Drawing.Drawing2D.LinearGradientBrush($s.ClientRectangle, [Drawing.Color]::FromArgb(58, 97, 134), [Drawing.Color]::FromArgb(137, 37, 62), 45)
    $e.Graphics.FillRectangle($b, $s.ClientRectangle) })
[Windows.Forms.Application]::Run($f)
'@
Start-Sleep -Seconds 3

function Save-Region([int]$left, [int]$top, [int]$width, [int]$height, [string]$name) {
    $bitmap = New-Object Drawing.Bitmap $width, $height
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $graphics.CopyFromScreen($left, $top, 0, 0, $bitmap.Size)
    $bitmap.Save((Join-Path $out $name), [Drawing.Imaging.ImageFormat]::Png)
    $graphics.Dispose(); $bitmap.Dispose()
}

function Save-Window([string]$title, [string]$name, [int]$margin) {
    $handle = [IntPtr]::Zero
    # PowerShell converts $null to "" for string parameters; NullString passes a real null class name.
    for ($i = 0; $i -lt 20 -and $handle -eq [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 500; $handle = [Win]::FindWindow([NullString]::Value, $title) }
    if ($handle -eq [IntPtr]::Zero) { throw "Window '$title' not found" }
    $r = New-Object Win+RECT
    [Win]::GetWindowRect($handle, [ref]$r) | Out-Null
    Save-Region ($r.Left - $margin) ($r.Top - $margin) ($r.Right - $r.Left + 2 * $margin) ($r.Bottom - $r.Top + 2 * $margin) $name
}

function Invoke-Button([string]$windowName, [string]$buttonName) {
    $root = [Windows.Automation.AutomationElement]::RootElement
    $window = $root.FindFirst('Children', (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::NameProperty, $windowName)))
    if (-not $window) { throw "UI Automation window '$windowName' not found" }
    $button = $window.FindFirst('Descendants', (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::NameProperty, $buttonName)))
    if (-not $button) { throw "Button '$buttonName' not found in '$windowName'" }
    $button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Start-PulseDeck([hashtable]$preferences) {
    $preferences | ConvertTo-Json | Set-Content -Encoding utf8 (Join-Path $prefs 'settings.json')
    $process = Start-Process $app -PassThru
    Start-Sleep -Seconds 8  # CPU needs two samples; sessions load on the first tick.
    if ($process.HasExited) { throw "PulseDeck exited with code $($process.ExitCode)" }
    return $process
}

function Write-Diagnostics {
    $crash = Join-Path $state 'crash.log'
    if (Test-Path $crash) { "::group::crash.log"; Get-Content $crash; "::endgroup::" }
    "::group::PulseDeck processes and windows"
    Get-Process PulseDeck, WerFault -ErrorAction SilentlyContinue | Format-Table Id, ProcessName, MainWindowTitle, Responding
    $root = [Windows.Automation.AutomationElement]::RootElement
    $root.FindAll('Children', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name } | Where-Object { $_ }
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddMinutes(-10) } -ErrorAction SilentlyContinue |
        Where-Object { $_.ProviderName -in '.NET Runtime', 'Application Error' } | Select-Object -First 3 | ForEach-Object { $_.Message }
    "::endgroup::"
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    Save-Region $screen.Left $screen.Top $screen.Width $screen.Height 'windows-failure-desktop.png'
}

try {
    $placement = @{ windowLeft = 120; windowTop = 90 }

    $p = Start-PulseDeck $placement
    Save-Window 'PulseDeck' 'windows-card.png' 36
    Invoke-Button 'PulseDeck' '⚙'
    # The overlay is always on top; move it off-screen so it does not cover the Settings window.
    [Win]::SetWindowPos([Win]::FindWindow([NullString]::Value, 'PulseDeck'), [IntPtr]::Zero, -4000, 0, 0, 0, 0x0015) | Out-Null
    Start-Sleep -Seconds 2
    Invoke-Button 'PulseDeck Settings' 'Preview install'
    Start-Sleep -Seconds 2
    Save-Window 'PulseDeck Settings' 'windows-settings.png' 0
    Stop-Process -Id $p.Id; Start-Sleep -Seconds 2

    $p = Start-PulseDeck ($placement + @{ compact = $true })
    Save-Window 'PulseDeck' 'windows-capsule.png' 36
    Stop-Process -Id $p.Id
}
catch {
    Write-Diagnostics
    throw
}
finally {
    Stop-Process -Id $backdrop.Id -ErrorAction SilentlyContinue
}
Get-ChildItem $out | Format-Table Name, Length
