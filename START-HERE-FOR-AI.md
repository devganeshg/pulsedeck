# Start Here — AI-Assisted Development

You are continuing development of **PulseDeck**, a native macOS floating monitor. Work from `source/PulseDeck/` for code changes. All product and handoff documentation is in English.

## Establish context first

Read these files in order:

1. `README.md` for package layout and basic operation.
2. `docs/PRODUCT-STATUS.md` for implemented behavior and unresolved validation.
3. `docs/ARCHITECTURE.md` for current code boundaries and invariants.
4. `docs/BUILD-AND-TEST.md` for the mandatory build and verification workflow.
5. The relevant source and test files for the requested change.
6. `design/2026-10-26-pulsedeck-design.md` when product rationale is needed.

Use this source-of-truth order when material disagrees:

1. The user's newest explicit requirement.
2. Current source and tests in `source/PulseDeck/`.
3. `docs/PRODUCT-STATUS.md` and `docs/ARCHITECTURE.md`.
4. Approved design documents in `design/`.

The design was written before implementation and contains some older names or paths. The raw transcripts include rejected approaches, experiments, diagnostics, and obsolete claims. Do not implement something merely because it appears in a transcript.

## Engineering rules

- Make the smallest coherent change required by the user. Do not rewrite the architecture speculatively.
- Add a failing test before implementing a behavior change or bug fix, watch it fail for the intended reason, then implement and rerun the complete suite.
- Preserve the separation between platform-neutral `PulseDeckCore`, macOS integration in `PulseDeckMac`, SwiftUI in `PulseDeckApp`, and the short-lived `PulseDeckHook` helper.
- Never fabricate a temperature, frequency, permission state, navigation success, or sensor availability. Unsupported values stay visibly unavailable.
- Keep Claude hooks asynchronous and nonblocking. The helper reads JSON from stdin, updates local state, and exits quickly; hook shell commands use the owned marker and a nonblocking fallback.
- Hook installation must remain **preview → explicit confirm**. Preserve unrelated settings and hooks. Do not silently modify a developer's real Claude configuration during analysis or tests.
- Do not overwrite an existing app bundle. Build to a new absolute output path.
- Do not reset macOS notification databases, LaunchServices registrations, permissions, or other global system state as a troubleshooting shortcut.
- Use temporary directories and isolated stores in tests. Do not mutate real session history or user runtime data.
- Distinguish automated/headless verification from actual desktop acceptance. Never claim that overlay interaction, hotkeys, notifications, window navigation, or hardware readings were manually verified unless they were exercised on a real desktop.

## Where to make common changes

| Requested change | Start here |
|---|---|
| Metric math, thresholds, preferences, event semantics | `Sources/PulseDeckCore/` and `Tests/PulseDeckCoreTests/` |
| CPU/GPU/memory collection or sensor availability | `Sources/PulseDeckMac/`, `Sources/CPulseDeckSensors/`, `Tests/PulseDeckMacTests/` |
| Overlay, capsule, settings, waiting-list behavior | `Sources/PulseDeckApp/` plus the relevant Mac controller/tests |
| Session persistence, cleanup, Clear all | `Sources/PulseDeckMac/SessionStore.swift`, `MacSessionCoordinator.swift`, `Sources/PulseDeckApp/AppModel.swift`, `SessionList.swift` |
| Hook payload ingestion | `Sources/PulseDeckHook/main.swift`, `Sources/PulseDeckCore/ClaudeEvent.swift`, `SessionReducer.swift` |
| Hook install/uninstall | `Sources/PulseDeckCore/CoreHookConfiguration.swift`, `Sources/PulseDeckMac/MacHookInstaller.swift` |
| Notifications and host navigation | `Sources/PulseDeckMac/NotificationService.swift`, `SessionNavigator.swift`, `SystemNotificationBackend.swift` |
| Packaging, signing, app metadata | `scripts/`, `Packaging/`, and `Packaging/test-packaging.py` |

`Clear all` removes only waiting records that were visible to the user and still have the same session identity and `stateChangedAt` when the transaction runs. It must not remove a session that resumed in the meantime. A genuinely new wait from the same session must reappear.

## Required completion check

From `source/PulseDeck/`, run a fresh build to a new output path:

```bash
./scripts/build-app.sh "$PWD/dist/PulseDeck-change-name.app"
```

Then independently verify the result:

```bash
./scripts/verify-app.sh "$PWD/dist/PulseDeck-change-name.app"
/usr/bin/codesign --verify --strict --deep "$PWD/dist/PulseDeck-change-name.app"
```

Read the complete output and report exact test counts, app path, architecture, signing status, and any unverified behavior. For UI or integration changes, also perform the relevant real-desktop checklist in `docs/BUILD-AND-TEST.md`, or explicitly state that it remains untested.

## Reusable prompt for the next AI assistant

```text
Continue developing PulseDeck using the attached handoff archive. Read START-HERE-FOR-AI.md,
docs/PRODUCT-STATUS.md, docs/ARCHITECTURE.md, and docs/BUILD-AND-TEST.md before editing.
Treat current source and tests as authoritative and transcripts as historical context only.
Use test-driven development, preserve the hook preview/confirm safety boundary, and do not
modify my real Claude settings or overwrite an existing app without explicit approval.

Requested change:
[Describe the desired behavior, acceptance criteria, and target platform.]

After implementation, run the full clean build and verification workflow. Separate automated
results from real-desktop validation and list anything still unverified.
```
