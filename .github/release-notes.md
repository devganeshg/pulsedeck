PulseDeck floats your Claude Code sessions and system load on your desktop: see which sessions are waiting for a permission or a reply, right next to live CPU and memory.

## Downloads

| Platform | File | Notes |
|---|---|---|
| Windows 10 / 11 (x64) | `PulseDeck-win-x64.zip` | Extract and run `PulseDeck.exe`. Self-contained; no .NET install needed. Not code-signed yet: SmartScreen may ask **More info → Run anyway**. |
| macOS 13+ (Apple Silicon) | `PulseDeck-macos-arm64.zip` | Unzip and move `PulseDeck.app` to Applications. Ad-hoc signed, not notarized: right-click → **Open** the first time, or build from source. |

`SHA256SUMS.txt` lists checksums for both files.

## Get started

1. Launch PulseDeck.
2. Open **Settings** and connect Claude Code (**Preview install** → **Confirm** on Windows, **Install hooks…** → **Confirm** on macOS). Only PulseDeck's own hook entries are added; nothing changes until you confirm.
3. Restart Claude Code or run `/hooks`.

Optional: choose your own **Overlay picture** in Settings, enable notifications, and toggle click-through with **Ctrl+Shift+M** (Windows) or **⌘⇧M** (macOS).

## Highlights

- Waiting Claude sessions at a glance: permission requests first, then newest replies, with project, host and wait time.
- Live CPU and memory with green / yellow / red thresholds (macOS also shows GPU, frequency and temperature when available).
- Compact capsule, adjustable opacity and click-through mode.
- Snapshot-safe **Clear all**, optional notifications, start at sign-in.
- Everything stays on your machine: no network service, no telemetry.

Full details: [README](https://github.com/devganeshg/pulsedeck#readme).
