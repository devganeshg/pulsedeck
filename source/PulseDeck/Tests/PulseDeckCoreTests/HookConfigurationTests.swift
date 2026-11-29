import Foundation
import PulseDeckCore

func hookJSON(_ data: Data) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: data) as! [String: Any]
}
func hookData(_ value: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
}
func expectHookFailure(_ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw TestFailure(description: "Expected hook operation to refuse input")
}
private let fixtureHelper = "/Users/fixture/Library/Application Support/PulseDeck/pulsedeck-hook"

func testHookConfigurationSchemaAndIdempotence() throws {
    let configuration = try HookConfiguration(helperPath: fixtureHelper)
    let result = try configuration.transform(nil, operation: .install)
    let hooks = try hookJSON(result.bytes!)["hooks"] as! [String: [[String: Any]]]
    try expect(Set(hooks.keys) == Set(HookConfiguration.events) && hooks.count == 8, "exactly the eight decoded events")
    for (event, groups) in hooks {
        let entry = (groups[0]["hooks"] as! [[String: Any]])[0]
        try expect(entry["type"] as? String == "command" && entry["async"] as? Bool == true && entry["timeout"] as? Int == 2, "bounded async command")
        try expect(entry["if"] == nil && entry.count == 4, "no non-schema keys")
        if ["PermissionRequest", "PostToolUse", "PostToolUseFailure"].contains(event) {
            try expect(groups[0]["matcher"] as? String == ".*", "all tools")
        } else if event != "Notification" { try expect(groups[0]["matcher"] == nil, "lifecycle requires no matcher") }
    }
    let again = try configuration.transform(result.bytes, operation: .install)
    try expect(again.isNoOp && again.bytes == result.bytes, "install is byte-idempotent")
}

func testHookConfigurationPreservesForeignAndUninstallsSemantically() throws {
    let config = try HookConfiguration(helperPath: fixtureHelper)
    let original: [String: Any] = ["env": ["SECRET": "local"], "future": [1, 2], "hooks": [
        "Stop": [["custom": true, "hooks": [["type": "command", "command": "first"], ["type": "command", "command": "second"]]]],
        "FutureEvent": [["hooks": []]], "FutureEmpty": []]]
    let before = try hookData(original)
    let installed = try config.transform(before, operation: .install)
    let removed = try config.transform(installed.bytes, operation: .uninstall)
    try expectStore(NSDictionary(dictionary: try hookJSON(removed.bytes!)).isEqual(to: original), "restore original hooks semantically, including empty groups and event arrays")
    try expectStore(try config.transform(removed.bytes, operation: .uninstall).isNoOp, "uninstall is idempotent")
}

func testHookConfigurationExactOwnershipAndApostropheQuoting() throws {
    let config = try HookConfiguration(helperPath: "/Users/O'Brien/Library/Application Support/PulseDeck/pulsedeck-hook")
    try expect(config.command.contains("O'\\''Brien") && config.command.hasSuffix(" --pulsedeck-owned=v2 2>/dev/null || true"), "POSIX single quote escaping and silent fail-open wrapper")
    let foreign = ["echo --pulsedeck-owned=v2", "'/other/pulsedeck-hook' --pulsedeck-owned=v2 2>/dev/null || true", config.command + " ; echo foreign", "echo " + config.command]
    for command in foreign { try expect(!config.owns(["type": "command", "command": command]), "substring and same basename are not ownership") }
    try expect(config.owns(["type": "command", "command": config.command]), "exact executable plus marker")
    try expect(!config.owns(["type": "command", "command": config.command, "args": ["foreign"]]), "exec-form args change command meaning")
}

