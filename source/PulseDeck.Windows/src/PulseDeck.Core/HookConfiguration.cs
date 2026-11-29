using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace PulseDeck.Core;

public enum HookOperation { Install, Uninstall }

public sealed class InvalidHookSettingsException(string message) : Exception(message);

public sealed record HookChange(byte[]? Bytes, bool IsNoOp, int OwnedCount);

/// <summary>
/// Pure Claude settings transformation. Only the exact PulseDeck command is owned; foreign hooks,
/// group metadata and unrelated settings are preserved. Invalid settings are rejected, never rewritten.
/// </summary>
public sealed class HookConfiguration
{
    public static readonly IReadOnlyList<string> Events =
    [
        "Notification", "Stop", "UserPromptSubmit", "SessionStart", "SessionEnd",
        "PermissionRequest", "PostToolUse", "PostToolUseFailure",
    ];

    /// <summary>
    /// Claude Code on Windows runs hooks through Git Bash or PowerShell; neither parses a quoted path
    /// followed by arguments the same way. The handler therefore pins PowerShell and uses the call operator.
    /// </summary>
    public const string Shell = "powershell";
    public const int TimeoutSeconds = 10;

    public string Command { get; }

    public HookConfiguration(string helperPath)
    {
        if (!IsSafeHelperPath(helperPath)) throw new ArgumentException("Helper path must be absolute, normalized and free of control characters.", nameof(helperPath));
        Command = $"& '{helperPath.Replace("'", "''")}' {ProductIdentity.OwnedMarker}";
    }

    public static bool IsSafeHelperPath(string path)
    {
        if (string.IsNullOrWhiteSpace(path) || !Path.IsPathFullyQualified(path)) return false;
        // PowerShell treats typographic single quotes as quote characters too.
        if (path.Any(c => char.IsControl(c) || c is '\u2018' or '\u2019' or '\u201A' or '\u201B')) return false;
        if (path.EndsWith(Path.DirectorySeparatorChar) || path.EndsWith(Path.AltDirectorySeparatorChar)) return false;
        return string.Equals(Path.GetFullPath(path), path, StringComparison.Ordinal);
    }

    /// <summary>Exec-form hooks with an args array or embedded markers in user commands confer no ownership.</summary>
    public bool Owns(JsonObject entry) =>
        entry["type"] is JsonValue type && type.TryGetValue<string>(out var t) && t == "command" &&
        entry["command"] is JsonValue command && command.TryGetValue<string>(out var c) && c == Command &&
        !entry.ContainsKey("args");

    private static string? CanonicalMatcher(string eventName) => eventName switch
    {
        "PermissionRequest" or "PostToolUse" or "PostToolUseFailure" => ".*",
        "Notification" => "permission_prompt|idle_prompt|agent_needs_input|input_elicitation|elicitation_dialog",
        _ => null,
    };

    private JsonObject CanonicalEntry() => new()
    {
        ["type"] = "command",
        ["shell"] = Shell,
        ["command"] = Command,
        ["async"] = true,
        ["timeout"] = TimeoutSeconds,
    };

