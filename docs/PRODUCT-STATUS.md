# Product Status and Remaining Validation

## Current snapshot

PulseDeck 1.0.1 includes system monitoring, Claude Code hooks, the waiting list with snapshot-safe **Clear all**, notifications, navigation, the overlay and compact capsule, a custom overlay picture, settings, and packaging on macOS, plus a native Windows app.

The application is functionally implemented and covered by a custom automated test suite, but it is a personal/local utility rather than a fully calibrated, notarized, broadly validated product. Automated success is not evidence that every desktop interaction or private hardware sensor works on every Mac.

## Implemented behavior

| Area | Current behavior |
|---|---|
| CPU and memory | Live total CPU, memory usage, and memory-pressure collection with independent availability states |
| Extended hardware metrics | P/E-core, GPU, frequency, and temperature paths using IOReport/SMC where available |
| Floating UI | Standard card and compact capsule, dragging, persistent placement/preferences, always-on-top panel, menu-bar controls |
| Interaction modes | Configurable global shortcut (Command-Shift-M by default), click-through mode, independent opacity settings |
| Claude state | Hook-driven running/waiting states, ordering, retention, local persistence, corrupt-state handling |
| Waiting list | Actionable session rows, recovery actions, and Clear all with snapshot-safe deletion |
| Notifications | Opt-in local notifications, transition deduplication, current-record resolution before navigation |
| Navigation | Best-effort return to VS Code or another recorded host, plus recovery/resume fallbacks |
| Hook management | Install/uninstall preview, explicit confirmation, owned-entry merging/removal, diagnostics |
| Packaging | Clean arm64 build, complete custom tests, ad-hoc signing, bundle/resource/linkage checks, packaging tests |

## Known limitations and operational risks

### Private sensor calibration

CPU/GPU frequency and temperature depend on private or hardware-specific channels. Availability and semantics can differ across Apple Silicon models and macOS releases. Unsupported sensors must remain unavailable; values must not be invented. Broad hardware calibration is still incomplete.

### Desktop acceptance

The overlay appearance, capsule toggle, dragging, global hotkey, click-through behavior, settings, notifications, host navigation, and the Clear all button require real-desktop acceptance after each relevant change. A headless build cannot prove focus behavior, actual notification delivery, or exact VS Code conversation restoration.

The Clear all storage/coordinator/UI wiring is covered by automated tests. Its final visual appearance and click experience still need desktop confirmation on a real Mac.

### Hook configuration can be overwritten

Claude Code upgrades or profile/configuration tools such as cc-switch can rewrite `~/.claude/settings.json` and remove PulseDeck-owned hook entries. If monitoring stops, inspect PulseDeck's hook status, reinstall through **Install hooks → preview → Confirm**, then open `/hooks` or restart Claude Code. This is a configuration-recovery step, not permission to overwrite unrelated settings automatically.

### Notification identity and permissions

The app is ad-hoc signed and not notarized. Changed development signatures or bundle registration can affect macOS notification/Automation/Accessibility permission identity. Previously installed copies can also influence the sender name shown by macOS. Do not reset system databases as a routine fix; diagnose the active bundle and permission state first.

### Navigation is best effort

Window titles, workspace identity, host process metadata, Claude session state, and OS permissions may be insufficient for exact restoration. The app must use recovery actions and honest status messages rather than opening duplicate sessions or claiming exact focus when it cannot be established.

### Windows support

A native Windows 10/11 app lives in `source/PulseDeck.Windows/` (.NET 8 + WPF). It is a separate implementation that ports the platform-neutral behavior (hook event parsing, session state machine, snapshot-safe Clear all, retention, owned-hook settings transformation) with its own xUnit tests.

Implemented on Windows: floating overlay, compact capsule, click-through with Ctrl+Shift+M, tray icon, CPU and memory, Claude waiting list with resume-command copy, optional tray notifications, preview → confirm hook installer, optional start at sign-in.

Not yet on Windows: GPU usage, CPU temperature/frequency, exact VS Code or terminal window focus, and a shortcut editor. The Windows build is not code-signed, so SmartScreen may warn on first launch. CI launches the published app with demo data, verifies the overlay and Settings render, and captures screenshots; global hotkey, tray, notifications, DPI/multi-monitor behavior and a live hook install still need manual checking on a real Windows PC.

## Recommended next priorities

1. Run the app on real Apple Silicon Macs and complete the desktop checklist in `BUILD-AND-TEST.md`, including choosing and resetting a custom overlay picture.
2. Verify Clear all with multiple waiting sessions, including a session that waits again after clearing.
3. Reinstall and verify hooks after any Claude Code/cc-switch configuration change.
4. Calibrate sensor channel selection against known-good readings on each target Mac model.
5. Exercise notification and VS Code navigation with permission, waiting-for-reply, stale-session, and ambiguous-window cases.
6. Complete a real-desktop checklist for the Windows app and add GPU/temperature sensors there.
7. Only after behavior is stable, consider Developer ID signing/notarization on macOS and Authenticode signing on Windows.