/// Hooks written by the withdrawn v1.0.0 macOS build (marker `v1`) must be migrated, not duplicated.
func testHookConfigurationMigratesWithdrawnV1Hooks() throws {
    let config = try HookConfiguration(helperPath: fixtureHelper)
    let withdrawn = "'\(fixtureHelper)' --pulsedeck-owned=v1 2>/dev/null || true"
    try expect(!config.owns(["type": "command", "command": withdrawn]), "v1 hooks are not current ownership")
    let foreign: [String: Any] = ["type": "command", "command": "echo keep me"]
    var hooks: [String: Any] = [:]
    for event in HookConfiguration.events {
        var group: [String: Any] = ["hooks": [["type": "command", "command": withdrawn, "async": true, "timeout": 2]]]
        if ["PermissionRequest", "PostToolUse", "PostToolUseFailure"].contains(event) { group["matcher"] = ".*" }
        if event == "Notification" { group["matcher"] = "permission_prompt|idle_prompt|agent_needs_input|input_elicitation|elicitation_dialog" }
        hooks[event] = [group]
    }
    hooks["Stop"] = (hooks["Stop"] as! [[String: Any]]) + [["hooks": [foreign]]]
    let existing = try hookData(["hooks": hooks])

    let installed = try config.transform(existing, operation: .install)
    let installedText = String(decoding: installed.bytes!, as: UTF8.self)
    try expect(!installed.isNoOp && installed.ownedCount == HookConfiguration.events.count, "install replaces v1 hooks with current ones")
    try expect(!installedText.contains("pulsedeck-owned=v1"), "no v1 hook is left behind after install")
    try expect(installedText.contains("echo keep me"), "foreign hooks survive migration")

    let uninstalled = try config.transform(existing, operation: .uninstall)
    let uninstalledText = String(decoding: uninstalled.bytes!, as: UTF8.self)
    try expect(!uninstalledText.contains("pulsedeck-owned"), "uninstall removes v1 hooks too")
    try expect(uninstalledText.contains("echo keep me"), "uninstall keeps foreign hooks")
    let reinstalled = try config.transform(installed.bytes, operation: .install)
    try expect(reinstalled.isNoOp, "a migrated install is idempotent")
}

/// Hooks written by earlier PulseDeck builds must stay recognized; otherwise an upgrade would duplicate
/// them on install and leave them behind on uninstall.
func testHookConfigurationRecognizesHooksFromEarlierBuilds() throws {
    let config = try HookConfiguration(helperPath: fixtureHelper)
    let released = "'\(fixtureHelper)' --pulsedeck-owned=v2 2>/dev/null || true"
    try expect(config.command == released, "the owned command shape and marker must not change between releases")
    var hooks: [String: Any] = [:]
    for event in HookConfiguration.events {
        var group: [String: Any] = ["hooks": [["type": "command", "command": released, "async": true, "timeout": 2]]]
        if ["PermissionRequest", "PostToolUse", "PostToolUseFailure"].contains(event) { group["matcher"] = ".*" }
        if event == "Notification" { group["matcher"] = "permission_prompt|idle_prompt|agent_needs_input|input_elicitation|elicitation_dialog" }
        hooks[event] = [group]
    }
    let existing = try hookData(["hooks": hooks])
    let install = try config.transform(existing, operation: .install)
    try expect(install.isNoOp && install.ownedCount == HookConfiguration.events.count, "earlier-build hooks count as installed, with no duplicates")
    let uninstall = try config.transform(existing, operation: .uninstall)
    try expect(uninstall.ownedCount == 0, "uninstall removes earlier-build hooks")
}

func testHookConfigurationRemovesOnlyOwnedEntriesAndOldCopies() throws {
    let config = try HookConfiguration(helperPath: fixtureHelper)
    let own: [String: Any] = ["type": "command", "command": config.command, "timeout": 1]
    let foreign: [String: Any] = ["type": "command", "command": "echo --pulsedeck-owned=v2"]
    let before = try hookData(["hooks": ["Stop": [["matcher": "", "extra": 7, "hooks": [own, foreign, own]], ["hooks": []]], "Future": [["hooks": [own]]]]])
    let removed = try hookJSON(config.transform(before, operation: .uninstall).bytes!)
    let hooks = removed["hooks"] as! [String: [[String: Any]]]
    try expect(hooks["Future"] == nil && hooks["Stop"]?.count == 2, "only owned-caused empty groups/events are removed")
    let group = hooks["Stop"]![0]
    try expect(group["extra"] as? Int == 7 && (group["hooks"] as! [[String: Any]]).count == 1, "foreign entries and group metadata preserved")
    let updated = try config.transform(before, operation: .install)
    try expectStore(try config.transform(updated.bytes, operation: .install).isNoOp, "duplicate owned entries converge")
}

private func canonicalHookGroup(_ config: HookConfiguration, event: String) -> [String: Any] {
    var group: [String: Any] = ["hooks": [["type": "command", "command": config.command, "async": true, "timeout": 2]]]
    if ["PermissionRequest", "PostToolUse", "PostToolUseFailure"].contains(event) { group["matcher"] = ".*" }
    if event == "Notification" { group["matcher"] = "permission_prompt|idle_prompt|agent_needs_input|input_elicitation|elicitation_dialog" }
    return group
}