    public HookChange Transform(byte[]? original, HookOperation operation)
    {
        var (root, hooks, hadHooks) = ParseSettings(original);

        var before = root.DeepClone();
        var retained = new HashSet<string>();

        // Keep the first owned entry in a canonical matcher group in place; remove duplicates and
        // obsolete placements. Foreign entries and their group metadata stay where they are.
        foreach (var eventName in hooks.Select(p => p.Key).ToList())
        {
            var groups = (JsonArray)hooks[eventName]!;
            var originalCount = groups.Count;
            var matcher = CanonicalMatcher(eventName);
            for (var g = 0; g < groups.Count; g++)
            {
                var group = (JsonObject)groups[g]!;
                var entries = (JsonArray)group["hooks"]!;
                var changed = false;
                for (var e = 0; e < entries.Count;)
                {
                    if (!Owns((JsonObject)entries[e]!)) { e++; continue; }
                    changed = true;
                    var groupMatcher = group["matcher"]?.GetValue<string>();
                    if (operation == HookOperation.Install && Events.Contains(eventName) &&
                        groupMatcher == matcher && retained.Add(eventName))
                    {
                        entries[e] = CanonicalEntry();
                        e++;
                    }
                    else entries.RemoveAt(e);
                }
                if (changed && entries.Count == 0) { groups.RemoveAt(g); g--; }
            }
            if (groups.Count == 0 && originalCount > 0) hooks.Remove(eventName);
        }

        if (operation == HookOperation.Install)
        {
            foreach (var eventName in Events.Where(e => !retained.Contains(e)))
            {
                var group = new JsonObject();
                if (CanonicalMatcher(eventName) is { } matcher) group["matcher"] = matcher;
                group["hooks"] = new JsonArray(CanonicalEntry());
                if (hooks[eventName] is JsonArray existing) existing.Add((JsonNode)group);
                else hooks[eventName] = new JsonArray(group);
            }
        }

        if (!hadHooks && hooks.Count > 0) root["hooks"] = hooks;

        var ownedCount = CountOwned(hooks);

        if (JsonNode.DeepEquals(before, root)) return new HookChange(original, true, ownedCount);
        var text = root.ToJsonString(WriteOptions) + "\n";
        return new HookChange(Encoding.UTF8.GetBytes(text), false, ownedCount);
    }

    /// <summary>
    /// Claude's settings.json is a local file, never embedded in HTML: write characters such as &amp;, '
    /// and non-ASCII text literally instead of the default HTML-safe \uXXXX escapes.
    /// </summary>
    private static readonly JsonSerializerOptions WriteOptions = new()
    {
        WriteIndented = true,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    /// <summary>Number of PulseDeck-owned entries currently present in the given settings.</summary>
    public int CountOwned(byte[]? settings) => CountOwned(ParseSettings(settings).Hooks);

    private int CountOwned(JsonObject hooks) =>
        hooks.Select(p => p.Value).OfType<JsonArray>()
            .SelectMany(groups => groups.OfType<JsonObject>())
            .SelectMany(group => (group["hooks"] as JsonArray)?.OfType<JsonObject>() ?? [])
            .Count(Owns);

    private static (JsonObject Root, JsonObject Hooks, bool HadHooks) ParseSettings(byte[]? original)
    {
        JsonObject root;
        if (original is null) root = [];
        else
        {
            try
            {
                root = JsonNode.Parse(original) as JsonObject ?? throw new InvalidHookSettingsException("Settings root must be a JSON object.");
            }
            catch (JsonException)
            {
                throw new InvalidHookSettingsException("Settings file is not valid JSON.");
            }
        }
        var hadHooks = root.ContainsKey("hooks");
        var hooks = hadHooks
            ? root["hooks"] as JsonObject ?? throw new InvalidHookSettingsException("\"hooks\" must be an object.")
            : [];
        Validate(hooks);
        return (root, hooks, hadHooks);
    }

    private static void Validate(JsonObject hooks)
    {
        foreach (var (_, groupsNode) in hooks)
        {
            if (groupsNode is not JsonArray groups) throw new InvalidHookSettingsException("Each hook event must map to an array.");
            foreach (var groupNode in groups)
            {
                if (groupNode is not JsonObject group || group["hooks"] is not JsonArray entries)
                    throw new InvalidHookSettingsException("Each hook group must contain a \"hooks\" array.");
                if (group.ContainsKey("matcher") && !(group["matcher"] is JsonValue m && m.TryGetValue<string>(out _)))
                    throw new InvalidHookSettingsException("Hook matchers must be strings.");
                foreach (var entryNode in entries)
                {
                    if (entryNode is not JsonObject entry ||
                        entry["type"] is not JsonValue typeValue || !typeValue.TryGetValue<string>(out var type) || type.Length == 0)
                        throw new InvalidHookSettingsException("Each hook entry needs a non-empty \"type\".");
                    if (type == "command" && !(entry["command"] is JsonValue c && c.TryGetValue<string>(out _)))
                        throw new InvalidHookSettingsException("Command hooks need a string \"command\".");
                }
            }
        }
    }
}
