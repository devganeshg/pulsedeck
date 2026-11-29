import Foundation

public enum ProductIdentity {
    public static let appName = "PulseDeck"
    public static let version = "1.0.1"
    public static let bundleIdentifier = "local.pulsedeck.app"
    public static let helperName = "pulsedeck-hook"
    public static let supportDirectoryName = "PulseDeck"
    /// Part of the exact owned hook command. Never change it between releases: existing users' hooks must
    /// stay recognized for install (no duplicates) and uninstall (nothing left behind).
    public static let ownedMarker = "--pulsedeck-owned=v2"
}
