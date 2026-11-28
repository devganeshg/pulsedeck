# Porting PulseDeck from macOS to Windows

> **Status:** implemented as an MVP in [`source/PulseDeck.Windows/`](../source/PulseDeck.Windows/README.md).
> This document remains the API mapping reference. Where the implementation differs from the original plan,
> the implementation and its tests are authoritative (notably the hook command form in section 3).

PulseDeck is a local-only floating monitor showing live CPU/GPU/memory metrics and
actionable Claude Code sessions. The original is native macOS (SwiftUI +
AppKit + Mach/IOKit). This document maps the macOS implementation to a Windows
equivalent so the tool can be rebuilt there.

## 1. Target architecture on Windows

Use **.NET 8 (LTS) + WPF** (or WinUI 3) on Windows 10/11.

| macOS (current) | Windows replacement |
|---|---|
| Swift + SwiftPM | C# + .NET 8 SDK, `dotnet` CLI |
| SwiftUI views | WPF XAML (or WinUI 3) |
| AppKit `NSPanel` borderless always-on-top | `Window` with `WindowStyle=None`, `AllowsTransparency=True`, `Topmost=True` |
| Menu-bar item (`NSStatusItem`) | `System.Windows.Forms.NotifyIcon` (tray) |
| Carbon `RegisterEventHotKey` | `RegisterHotKey` (Win32) for the global toggle |
| Mach `host_processor_info` | `System.Diagnostics.PerformanceCounter` ("Processor", "% Processor Time", "_Total") |
| Mach VM statistics | `GlobalMemoryStatusEx` / performance counters |
| IOKit / IOReport / SMC (CPU/GPU temp + freq) | LibreHardwareMonitor or OpenHardwareMonitor (NuGet) for temperature; WMI `Win32_Processor.CurrentClockSpeed` for frequency; GPU via `PerformanceCounter` / LibreHardwareMonitor |
| `NSUserDefaults` preferences | `%APPDATA%/PulseDeck/settings.json` |
| `~/Library/Application Support/PulseDeck/` | `%LOCALAPPDATA%/PulseDeck/` |
| `UserNotifications` framework | Windows toast notifications (`ToastNotification` in `Windows.UI.Notifications`) |
| `NSWorkspace` + Accessibility (window focus) | Win32 `FindWindow` / `EnumWindows` + `SetForegroundWindow`; match by window title |
| `flock` file lock | `FileStream` with `FileShare.None` lock file |
| Carbon/NSRunningApplication activation | `Process` by PID + `SetForegroundWindow` |
| Ad-hoc `codesign` | Not required for local dev; optional signtool for distribution |

## 2. Reusable code (port logic, not platform)

The following are platform-neutral and can be translated to C# with minimal
semantic change:

- `PulseDeckCore/MetricMath.swift` — utilization levels, CPU deltas, frequency
  residency weighting, memory used calculation.
- `PulseDeckCore/Preferences.swift` — opacity clamps (0.10–1.00), sampling
  interval (1/2/5s), shortcut model.
- `PulseDeckCore/ClaudeEvent.swift` + `SessionReducer.swift` — the Claude Code
  hook event → session state machine (`running` / `waitingForPermission` /
  `waitingForReply`), including ordering and deduplication.
- `PulseDeckMac/SessionStore.swift` — locked atomic read/reduce/write with
  cleanup retention (24h ended / 7d unknown) and snapshot-safe Clear all.
- `PulseDeckCore/CoreHookConfiguration.swift` — merge/remove owned hook entries
  in `~/.claude/settings.json` without touching foreign entries.
- `PulseDeckCore/NavigationPlan.swift` — safe resume command construction and
  exact workspace matching logic.
- `PulseDeckCore/NotificationDeduper.swift` — dedup keys by session identity +
  state-change time.

## 3. Claude Code hook integration

The hook mechanism is cross-platform, but the command form differs. On Windows, Claude Code runs a
command hook through Git Bash, or PowerShell when Git Bash is absent, and neither parses a quoted
executable path followed by arguments the same way. The implemented handler therefore pins PowerShell
with the `shell` field and uses the `&` call operator (single quotes doubled inside the path):

```json
{
  "hooks": {
    "Stop": [
      { "hooks": [
        { "type": "command",
          "shell": "powershell",
          "command": "& 'C:\\Users\\you\\AppData\\Local\\PulseDeck\\pulsedeck-hook.exe' --pulsedeck-owned=v1",
          "async": true, "timeout": 10 }
      ] }
    ]
  }
}
```

The same entry is installed for `Notification`, `UserPromptSubmit`, `SessionStart`, `SessionEnd`,
`PermissionRequest`, `PostToolUse` and `PostToolUseFailure`, with the same matchers as macOS. Ownership
is the exact command string; markers embedded in other commands confer no ownership.

The helper reads the hook payload from **stdin**, writes the session state file
atomically (write-temp + `File.Move` with overwrite under a lock file), prints nothing, and always
exits `0` (never blocks Claude Code). It is published with native AOT for fast startup.

## 4. Windows-specific notes

- **CPU/GPU temperature and frequency**: there is no public Windows API. Use
  LibreHardwareMonitor (MIT) / OpenHardwareMonitor (MPL-2.0) as a NuGet
  library. If a sensor is absent, show "—" (em dash) rather than inventing a
  value — the same truthfulness rule as the macOS build.
- **Click-through / transparent overlay**: use `WS_EX_TRANSPARENT` +
  `WS_EX_LAYERED` extended window styles and `SetLayeredWindowAttributes` for
  opacity. The macOS split of "interactive opacity 0.90 / click-through 0.35"
  maps directly to toggling `WS_EX_TRANSPARENT` on/off.
- **Global hotkey** Command-Shift-M → a Win32 `RegisterHotKey` with
  `MOD_CONTROL | MOD_SHIFT` and `'M'`. Fall back to a configurable key and a
  tray-item toggle if registration collides.
- **Navigation to VS Code**: prefer activating the existing VS Code window
  whose title matches the recorded workspace basename; if ambiguous, activate
  VS Code and show copy-path / copy-session-id / `claude --resume <id>` fallback
  actions. Do **not** auto-open a duplicate session.
- **Session storage path**: `%LOCALAPPDATA%/PulseDeck/sessions.json`, matching the
  current macOS filename `sessions.json`.

## 5. Suggested build order

1. Port `PulseDeckCore` models + tests (pure logic first).
2. Port the hook helper (`PulseDeckHook`) — reads stdin, writes state file.
3. Implement CPU/memory collectors (performance counters + LibreHardwareMonitor).
4. Implement the floating WPF window, opacity, drag, compact toggle, hotkey.
5. Wire Claude session ingestion (watcher on the state file directory).
6. Add toast notifications with dedup.
7. Implement VS Code navigation fallback.
8. Hook installer (preview → confirm → merge/remove owned entries).

## 6. Reference

The full design rationale is in `design/2026-10-26-pulsedeck-design.md`
(includes acceptance criteria) and the task breakdown in
`design/2026-10-26-pulsedeck.md`. The original UI mockup is
`design/ui-mockup.html`.
