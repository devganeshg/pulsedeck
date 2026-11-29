namespace PulseDeck.Core;

public static class ProductIdentity
{
    public const string AppName = "PulseDeck";
    public const string Version = "1.0.2";
    public const string HelperFileName = "pulsedeck-hook.exe";
    public const string SupportDirectoryName = "PulseDeck";
    public const string OwnedMarker = "--pulsedeck-owned=v1";

    /// <summary>%LOCALAPPDATA%\PulseDeck: session state, installed hook helper, settings backup.</summary>
    public static string DefaultStateDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), SupportDirectoryName);

    /// <summary>%APPDATA%\PulseDeck: user preferences.</summary>
    public static string DefaultPreferencesDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), SupportDirectoryName);

    public static string DefaultClaudeSettingsPath =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude", "settings.json");
}
