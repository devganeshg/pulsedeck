# Privacy

PulseDeck is a local desktop utility for macOS and Windows. It has no cloud service and no telemetry, and it does not send metrics, pictures or Claude conversation content anywhere.

Runtime data is stored locally:

| Platform | Location |
|---|---|
| macOS | `~/Library/Application Support/PulseDeck/` |
| Windows | `%LOCALAPPDATA%\PulseDeck\` (preferences in `%APPDATA%\PulseDeck\`) |

What is stored:

- **Session state:** for each Claude session, only the session ID, working folder, state, timestamps and an allowlisted host name. Raw hook bodies, prompts and tool input or output are never retained.
- **Overlay picture (optional):** if you choose one, a 256 px square PNG copy named `overlay-picture.png`. The original file is not referenced or kept, and **Reset to PulseDeck logo** deletes the copy.
- **Hook helper and settings backup:** the installed helper and a backup of your Claude settings from before PulseDeck's last change.
- **Windows crash log:** exception details only, no session data.

When reporting issues, do not upload:

- `~/.claude/settings.json` (or `%USERPROFILE%\.claude\settings.json`);
- files from the PulseDeck data folders above;
- notification databases;
- private hook payloads;
- local transcripts or logs containing workspace paths.
