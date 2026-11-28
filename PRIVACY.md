# Privacy

PulseDeck is a local macOS utility. It does not include a cloud synchronization service and does not intentionally send metrics or Claude conversation content to a network service.

Runtime data is stored locally under:

```text
~/Library/Application Support/PulseDeck/
```

Claude integration reads supported hook payload fields, reduces them into local session records, and preserves only the fields needed for monitoring and navigation. Raw hook bodies are not retained.

Users should exclude private session transcripts and live Claude settings from repositories and issue reports. Do not upload:

- `~/.claude/settings.json`;
- files under `~/Library/Application Support/PulseDeck/`;
- notification databases;
- private hook payloads;
- local transcripts or logs containing workspace paths.
