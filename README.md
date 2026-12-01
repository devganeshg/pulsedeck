<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/pulsedeck-wordmark-dark.svg">
    <img alt="PulseDeck" src="branding/pulsedeck-wordmark-light.svg" width="440">
  </picture>
</p>

<p align="center">
  <strong>Claude Code sessions and system load, floating on your desktop.</strong><br>
  See which Claude sessions are waiting for you, right next to live CPU and memory, without switching windows.
</p>

<p align="center">
  <a href="https://github.com/devganeshg/pulsedeck/actions/workflows/build.yml"><img alt="Build and verify" src="https://github.com/devganeshg/pulsedeck/actions/workflows/build.yml/badge.svg"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-34C759"></a>
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B%20Apple%20Silicon-1B2030">
  <img alt="Windows 10/11" src="https://img.shields.io/badge/Windows-10%20%7C%2011-1B2030">
</p>

<p align="center">
  <img alt="PulseDeck on Windows" src=".github/screenshots/windows-card.png" width="380">
  &nbsp;
  <img alt="PulseDeck on macOS" src=".github/screenshots/macos-card.png" width="300">
</p>
<p align="center"><em>Left: Windows 11. Right: macOS. Demo sessions; captured automatically in CI.</em></p>

## Why PulseDeck

When several Claude Code sessions run in parallel, it's easy to miss the one that has been waiting ten minutes for a permission prompt. PulseDeck keeps a small, always-on-top card on your desktop that lists every session waiting for **permission** or a **reply**, newest first, next to a live view of system load.

- **Waiting sessions at a glance:** permission requests in red, finished turns in yellow, with project, host and how long each has waited.
- **Live system pulse:** CPU and memory with green / yellow / red thresholds (macOS also shows GPU, frequency and temperature when the hardware exposes them; unavailable sensors show "—", never a guessed value).
- **Stays out of your way:** compact capsule mode, adjustable opacity, and a click-through mode (**⌘⇧M** on macOS, **Ctrl+Shift+M** on Windows) that lets clicks pass to the window below.
- **Make it yours:** choose your own overlay picture, or keep the PulseDeck logo. On macOS, the **Companions** tab offers ten characters, categorized previews, placement and size options, and an animation toggle. Companions walk above or beside the capsule, greet you on click, rest after inactivity, and respect Reduce Motion.
- **Safe Claude Code integration:** hooks are installed only after you review a preview and confirm. Only PulseDeck's own entries are added or removed; your other settings and hooks stay untouched.
- **Private by design:** everything stays on your machine. No network service, no telemetry, and prompts or tool output are never stored.

## Screenshots

**Compact capsule:** Windows shows CPU, memory and waiting sessions; macOS shows CPU, GPU and running Claude processes, with an optional companion above or beside the readings.

| Windows | macOS |
|---|---|
| <img alt="Windows compact capsule" src=".github/screenshots/windows-capsule.png" width="240"> | <img alt="macOS compact capsule with an above-capsule Robot companion" src=".github/screenshots/macos-capsule.png" width="380"> |

**macOS Companions gallery:** original Robot, Penguin and Jelly characters alongside seven animals. Browse categories, preview animations on hover, and choose placement, size or a static companion.

<p align="center">
  <img alt="macOS Companions gallery with character previews and placement, size and animation controls" src=".github/screenshots/macos-companions.png" width="580">
</p>

<p align="center">
  <img alt="Settings with the hook install preview on Windows" src=".github/screenshots/windows-settings.png" width="620"><br>
  <em>Settings: review exactly what will change in your Claude settings before confirming.</em>
</p>

Screenshots are captured automatically by the [Screenshots workflow](.github/workflows/screenshots.yml), which launches both apps on GitHub-hosted machines with demo sessions.

## Install

### Windows 10 / 11

