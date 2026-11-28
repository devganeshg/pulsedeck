using System.Text.Json;

namespace PulseDeck.Core;

/// <summary>Global toggle shortcut using Win32 virtual-key codes. Default: Ctrl+Shift+M.</summary>
public sealed record Shortcut(int VirtualKey = 0x4D, bool Control = true, bool Shift = true, bool Alt = false, bool Windows = false)
{
    /// <summary>Requires a non-typing modifier; Shift alone is insufficient. Letters, digits and F1–F24 only.</summary>
    public bool IsValid =>
        (Control || Alt || Windows) &&
        (VirtualKey is >= 0x30 and <= 0x39 or >= 0x41 and <= 0x5A or >= 0x70 and <= 0x87);

    public override string ToString()
    {
        var parts = new List<string>();
        if (Control) parts.Add("Ctrl");
        if (Alt) parts.Add("Alt");
        if (Shift) parts.Add("Shift");
        if (Windows) parts.Add("Win");
        parts.Add(VirtualKey is >= 0x70 and <= 0x87 ? $"F{VirtualKey - 0x6F}" : ((char)VirtualKey).ToString());
        return string.Join("+", parts);
    }
}

public sealed record Preferences
{
    public static readonly IReadOnlyList<double> RefreshIntervals = [1, 2, 5];

    public double InteractiveOpacity { get; init; } = 0.90;
    public double ClickThroughOpacity { get; init; } = 0.35;
    public double RefreshIntervalSeconds { get; init; } = 2;
    public bool Compact { get; init; }
    public bool ClickThrough { get; init; }
    public bool NotificationsEnabled { get; init; }
    public Shortcut Shortcut { get; init; } = new();
    public double? WindowLeft { get; init; }
    public double? WindowTop { get; init; }

    /// <summary>Clamps opacity to 0.10–1.00, restricts refresh to 1/2/5 s, and repairs invalid shortcuts.</summary>
    public Preferences Sanitized() => this with
    {
        InteractiveOpacity = Opacity(InteractiveOpacity, 0.90),
        ClickThroughOpacity = Opacity(ClickThroughOpacity, 0.35),
        RefreshIntervalSeconds = RefreshIntervals.Contains(RefreshIntervalSeconds) ? RefreshIntervalSeconds : 2,
        Shortcut = Shortcut.IsValid ? Shortcut : new Shortcut(),
        WindowLeft = WindowLeft is { } left && double.IsFinite(left) ? left : null,
        WindowTop = WindowTop is { } top && double.IsFinite(top) ? top : null,
    };

    /// <summary>Missing or malformed fields fall back individually; a corrupt file yields defaults.</summary>
    public static Preferences Load(string path)
    {
        try
        {
            if (!File.Exists(path)) return new Preferences();
            using var document = JsonDocument.Parse(File.ReadAllBytes(path));
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return new Preferences();
            var defaults = new Preferences();
            var shortcut = defaults.Shortcut;
            if (root.TryGetProperty("shortcut", out var s) && s.ValueKind == JsonValueKind.Object)
            {
                shortcut = new Shortcut(
                    Int(s, "virtualKey") ?? shortcut.VirtualKey, Bool(s, "control") ?? shortcut.Control,
                    Bool(s, "shift") ?? shortcut.Shift, Bool(s, "alt") ?? shortcut.Alt, Bool(s, "windows") ?? shortcut.Windows);
            }
            return new Preferences
            {
                InteractiveOpacity = Double(root, "interactiveOpacity") ?? defaults.InteractiveOpacity,
                ClickThroughOpacity = Double(root, "clickThroughOpacity") ?? defaults.ClickThroughOpacity,
                RefreshIntervalSeconds = Double(root, "refreshIntervalSeconds") ?? defaults.RefreshIntervalSeconds,
                Compact = Bool(root, "compact") ?? false,
                ClickThrough = Bool(root, "clickThrough") ?? false,
                NotificationsEnabled = Bool(root, "notificationsEnabled") ?? false,
                Shortcut = shortcut,
                WindowLeft = Double(root, "windowLeft"),
                WindowTop = Double(root, "windowTop"),
            }.Sanitized();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            return new Preferences();
        }
    }

    public void Save(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var bytes = JsonSerializer.SerializeToUtf8Bytes(Sanitized(), CoreJsonContext.Default.Preferences);
        AtomicFile.Write(path, bytes);
    }

    private static double Opacity(double value, double fallback) =>
        double.IsFinite(value) ? Math.Clamp(value, 0.10, 1.0) : fallback;

    private static double? Double(JsonElement e, string name) =>
        e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out var d) ? d : null;

    private static int? Int(JsonElement e, string name) =>
        e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out var i) ? i : null;

    private static bool? Bool(JsonElement e, string name) =>
        e.TryGetProperty(name, out var v) && v.ValueKind is JsonValueKind.True or JsonValueKind.False ? v.GetBoolean() : null;
}