func testHookConfigurationCanonicalForeignOrderingIsByteNoOp() throws {
    let config = try HookConfiguration(helperPath: fixtureHelper)
    let foreign: [String: Any] = ["type": "command", "command": "foreign", "timeout": 11]
    for layout in 0..<4 {
        var hooks: [String: [[String: Any]]] = [:]
        for event in HookConfiguration.events {
            var owned = canonicalHookGroup(config, event: event)
            let foreignGroup: [String: Any] = ["matcher": "foreign", "custom": ["keep": true], "hooks": [foreign]]
            if layout < 2 { hooks[event] = layout == 0 ? [owned, foreignGroup] : [foreignGroup, owned] }
            else {
                let entry = (owned["hooks"] as! [[String: Any]])[0]
                owned["hooks"] = layout == 2 ? [entry, foreign] : [foreign, entry]
                owned["custom"] = ["keep": true]
                hooks[event] = [owned]
            }
        }
        let bytes = try hookData(["env": ["keep": "local"], "hooks": hooks])
        let result = try config.transform(bytes, operation: .install)
        try expect(result.isNoOp && result.bytes == bytes && result.ownedCount == 8, "eight canonical hooks are byte-no-op in foreign layout \(layout)")
    }
}

func testHookConfigurationRepairsInPlaceAndRemovesOnlyDuplicateOwnedEntries() throws {
    let config = try HookConfiguration(helperPath: fixtureHelper)
    let canonical = canonicalHookGroup(config, event: "Stop")
    let entry = (canonical["hooks"] as! [[String: Any]])[0]
    let stale: [String: Any] = ["type": "command", "command": config.command, "async": false, "timeout": 99, "old": true]
    let foreign: [String: Any] = ["type": "command", "command": "foreign", "custom": true]
    for first in [entry, stale] {
        let mixed: [String: Any] = ["custom": ["preserve": 7], "hooks": [foreign, first, foreign, entry]]
        let tail: [String: Any] = ["custom": "tail", "hooks": [entry, foreign]]
        let before = try hookData(["hooks": ["Stop": [mixed, canonical, tail]]])
        let result = try config.transform(before, operation: .install)
        let hooks = try hookJSON(result.bytes!)["hooks"] as! [String: [[String: Any]]]
        let expected: [[String: Any]] = [["custom": ["preserve": 7], "hooks": [foreign, entry, foreign]], ["custom": "tail", "hooks": [foreign]]]
        try expect(NSArray(array: hooks["Stop"]!).isEqual(to: expected), "first eligible owned entry is repaired in place; only duplicates removed")
        try expectStore(result.ownedCount == 8 && (try config.transform(result.bytes, operation: .install)).isNoOp, "repair converges to eight canonical entries")
    }
}

func testHookConfigurationWrongMatcherPreservesForeignMetadataAndValidPosition() throws {
    let config = try HookConfiguration(helperPath: fixtureHelper)
    let valid = canonicalHookGroup(config, event: "PostToolUse")
    let entry = (valid["hooks"] as! [[String: Any]])[0]
    let foreign: [String: Any] = ["type": "command", "command": "foreign"]
    let wrong: [String: Any] = ["matcher": "Bash", "metadata": ["keep": 3], "hooks": [entry, foreign]]
    let foreignGroup: [String: Any] = ["matcher": "Read", "hooks": [foreign]]
    var cleaned = wrong; cleaned["hooks"] = [foreign]
    for hasValid in [false, true] {
        let before = try hookData(["hooks": ["PostToolUse": hasValid ? [wrong, valid, foreignGroup, valid] : [wrong, foreignGroup]]])
        let result = try config.transform(before, operation: .install)
        let hooks = try hookJSON(result.bytes!)["hooks"] as! [String: [[String: Any]]]
        let expected = hasValid ? [cleaned, valid, foreignGroup] : [cleaned, foreignGroup, valid]
        try expect(NSArray(array: hooks["PostToolUse"]!).isEqual(to: expected), "wrong matcher ownership removed without changing foreign matcher or metadata")
    }
}

func testHookConfigurationRejectsMalformedWithoutRewrite() throws {
    let config = try HookConfiguration(helperPath: fixtureHelper)
    for json in ["no", "[]", "null", "{\"hooks\":null}", "{\"hooks\":[]}", "{\"hooks\":{\"Stop\":{}}}", "{\"hooks\":{\"Stop\":[{}]}}", "{\"hooks\":{\"Stop\":[{\"hooks\":[1]}]}}", "{\"hooks\":{\"Stop\":[{\"matcher\":1,\"hooks\":[]}]}}"] {
        for operation in [HookConfiguration.Operation.install, .uninstall] {
            try expectHookFailure { _ = try config.transform(Data(json.utf8), operation: operation) }
        }
    }
    for path in ["relative", "~/helper", "/bad\npath", "/bad\u{0}path"] { try expectHookFailure { _ = try HookConfiguration(helperPath: path) } }
    let missing = try config.transform(nil, operation: .uninstall)
    try expect(missing.isNoOp && missing.bytes == nil, "missing uninstall remains missing")
}
