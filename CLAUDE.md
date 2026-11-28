# PulseDeck AI Development Context

This archive is a handoff for continued AI-assisted development of PulseDeck.

Before editing, read `START-HERE-FOR-AI.md`, `docs/PRODUCT-STATUS.md`, `docs/ARCHITECTURE.md`, and `docs/BUILD-AND-TEST.md`. Work on code in `source/PulseDeck/`.

Current source and tests are authoritative. Files in `design/` are approved historical design material.

Use test-driven development for behavior changes. Run the complete clean build and verification workflow after changes. Never overwrite an existing app bundle. Do not modify real Claude settings, runtime session data, permissions, notification databases, or LaunchServices state without explicit user approval. Hook changes require preview and explicit confirmation.

Do not claim real-desktop, notification, navigation, hotkey, or hardware-sensor verification from headless tests alone. Report exact automated results and remaining manual checks separately.
