import Foundation

public enum ProductIdentity {
    public static let appName = "PulseDeck"
    public static let version = "1.0.4"
    public static let bundleIdentifier = "local.pulsedeck.app"
    public static let helperName = "pulsedeck-hook"
    public static let supportDirectoryName = "PulseDeck"
    /// Part of the exact owned hook command. Never change it between releases: existing users' hooks must
    /// stay recognized for install (no duplicates) and uninstall (nothing left behind).
    public static let ownedMarker = "--pulsedeck-owned=v2"
    /// Markers from withdrawn releases (v1.0.0 briefly used `v1`). Hooks with these exact commands are
    /// removed by install and uninstall so they migrate to `ownedMarker` instead of being duplicated.
    public static let withdrawnMarkers = ["--pulsedeck-owned=v1"]
}
