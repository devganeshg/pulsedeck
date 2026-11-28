# PulseDeck

**Application name:** PulseDeck  
**Platforms:** native macOS 13+ (Apple Silicon) and native Windows 10/11 (x64)

PulseDeck is a local-only floating utility that combines live performance metrics with actionable Claude Code session monitoring. It shows CPU and memory usage and the Claude sessions waiting for permission or a reply, with a global click-through toggle and standard-card/compact-capsule layouts. The macOS build also shows GPU usage, frequency and temperature when supported, plus notifications and best-effort navigation back to the originating host.

This repository contains the source for both platforms, approved design material, and English development documentation.

## Repository contents

| Path | Contents |
|---|---|
| `source/PulseDeck/` | macOS app: Swift package, tests, assets, build script, and verification script |
| `source/PulseDeck.Windows/` | Windows app: .NET 8 + WPF solution, native AOT hook helper, xUnit tests, publish scripts ([README](source/PulseDeck.Windows/README.md)) |
| `design/` | Approved product/architecture design, implementation plan, and original HTML UI mockup |
| `docs/ARCHITECTURE.md` | Current module boundaries, data flow, storage, and important invariants |
| `docs/BUILD-AND-TEST.md` | Reproducible build, test, signing, installation, and hook-recovery instructions |
| `docs/PRODUCT-STATUS.md` | Implemented behavior, known limitations, and remaining device-validation work |
| `docs/PORTING-WINDOWS.md` | macOS → Windows API mapping used for the Windows app |
| `docs/VERIFICATION.md` | Verification evidence for the macOS handoff snapshot |
| `START-HERE-FOR-AI.md` | Instructions and a reusable prompt for an AI coding assistant |
| `MANIFEST-SHA256.txt` | SHA-256 checksums for package files |

## Windows

Download `PulseDeck-win-x64.zip` from **Releases**, extract it, and run `PulseDeck.exe`. Then open Settings → **Preview install** → **Confirm** to connect Claude Code. Full instructions: [source/PulseDeck.Windows/README.md](source/PulseDeck.Windows/README.md).

## macOS

Requirements:

- Apple Silicon Mac;
- macOS 13 or later;
- Claude Code if session monitoring is desired.

1. Build the app with `./scripts/build-app.sh "$PWD/dist/PulseDeck-next.app"`.
2. Copy the verified bundle to `/Applications/PulseDeck.app` and launch it.
3. Use the menu-bar item to open settings and diagnostics.
4. Enable notifications if desired and approve the macOS permission prompt.
5. To monitor Claude Code, choose **Install hooks**, inspect the preview, and explicitly choose **Confirm**.
6. Open `/hooks` in Claude Code or restart the Claude session after changing hook configuration.

The app is locally **ad-hoc signed and not notarized**. Rebuilding locally with the included script is the recommended development path. The signed release process is documented in [docs/RELEASE.md](docs/RELEASE.md).

The macOS `.app` does **not** run on Windows; use the separate Windows app in `source/PulseDeck.Windows/`.

## Continue development

```bash
cd source/PulseDeck
./scripts/build-app.sh "$PWD/dist/PulseDeck-next.app"
```

The destination must be an absolute, nonexistent `.app` path without symlinked parent components. The script performs a clean build, runs the complete custom test suite, creates and ad-hoc signs the app, verifies the bundle, and runs packaging tests. It deliberately refuses to overwrite an existing app.

For an AI-assisted modification, give the assistant `START-HERE-FOR-AI.md`, the relevant files under `source/PulseDeck/`, and the requested behavior change. The current source and tests take precedence over older design or transcript statements.

## Privacy and scope

PulseDeck itself has no network synchronization component. This handoff intentionally excludes the developer's live `~/.claude/settings.json`, live PulseDeck runtime store, logs, caches, and installed applications.

Private raw development-session transcripts are intentionally excluded from this open-source handoff.