1. Download `PulseDeck-win-x64.zip` from [Releases](https://github.com/devganeshg/pulsedeck/releases) (or the latest [Build and verify](https://github.com/devganeshg/pulsedeck/actions/workflows/build.yml) run's artifacts).
2. Extract it to a folder you keep and run `PulseDeck.exe`. No .NET install is needed. The build isn't code-signed yet, so SmartScreen may ask you to confirm (**More info → Run anyway**).
3. Open **Settings** (⚙ or the tray icon) → **Preview install** → review → **Confirm**, then restart Claude Code or run `/hooks`.

Details: [Windows README](source/PulseDeck.Windows/README.md).

### macOS 13+ (Apple Silicon)

Download `PulseDeck-macos-arm64.zip` from [Releases](https://github.com/devganeshg/pulsedeck/releases), unzip it and move `PulseDeck.app` to Applications.

The app isn't notarized by Apple yet, so the first launch needs one extra step:

1. Open PulseDeck. macOS says it can't verify the developer; click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to PulseDeck, then confirm.

You only do this once. Or build it yourself:

```bash
git clone https://github.com/devganeshg/pulsedeck.git
cd pulsedeck/source/PulseDeck
./scripts/build-app.sh "$PWD/dist/PulseDeck.app"
cp -R dist/PulseDeck.app /Applications/
```

Launch PulseDeck, open its menu-bar item → **Settings** → **Install hooks** → review the preview → **Confirm**, then restart Claude Code or run `/hooks`.

For companions, enable **Settings → Compact capsule** and open the **Companions** tab. Choose **Above capsule**, **Beside capsule**, or **Hidden**, then a character and size. Click the character to greet it when click-through is off. Quit any older running copy before launching an updated build.

### Verify your download

Every release file is built by this repository's public [GitHub Actions workflow](.github/workflows/build.yml) and comes with a signed [build attestation](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations) and a checksum. To confirm a download is exactly what this repo built:

```bash
gh attestation verify PulseDeck-macos-arm64.zip --repo devganeshg/pulsedeck   # or PulseDeck-win-x64.zip
shasum -a 256 -c SHA256SUMS.txt --ignore-missing                              # Windows: Get-FileHash
```

## How it works

Claude Code runs a hook on events such as `Stop`, `Notification` and `PermissionRequest`. PulseDeck's small helper (`pulsedeck-hook`) reads the event from stdin, records only the session ID, working folder and state in a local file, prints nothing, and always exits successfully, so it can never block Claude Code. The app watches that file and updates the card.

| | macOS | Windows |
|---|---|---|
| Session state | `~/Library/Application Support/PulseDeck/` | `%LOCALAPPDATA%\PulseDeck\` |
| Hook helper | `Contents/Helpers/pulsedeck-hook` | `pulsedeck-hook.exe` (native AOT) |
| Retention | ended sessions 24 h, inactive sessions 7 days | same |

If session updates stop after a Claude Code update or a profile switch, open Settings: the hook status shows whether PulseDeck's entries are still present, and **Preview install → Confirm** repairs them.

## Build from source

| Platform | Requirements | Build and test |
|---|---|---|
| macOS | Apple Silicon, macOS 13+, Swift 5.10 (Xcode or Command Line Tools) | `cd source/PulseDeck && ./scripts/build-app.sh "$PWD/dist/PulseDeck-dev.app"` |
| Windows | Windows 10/11, .NET 8 SDK, VS C++ build tools (for the native hook) | `cd source\PulseDeck.Windows && ./scripts/publish.ps1` |

The Windows core logic and tests also run on macOS/Linux with `dotnet test source/PulseDeck.Windows/tests/PulseDeck.Core.Tests`.

## Project status

PulseDeck works and is covered by automated tests on both platforms: 260 macOS tests plus packaging checks, and 86 Windows tests plus a published-hook smoke test and an app launch with screenshots in CI.

Known limitations:

- Builds are not signed with a paid developer certificate yet, so the first launch shows a warning: on macOS use **System Settings → Privacy & Security → Open Anyway**, and on Windows SmartScreen choose **More info → Run anyway**. Every download can be verified, see [Verify your download](#verify-your-download).
- GPU, frequency and temperature readings depend on what the hardware exposes; unavailable values show "—". Windows currently shows CPU and memory only.
- The Companions gallery and character interactions are currently macOS-only. GPU utilization is system-wide, not a per-app measurement.
- Global hotkeys, notifications, multi-monitor placement and returning to the exact VS Code window still benefit from more real-world testing. Please [open an issue](https://github.com/devganeshg/pulsedeck/issues) if something misbehaves.

## Repository layout

| Path | Contents |
|---|---|
| [`source/PulseDeck/`](source/PulseDeck) | macOS app (Swift package, tests, build and verification scripts) |
| [`source/PulseDeck.Windows/`](source/PulseDeck.Windows) | Windows app (.NET 8 + WPF, native AOT hook helper, xUnit tests) |
| [`branding/`](branding) | Logo source (SVG) and scripts that generate every app icon |

## Contributing

Contributions are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately as described in [SECURITY.md](SECURITY.md).

## Privacy

PulseDeck has no network component and collects no telemetry. See [PRIVACY.md](PRIVACY.md) for what is stored locally and what never is.

## License

[MIT](LICENSE). PulseDeck is an independent project and is not affiliated with Anthropic.
