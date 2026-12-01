import Foundation
import PulseDeckCore

func testProductIdentityPulseDeck() throws {
    try expect(ProductIdentity.appName == "PulseDeck", "PulseDeck is the user-facing product name")
    try expect(ProductIdentity.version == "1.0.5", "current release version")
    try expect(ProductIdentity.bundleIdentifier == "local.pulsedeck.app", "PulseDeck has a distinct local bundle identity")
    try expect(ProductIdentity.helperName == "pulsedeck-hook", "PulseDeck helper has matching product branding")
}

func testPreferencesApprovedDefaults() throws {
    let preferences = Preferences()
    try expect(preferences.interactiveOpacity == 0.90 && preferences.clickThroughOpacity == 0.35, "Approved opacity defaults")
    try expect(preferences.refreshInterval == 2 && Preferences.refreshIntervals == [1, 2, 5], "Only approved refresh intervals")
    try expect(!preferences.compact && !preferences.clickThrough && !preferences.notificationsEnabled, "All opt-in modes start disabled")
    try expect(preferences.companionPet == .cat, "Older settings retain the default companion")
    try expect(preferences.shortcut.keyCode == 46, "Default shortcut is M")
    try expect(preferences.shortcut.command && preferences.shortcut.shift, "Default shortcut is Command-Shift")
    try expect(!preferences.shortcut.option && !preferences.shortcut.control, "No unapproved shortcut modifiers")
}

func testPreferencesClampOpacity() throws {
    var preferences = Preferences(interactiveOpacity: -10, clickThroughOpacity: 20)
    try expect(preferences.interactiveOpacity == 0.10 && preferences.clickThroughOpacity == 1, "Finite opacity clamps to 0.10...1")
    preferences.interactiveOpacity = 0
    preferences.clickThroughOpacity = 2
    try expect(preferences.interactiveOpacity == 0.10 && preferences.clickThroughOpacity == 1, "Mutation also clamps opacity")
}

func testPreferencesNonfiniteOpacityUsesDefaults() throws {
    for value in [Double.nan, Double.infinity, -Double.infinity] {
        var preferences = Preferences(interactiveOpacity: value, clickThroughOpacity: value)
        try expect(preferences.interactiveOpacity == 0.90 && preferences.clickThroughOpacity == 0.35, "Nonfinite opacity resets to its field default")
        preferences.interactiveOpacity = value
        preferences.clickThroughOpacity = value
        try expect(preferences.interactiveOpacity == 0.90 && preferences.clickThroughOpacity == 0.35, "Mutation cannot store nonfinite opacity")
    }
}

func testPreferencesValidateRefreshInterval() throws {
    for interval in Preferences.refreshIntervals {
        var preferences = Preferences(refreshInterval: interval)
        try expect(preferences.refreshInterval == interval, "Accept each approved interval")
        preferences.refreshInterval = interval
        try expect(preferences.refreshInterval == interval, "Preserve a selected interval")
    }
    for interval in [0, -1, 3, 10, Double.nan, Double.infinity] {
        var preferences = Preferences(refreshInterval: interval)
        try expect(preferences.refreshInterval == 2, "Invalid interval resets to 2 seconds")
        preferences.refreshInterval = interval
        try expect(preferences.refreshInterval == 2, "Invalid mutation resets to 2 seconds")
    }
}

func testPreferencesDecodeMissingAndMalformedFields() throws {
    let empty = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
    try expect(empty == Preferences(), "Old or empty settings receive every default")
    let json = #"{"interactiveOpacity":"bad","clickThroughOpacity":null,"refreshInterval":false,"compact":"yes","clickThrough":null,"notificationsEnabled":[],"shortcut":"invalid"}"#
    let malformed = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
    try expect(malformed == Preferences(), "Malformed fields safely fall back individually")
}

