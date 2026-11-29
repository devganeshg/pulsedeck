# PulseDeck for Windows

Native Windows 10/11 version of PulseDeck: a floating overlay that shows CPU and memory usage and the Claude Code sessions that are waiting for you.

Built with **.NET 8 + WPF**. It shares the same behavior rules as the macOS app (state machine, hook ownership, retention, snapshot-safe Clear all), ported to C# with its own tests.

## Features (MVP)

| Feature | Details |
|---|---|
| Floating overlay | Borderless, always on top, hidden from Alt+Tab, never steals focus. Drag the header to move; position is remembered and kept on screen after display changes. |
| Compact capsule | Double-click the header or press ◐ to switch between the full card and a one-line capsule. |
| Click-through | **Ctrl+Shift+M** (or the tray menu) toggles click-through. Interactive and click-through opacity are configured separately. |
| CPU and memory | Live total CPU (`GetSystemTimes`) and physical memory (`GlobalMemoryStatusEx`) with green / yellow / red thresholds at 60% and 85%. |
| Claude waiting list | Sessions waiting for permission or a reply, newest first. Click a row to copy a PowerShell resume command; right-click to copy the folder path. **Clear all** removes only the waits you were shown. |
| Notifications | Optional tray notification when a session starts waiting (off by default, one per wait). |
| Hook installer | Settings → **Preview install** → review → **Confirm**. Only PulseDeck-owned entries are added or removed. |
| Tray icon | Show/hide, click-through, compact, settings, quit. |
| Overlay picture | Settings → **Choose picture…** shows your own image in the overlay header (cropped to a square, stored as a 256 px PNG). **Reset to PulseDeck logo** restores the default. |
| Start with Windows | Optional, per-user (`HKCU\...\Run`), only when you tick the box. |

Not in this release (planned): GPU usage, CPU temperature and frequency, focusing the exact VS Code or terminal window, a configurable shortcut editor.

## Install

1. Download `PulseDeck-win-x64.zip` from the repository's **Releases** page (or from the latest **Build and verify** workflow run's artifacts).
2. Extract it to a folder you keep, for example `%LOCALAPPDATA%\Programs\PulseDeck`. Keep `PulseDeck.exe` and `pulsedeck-hook.exe` together.
3. Run `PulseDeck.exe`. The build is not code-signed yet, so Windows SmartScreen may ask you to confirm (**More info → Run anyway**).
4. Open **Settings** (⚙ on the overlay or the tray icon), choose **Preview install**, review the change, then **Confirm**.
5. Restart Claude Code (or run `/hooks`) so it loads the new hooks.

No .NET installation is required; the app is self-contained.

## How the Claude integration works

Claude Code runs a hook command on each relevant event (`Stop`, `Notification`, `PermissionRequest`, `UserPromptSubmit`, …). PulseDeck installs entries like:

```json
{
  "type": "command",
  "shell": "powershell",
  "command": "& 'C:\\Users\\you\\AppData\\Local\\PulseDeck\\pulsedeck-hook.exe' --pulsedeck-owned=v1",
  "async": true,
  "timeout": 10
}
```

- `pulsedeck-hook.exe` is a small native executable. It reads the event from stdin, records only the session ID, working folder and state, prints nothing, and always exits 0, so it can never block Claude Code.
- On Windows, Claude Code runs hooks through Git Bash or PowerShell. The handler pins `"shell": "powershell"` and uses the `&` call operator so paths with spaces work. This needs a Claude Code version that supports the `shell` field.
- Prompts, tool input and output, and unknown fields are never stored.

If session updates stop after a Claude Code update or a settings/profile switch, open Settings: the status shows whether the hooks are still present. Repeat **Preview install → Confirm** to repair them.

## Files

| Path | Contents |
|---|---|
| `%LOCALAPPDATA%\PulseDeck\sessions.json` | Session state (versioned, size-limited, written atomically under a lock file) |
| `%LOCALAPPDATA%\PulseDeck\pulsedeck-hook.exe` | Installed hook helper |
| `%LOCALAPPDATA%\PulseDeck\settings.last-backup.json` | Your Claude settings before the last PulseDeck change |
| `%LOCALAPPDATA%\PulseDeck\overlay-picture.png` | Your chosen overlay picture, if any (256 px copy; the original is never kept) |
| `%LOCALAPPDATA%\PulseDeck\crash.log` | Exception details if the app ever stops unexpectedly (no session data) |
| `%APPDATA%\PulseDeck\settings.json` | PulseDeck preferences and window position |
| `%USERPROFILE%\.claude\settings.json` | Claude Code settings (changed only after you confirm a preview) |

Ended sessions are removed after 24 hours; sessions with no activity are removed after 7 days.

## Build from source

Requirements: Windows 10/11, [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0), and for the native hook build the Visual Studio C++ build tools ("Desktop development with C++").

```powershell
cd source\PulseDeck.Windows
dotnet test tests\PulseDeck.Core.Tests
./scripts/publish.ps1                      # → artifacts\PulseDeck-win-x64\
./scripts/smoke-test-hook.ps1 -PublishDirectory artifacts\PulseDeck-win-x64
```

`publish.ps1` refuses to overwrite an existing output folder. Use `-Runtime win-arm64` for ARM devices.

Core logic and tests also build on macOS or Linux (`dotnet test tests/PulseDeck.Core.Tests`). The WPF app compiles there through `EnableWindowsTargeting` but can only run on Windows.

## Project layout

| Project | Responsibility |
|---|---|
| `src/PulseDeck.Core` | Platform-neutral logic: hook event parsing, session state machine, session store, Claude settings transformation, installer, preferences, metric math. AOT-compatible. |
| `src/PulseDeck.Hook` | `pulsedeck-hook.exe`, published with native AOT |
| `src/PulseDeck.App` | WPF overlay, settings window, tray icon, global hotkey, Win32 metrics |
| `tests/PulseDeck.Core.Tests` | xUnit tests for Core |

## Verification status

Automated in CI on `windows-latest`:
- Core unit tests and a Release build of every project.
- A published-hook smoke test that pipes a payload through PowerShell exactly as Claude Code does.
- The [Screenshots workflow](../../.github/workflows/screenshots.yml): it launches the published `PulseDeck.exe` with demo sessions, checks the overlay renders, opens Settings through UI Automation, creates an install preview (which writes nothing), and captures the card, the compact capsule and Settings.

Still needs checking by hand on a real Windows desktop: Ctrl+Shift+M click-through, tray menu, notifications, multi-monitor/DPI placement, and a full hook install with a live Claude Code session.
