using System.Text.Json;

namespace PulseDeck.Core;

public enum ClaudeEventKind
{
    UserPromptSubmit, SessionStart, PostToolUse, PostToolUseFailure,
    PermissionRequest, Notification, Stop, SessionEnd, Unknown,
}

public enum ClaudeNotificationType { PermissionPrompt, IdlePrompt, AgentNeedsInput, InputElicitation, Unknown }

/// <summary>
/// Minimal hook projection. Raw messages, prompts, tool data and unknown fields are never retained.
/// </summary>
public sealed record ClaudeEvent
{
    public required string SessionId { get; init; }
    public required string Cwd { get; init; }
    public required ClaudeEventKind Kind { get; init; }
    public ClaudeNotificationType? NotificationType { get; init; }
    public string? AgentId { get; init; }
    public string? ParentSessionId { get; init; }
    public string? ParentAgentId { get; init; }
    public int? ProcessId { get; init; }
    public SessionHost? Host { get; init; }
    public string? Tty { get; init; }
    public int? BackgroundTaskCount { get; init; }
    public int? SessionCronCount { get; init; }

    public SessionIdentity Identity =>
        new(AgentId is null ? SessionId : (ParentSessionId ?? SessionId), AgentId);

    /// <summary>Nonempty arrays conservatively count opaque or paused background work.</summary>
    public bool HasActiveBackgroundWork => (BackgroundTaskCount ?? 0) > 0 || (SessionCronCount ?? 0) > 0;

    /// <summary>True when the event changes session state; unknown kinds and notification types are ignored.</summary>
    public bool IsActionable =>
        Kind != ClaudeEventKind.Unknown &&
        (Kind != ClaudeEventKind.Notification ||
         (NotificationType is not null && NotificationType != ClaudeNotificationType.Unknown));

    public static ClaudeEvent Create(string sessionId, string cwd, ClaudeEventKind kind,
        ClaudeNotificationType? notificationType = null, string? agentId = null, string? parentSessionId = null,
        string? parentAgentId = null, int? processId = null, SessionHost? host = null, string? tty = null,
        int? backgroundTaskCount = null, int? sessionCronCount = null) => new()
    {
        SessionId = sessionId,
        Cwd = cwd,
        Kind = kind,
        NotificationType = notificationType,
        AgentId = NonEmpty(agentId),
        ParentSessionId = NonEmpty(parentSessionId),
        ParentAgentId = NonEmpty(parentAgentId),
        ProcessId = processId is > 0 ? processId : null,
        Host = host,
        Tty = NonEmpty(tty),
        BackgroundTaskCount = backgroundTaskCount is null ? null : Math.Max(0, backgroundTaskCount.Value),
        SessionCronCount = sessionCronCount is null ? null : Math.Max(0, sessionCronCount.Value),
    };

    /// <summary>Returns null for malformed payloads, missing required identifiers, or wrong field types.</summary>
    public static ClaudeEvent? Parse(ReadOnlyMemory<byte> json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;

            var sessionId = Required(root, "session_id");
            var cwd = Required(root, "cwd");
            var kindName = Required(root, "hook_event_name");
            if (sessionId is null || cwd is null || kindName is null) return null;

            var notification = OptionalString(root, "notification_type", out var ok1);
            var agent = OptionalString(root, "agent_id", out var ok2);
            var parentSession = OptionalString(root, "parent_session_id", out var ok3);
            var parentAgent = OptionalString(root, "parent_agent_id", out var ok4);
            var host = OptionalString(root, "host", out var ok5);
            var tty = OptionalString(root, "tty", out var ok6);
            var pid = OptionalInt(root, "pid", out var ok7);
            var tasks = ArrayCount(root, "background_tasks", out var ok8);
            var crons = ArrayCount(root, "session_crons", out var ok9);
            if (!(ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && ok7 && ok8 && ok9)) return null;

            return Create(sessionId, cwd, KindFrom(kindName),
                notification is null ? null : NotificationFrom(notification),
                agent, parentSession, parentAgent, pid, HostFrom(host), tty, tasks, crons);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private static ClaudeEventKind KindFrom(string name) => name switch
    {
        "UserPromptSubmit" => ClaudeEventKind.UserPromptSubmit,
        "SessionStart" => ClaudeEventKind.SessionStart,
        "PostToolUse" => ClaudeEventKind.PostToolUse,
        "PostToolUseFailure" => ClaudeEventKind.PostToolUseFailure,
        "PermissionRequest" => ClaudeEventKind.PermissionRequest,
        "Notification" => ClaudeEventKind.Notification,
        "Stop" => ClaudeEventKind.Stop,
        "SessionEnd" => ClaudeEventKind.SessionEnd,
        _ => ClaudeEventKind.Unknown,
    };

    private static ClaudeNotificationType NotificationFrom(string name) => name switch
    {
        "permission_prompt" => ClaudeNotificationType.PermissionPrompt,
        "idle_prompt" => ClaudeNotificationType.IdlePrompt,
        "agent_needs_input" => ClaudeNotificationType.AgentNeedsInput,
        "input_elicitation" or "elicitation_dialog" => ClaudeNotificationType.InputElicitation,
        _ => ClaudeNotificationType.Unknown,
    };

    private static SessionHost? HostFrom(string? name) => name switch
    {
        "vscode" => SessionHost.VisualStudioCode,
        "terminal" => SessionHost.Terminal,
        "windows-terminal" => SessionHost.WindowsTerminal,
        _ => null,
    };

    private static string? Required(JsonElement root, string name) =>
        root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? NonEmpty(value.GetString())
            : null;

    private static string? OptionalString(JsonElement root, string name, out bool ok)
    {
        ok = true;
        if (!root.TryGetProperty(name, out var value) || value.ValueKind == JsonValueKind.Null) return null;
        if (value.ValueKind != JsonValueKind.String) { ok = false; return null; }
        return value.GetString();
    }

    private static int? OptionalInt(JsonElement root, string name, out bool ok)
    {
        ok = true;
        if (!root.TryGetProperty(name, out var value) || value.ValueKind == JsonValueKind.Null) return null;
        if (value.ValueKind != JsonValueKind.Number || !value.TryGetInt32(out var number)) { ok = false; return null; }
        return number;
    }

    /// <summary>Only the array length is read; no element is deserialized or stored.</summary>
    private static int? ArrayCount(JsonElement root, string name, out bool ok)
    {
        ok = true;
        if (!root.TryGetProperty(name, out var value) || value.ValueKind == JsonValueKind.Null) return null;
        if (value.ValueKind != JsonValueKind.Array) { ok = false; return null; }
        return value.GetArrayLength();
    }

    private static string? NonEmpty(string? value) => string.IsNullOrWhiteSpace(value) ? null : value;
}
