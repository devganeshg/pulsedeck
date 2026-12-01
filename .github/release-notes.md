PulseDeck floats your Claude Code sessions and system load on your desktop: see which sessions are waiting for a permission or a reply, right next to live CPU and memory.

## New in 1.0.5

- A dedicated macOS **Companions** tab with ten choices: Robot, Penguin, Jelly, Cat, Dog, Rabbit, Fox, Panda, Bear and Squirrel, plus None. Browse Animals, Robots and Fantasy categories with hover previews.
- Companions now walk above or beside the capsule instead of behind its readings. Choose Small, Medium or Large, turn animation off, or hide the companion.
- Sitting, grooming, looking around, stretching after waking, and a short click-to-greet interaction. Idle companions rest after 90 seconds; Reduce Motion suppresses movement.
- Distinct original Robot, Penguin and Jelly artwork with cached image frames. No downloaded character assets or network access.
- Updated screenshots show the current capsule and Companions gallery. Existing preferences remain compatible.
- Windows receives the version update only; companion features are macOS-only.

## Downloads

| Platform | File | Notes |
|---|---|---|
| Windows 10 / 11 (x64) | `PulseDeck-win-x64.zip` | Extract and run `PulseDeck.exe`. Self-contained; no .NET install needed. |
| macOS 13+ (Apple Silicon) | `PulseDeck-macos-arm64.zip` | Unzip and move `PulseDeck.app` to Applications. |

### First launch

The builds aren't signed with a paid developer certificate yet, so your OS asks once before opening them:

- **macOS:** open PulseDeck, click **Done** on the warning, then go to **System Settings → Privacy & Security** and click **Open Anyway**.
- **Windows:** on the "Windows protected your PC" screen, click **More info → Run anyway**.

### Verify your download

Both files were built by this repository's public GitHub Actions workflow and carry a signed build attestation. `SHA256SUMS.txt` lists their checksums.

```bash
gh attestation verify PulseDeck-macos-arm64.zip --repo devganeshg/pulsedeck
```

## Get started

1. Launch PulseDeck.
2. Open **Settings** and connect Claude Code (**Preview install** → **Confirm** on Windows, **Install hooks…** → **Confirm** on macOS). Only PulseDeck's own hook entries are added; nothing changes until you confirm.
3. Restart Claude Code or run `/hooks`.

Optional: choose your own **Overlay picture** in Settings, enable notifications, and toggle click-through with **Ctrl+Shift+M** (Windows) or **⌘⇧M** (macOS).

On macOS, enable **Settings → Compact capsule**, then open the **Companions** tab to choose a character, placement, size and animation setting. Click the character to greet it when click-through is off. Quit any older running PulseDeck copy before opening the updated app.

## Highlights

- Waiting Claude sessions at a glance: permission requests first, then newest replies, with project, host and wait time.
- Live CPU and memory with green / yellow / red thresholds (macOS also shows GPU, frequency and temperature when available).
- Compact capsule, adjustable opacity and click-through mode.
- Snapshot-safe **Clear all**, optional notifications, start at sign-in.
- Everything stays on your machine: no network service, no telemetry.

Full details: [README](https://github.com/devganeshg/pulsedeck#readme).
