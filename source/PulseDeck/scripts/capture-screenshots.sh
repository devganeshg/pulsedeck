#!/bin/bash
# CI-only: seeds demo sessions and captures the card, capsule and companion gallery.
# Writes to the current user's PulseDeck store and preferences, so never run it on a personal machine.
set -euo pipefail

if [[ "${CI:-}" != "true" ]]; then
    echo "Refusing to run outside CI: this script overwrites PulseDeck state and preferences." >&2
    exit 2
fi
APP="$1"
OUT="$2"
mkdir -p "$OUT"
HOOK="$APP/Contents/Helpers/pulsedeck-hook"
STORE="$HOME/Library/Application Support/PulseDeck/sessions.json"
DOMAIN="local.pulsedeck.preferences"

seed() { # session cwd event [notification_type] [TERM_PROGRAM]
    local extra=""
    [[ -n "${4:-}" ]] && extra=",\"notification_type\":\"$4\""
    printf '{"session_id":"%s","cwd":"%s","hook_event_name":"%s"%s}' "$1" "$2" "$3" "$extra" |
        env TERM_PROGRAM="${5:-}" "$HOOK" --pulsedeck-owned=v2
}
seed 7f3a91c2-web "/Users/dev/projects/web-app" PermissionRequest "" vscode
seed 2b81d4e0-api "/Users/dev/projects/api-server" Stop "" vscode
seed c45e0a17-doc "/Users/dev/projects/docs-site" Notification idle_prompt Apple_Terminal
seed 9d02b6f3-cli "/Users/dev/projects/cli-tools" UserPromptSubmit

# Age the waits so the list shows realistic times (Swift encodes dates as seconds since 2001).
/usr/bin/python3 - "$STORE" <<'PY'
import json, sys
path = sys.argv[1]
ages = {"7f3a91c2-web": 120, "2b81d4e0-api": 300, "c45e0a17-doc": 1080}
data = json.load(open(path))
for record in data["records"]:
    age = ages.get(record["sessionID"], 0)
    record["stateChangedAt"] -= age
    record["lastActivityAt"] -= age
open(path, "w").write(json.dumps(data))
PY

window_info() { # prints "id x y w h" of PulseDeck's largest on-screen window
    /usr/bin/swift - <<'SWIFT'
import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = list.filter { ($0[kCGWindowOwnerName as String] as? String) == "PulseDeck" }
    .compactMap { info -> (Int, CGRect)? in
        guard let id = info[kCGWindowNumber as String] as? Int,
              let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.width > 80 else { return nil }
        return (id, rect)
    }.max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
if let (id, r) = mine { print(id, Int(r.minX), Int(r.minY), Int(r.width), Int(r.height)) }
SWIFT
}

capture() { # name
    local name="$1"
    shift
    "$APP/Contents/MacOS/PulseDeck" "$@" &
    local pid=$!
    sleep 10
    read -r id x y w h < <(window_info) || { echo "PulseDeck window not found" >&2; kill "$pid"; exit 1; }
    /usr/sbin/screencapture -x -o -l"$id" "$OUT/macos-$name.png"
    /usr/sbin/screencapture -x -R"$((x - 40)),$((y - 40)),$((w + 80)),$((h + 80))" "$OUT/macos-$name-desktop.png"
    kill "$pid"
    wait "$pid" 2>/dev/null || true
    sleep 2
}

/usr/bin/defaults delete "$DOMAIN" 2>/dev/null || true
capture card
/usr/bin/defaults write "$DOMAIN" preferences.v1 -data "$(printf '{"compact":true,"companionPet":"robot","companionPlacement":"above","companionSize":"large","companionAnimations":false}' | /usr/bin/xxd -p | tr -d '\n')"
capture capsule
capture companions --capture-companions
ls -la "$OUT"