func testPreferencesSanitizeDecodedValues() throws {
    let json = #"{"interactiveOpacity":-2,"clickThroughOpacity":9,"refreshInterval":3,"compact":true,"clickThrough":true,"notificationsEnabled":true}"#
    let preferences = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
    try expect(preferences.interactiveOpacity == 0.10 && preferences.clickThroughOpacity == 1, "Decoded opacity must be clamped")
    try expect(preferences.refreshInterval == 2, "Decoded refresh must be selectable")
    try expect(preferences.compact && preferences.clickThrough && preferences.notificationsEnabled, "Valid opt-ins survive sanitization")

    let decoder = JSONDecoder()
    decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
    let nonfinite = try decoder.decode(Preferences.self, from: Data(#"{"interactiveOpacity":"NaN","clickThroughOpacity":"Infinity"}"#.utf8))
    try expect(nonfinite.interactiveOpacity == 0.90 && nonfinite.clickThroughOpacity == 0.35, "Decoded nonfinite opacity uses defaults")
}

func testCompanionPetCatalog() throws {
    let expected = Set(["cat", "dog", "rabbit", "fox", "panda", "bear", "squirrel", "robot", "penguin", "jelly", "hidden"])
    try expect(Set(CompanionPet.allCases.map(\.rawValue)) == expected, "All ten companions and the None option are selectable")
    try expect(Set(CompanionPet.allCases.map(\.label)).count == expected.count, "Each pet has a distinct display name")
    for pet in CompanionPet.allCases {
        let value = Preferences(companionPet: pet, companionSize: .large, companionAnimations: false)
        let encoded = try JSONEncoder().encode(value)
        let restored = try JSONDecoder().decode(Preferences.self, from: encoded)
        try expect(restored.companionPet == pet, "Every pet survives saving and loading")
        try expect(restored.companionSize == .large && !restored.companionAnimations, "Companion appearance controls survive saving and loading")
    }
}

func testPreferencesCodableRoundTrip() throws {
    let shortcut = Shortcut(keyCode: 12, command: false, shift: true, option: true, control: true)
    let original = Preferences(interactiveOpacity: 0.7, clickThroughOpacity: 0.2, refreshInterval: 5, compact: true, clickThrough: true, notificationsEnabled: true, shortcut: shortcut)
    let encoded = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(Preferences.self, from: encoded)
    try expect(decoded == original, "All approved settings round-trip")
    for pet in CompanionPet.allCases {
        let value = Preferences(companionPet: pet)
        let saved = try JSONEncoder().encode(value)
        let restored = try JSONDecoder().decode(Preferences.self, from: saved)
        try expect(restored == value, "Each companion choice round-trips")
    }
    let unknown = try JSONDecoder().decode(Preferences.self, from: Data(#"{"companionPet":"unknown"}"#.utf8))
    try expect(unknown.companionPet == .cat, "Unknown companion choices fall back safely")
    try expect(unknown.companionPlacement == .above, "Older settings place the pet above the capsule")
    for placement in CompanionPlacement.allCases {
        let value = Preferences(companionPlacement: placement)
        let saved = try JSONEncoder().encode(value)
        let restored = try JSONDecoder().decode(Preferences.self, from: saved)
        try expect(restored == value, "Each companion placement round-trips")
    }
    let invalidPlacement = try JSONDecoder().decode(Preferences.self, from: Data(#"{"companionPlacement":"invalid"}"#.utf8))
    try expect(invalidPlacement.companionPlacement == .above, "Invalid placement falls back safely")
}

func testShortcutValidation() throws {
    try expect(Shortcut().isValid, "default is valid")
    try expect(!Shortcut(keyCode: 0, command: false, shift: false).isValid, "unmodified typing rejected")
    try expect(!Shortcut(keyCode: 0, command: false, shift: true).isValid, "shift-only typing rejected")
    try expect(!Shortcut(keyCode: 56).isValid && !Shortcut(keyCode: 999).isValid, "modifier and unknown key rejected")
    try expect(Shortcut(keyCode: 126, command: false, shift: false, control: true).isValid, "modified arrows supported")
    try expect(Shortcut(keyCode: 122, command: false, shift: false, option: true).isValid, "modified function keys supported")
}

func testShortcutDecodingUsesSemanticDefaults() throws {
    let json = #"{"shortcut":{"keyCode":-1,"command":false,"option":true}}"#
    let preferences = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
    try expect(preferences.shortcut.keyCode == 46 && !preferences.shortcut.command, "Invalid key code defaults without losing valid modifiers")
    try expect(preferences.shortcut.shift && preferences.shortcut.option && !preferences.shortcut.control, "Missing modifiers receive semantic defaults")
}
