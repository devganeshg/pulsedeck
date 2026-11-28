using System.Text.Json.Serialization;

namespace PulseDeck.Core;

/// <summary>Structural identity; never groups sessions by project basename.</summary>
public readonly record struct SessionIdentity(string SessionId, string? AgentId = null);

public enum SessionState { Running, WaitingForPermission, WaitingForReply }

public enum SessionLiveness { Unknown, Alive, ConfirmedDead, Ended }

/// <summary>Allowlisted host identity, never a raw window title or command-derived label.</summary>
public enum SessionHost { VisualStudioCode, Terminal, WindowsTerminal }

public sealed record SessionRecord
{
    public SessionIdentity Id { get; set; }
    public string SessionId { get; set; } = "";
    public string? AgentId { get; set; }
    public string? ParentSessionId { get; set; }
    public string? ParentAgentId { get; set; }
    public string Cwd { get; set; } = "";
    public SessionState State { get; set; }
    public DateTimeOffset StateChangedAt { get; set; }
    public DateTimeOffset LastActivityAt { get; set; }
    public SessionHost? Host { get; set; }
    public int? ProcessId { get; set; }
    public string? Tty { get; set; }
    public SessionLiveness Liveness { get; set; }
    public DateTimeOffset? LivenessChangedAt { get; set; }

    [JsonIgnore]
    public bool IsWaiting =>
        Liveness != SessionLiveness.Ended && Liveness != SessionLiveness.ConfirmedDead && State != SessionState.Running;

    public static SessionRecord From(ClaudeEvent e, SessionState state, DateTimeOffset at) => new()
    {
        Id = e.Identity,
        SessionId = e.SessionId,
        AgentId = e.AgentId,
        ParentSessionId = e.ParentSessionId,
        ParentAgentId = e.ParentAgentId,
        Cwd = e.Cwd,
        State = state,
        StateChangedAt = at,
        LastActivityAt = at,
        Host = e.Host,
        ProcessId = e.ProcessId,
        Tty = e.Tty,
        Liveness = SessionLiveness.Unknown,
    };
}
