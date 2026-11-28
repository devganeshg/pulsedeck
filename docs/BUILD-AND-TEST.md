# Build, Test, Install, and Verify

## Prerequisites

- Apple Silicon Mac;
- macOS 13 or later;
- Swift 5.10-compatible Command Line Tools or Xcode with the macOS SDK;
- no third-party Swift packages are required.

The supplied app is arm64-only. Build scripts use a clean temporary SwiftPM scratch directory so verification does not depend on stale `.build` output.

## Full clean build

From `source/PulseDeck/`:

```bash
./scripts/build-app.sh "$PWD/dist/PulseDeck-next.app"
```

Use a new name for every subsequent local build, for example `PulseDeck-feature-name.app`. The output must:

- be an absolute path ending in `.app`;
- not already exist;
- have no symlink in the destination path or its parents;
- have an existing parent directory, except that the script may create the package's default `dist/` directory.

On macOS, `/tmp` is commonly a symlink to `/private/tmp`. If a custom output under `$TMPDIR` is rejected, use its resolved physical path instead.

The build script performs these steps in order:

1. Build the debug hook helper and debug custom test runner.
2. Run the complete custom test suite and require a nonzero, fully passing count.
3. Build release versions of the app and hook helper without testability enabled.
4. Assemble `PulseDeck.app` with Info.plist, app icon, SwiftPM avatar resource bundle, and helper.
5. Ad-hoc sign the helper and app.
6. Run `scripts/verify-app.sh` and `Packaging/test-packaging.py`.
7. Atomically publish the app only if all checks pass.
8. Print SHA-256 hashes for both executables.

Read the complete command output. A failed build does not authorize using an older bundle as if it contained the new changes.

## Independent verification

```bash
./scripts/verify-app.sh "$PWD/dist/PulseDeck-next.app"
/usr/bin/codesign --verify --strict --deep "$PWD/dist/PulseDeck-next.app"
/usr/bin/python3 Packaging/test-packaging.py "$PWD/dist/PulseDeck-next.app"
```

Verification covers, among other invariants:

- expected bundle identifier, display name, deployment target, and metadata;
- strict deep signature validity and ad-hoc signing with no entitlements;
- arm64-only binaries and portable dynamic-library paths;
- required icon/avatar representations and valid image data;
- a headless `--diagnose` path with honest metric availability states;
- packaging safety and bundle structure.

The verification script does not launch the floating UI, install hooks, register login items, or change system notification state.

## Install a local build

Quit PulseDeck before replacing an installed copy. Preserve an existing app if rollback may be needed, then copy the newly verified bundle to `/Applications/PulseDeck.app` and launch it. Replacing the app is a user installation action, not something the build script performs.

Because builds are ad-hoc signed rather than notarized, macOS may treat transferred bundles differently from locally built ones. Permission grants can also be tied to signing identity. Prefer a local rebuild for ongoing development.

## Enable Claude Code integration

1. Open PulseDeck settings.
2. Select **Install hooks**.
3. Review the exact settings preview.
4. Select **Confirm** only if unrelated settings and hooks are preserved.
5. Enable notifications if desired and approve the macOS permission prompt.
6. Open `/hooks` in Claude Code or restart the Claude session so the current configuration is loaded.

If notifications/session updates stop after a Claude Code upgrade or a cc-switch profile change, inspect the current settings and PulseDeck hook status before changing anything. If PulseDeck-owned entries were removed, repeat the preview/confirm installation. Do not replace the entire Claude settings file with a sample from this archive.

## Real-desktop acceptance checklist

Automated tests do not replace these checks.

### Overlay and preferences

- Launch, quit, and relaunch; confirm the panel and menu-bar item appear without a Dock icon.
- Drag the card, switch card/capsule, and verify placement and preferences persist.
- Toggle Command-Shift-M from another application; verify click-through does not steal focus.
- Verify independent interactive/click-through opacity and menu-bar recovery if the shortcut conflicts.
- Disconnect/reconnect displays or change resolution and confirm the panel remains reachable.

### Metrics

- Compare CPU and memory behavior with Activity Monitor under idle and load.
- Confirm unavailable sensors display an unavailable state rather than a fabricated number.
- Inspect diagnostics for source, availability, timing, and stale/error behavior.
- Validate temperature/frequency semantics separately on every target Apple Silicon model.

### Claude sessions and Clear all

- Trigger permission and reply waits from at least two Claude sessions; verify state, ordering, and deduplication.
- Choose **Clear all** and confirm all currently displayed waits disappear without changing Claude itself.
- Start a new wait in one of those sessions and confirm it reappears.
- Test the race case where a session resumes between rendering and Clear all; it must not be incorrectly deleted.
- Confirm unreadable/corrupt store errors remain visible rather than appearing as an empty successful list.

### Notifications and navigation

- Enable notifications and verify delivery for a genuinely new actionable transition.
- Click a notification and a waiting row; verify the correct current session is targeted.
- Exercise VS Code, Terminal, missing/stale session, ambiguous window, and denied-permission cases.
- Confirm recovery actions do not claim successful focus or resume when it cannot be verified.

Record which checks were actually performed, the macOS/hardware version, and any failures. Do not mark this checklist complete from headless test output alone.
