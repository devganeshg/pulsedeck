# Handoff Verification Evidence

**Verification date:** 2026-11-25  
**Verified bundle:** `app/PulseDeck.app`  
**Source:** `source/PulseDeck/`

## Build and automated checks

The included app was built directly from the included source with `scripts/build-app.sh`; it was not copied from an older `dist/` bundle.

| Check | Result |
|---|---|
| Clean debug build | Passed |
| Custom complete test runner | **247/247 tests passed** |
| Clean release app/helper build | Passed |
| App assembly and ad-hoc signing | Passed |
| `scripts/verify-app.sh` | Passed during build and again independently after staging |
| `Packaging/test-packaging.py` | **18 tests passed**, both during build and independently after staging |
| Independent `codesign --verify --strict --deep` | Passed |
| Staged `Sources/` and `Tests/` versus current project | Identical |

Executable SHA-256 values:

```text
feaaf357deb93818a5ce278dbf541e2acf28e346e531ac8cdaba774c57c27083  app/PulseDeck.app/Contents/MacOS/PulseDeck
48412a6dd4ecc62d5c8ba911763b86e6d47015a3b4fb622546a356b630688c4d  app/PulseDeck.app/Contents/Helpers/pulsedeck-hook
```

Verified binary properties:

- Mach-O thin arm64;
- macOS 13.0 deployment target;
- macOS SDK 14.4 build;
- ad-hoc signature, no Developer ID team, no notarization;
- no entitlements;
- portable system/executable-relative dynamic-library paths;
- expected app metadata, icon, avatar resources, and headless diagnostic envelope.

The headless diagnostic executed in a sandboxed environment. Some private IOReport/SMC readings were unavailable or denied, which the verifier accepted as honest availability states. This is not evidence that those sensor values work on the recipient's hardware.

## Archive content checks

- 70 source/package files under `source/PulseDeck/` before archive-level documentation and manifest generation;
- 25 session JSONL files, all parsed successfully after credential redaction;
- 29,698 JSONL records across those session files;
- no `.build`, `dist`, `.env`, live `settings.json`, live `sessions.json`, or `.DS_Store` content intentionally staged;
- credential-pattern rescan after redaction found zero remaining matches for the checked Bearer, Anthropic, AWS, GitHub, Slack, GitLab, private-key, and assigned-secret patterns;
- ZIP CRC integrity and packaged-app verification results are recorded in the final delivery response after archive creation.

## Not verified by this headless work

- Actual floating-panel rendering and the Clear all button's visual placement/click experience;
- global hotkey and click-through focus behavior on a desktop;
- notification permission prompts, delivery, sender identity, and click handling;
- exact VS Code/Terminal window or conversation restoration;
- launch-at-login behavior;
- sensor accuracy and calibration on recipient hardware;
- behavior after reinstalling hooks through the real Claude Code UI;
- any Windows build or runtime behavior.

Use `BUILD-AND-TEST.md` for the real-desktop acceptance procedure. Do not interpret the automated results above as completion of those checks.
