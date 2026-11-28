namespace PulseDeck.Core;

/// <summary>Value-only state machine. No clocks, process probes, persistence, notifications or UI side effects.</summary>
public sealed class SessionReducer
{
    private readonly Dictionary<SessionIdentity, SessionRecord> _records;

    public SessionReducer(IEnumerable<SessionRecord>? records = null)
    {
        _records = new Dictionary<SessionIdentity, SessionRecord>();
        foreach (var record in records ?? [])
            _records[record.Id] = record with { };
    }

    public IReadOnlyCollection<SessionRecord> Records => _records.Values;

    public void Apply(ClaudeEvent e, DateTimeOffset at)
    {
        SessionState? next;
        switch (e.Kind)
        {
            case ClaudeEventKind.UserPromptSubmit:
            case ClaudeEventKind.SessionStart:
            case ClaudeEventKind.PostToolUse:
            case ClaudeEventKind.PostToolUseFailure:
                next = SessionState.Running;
                break;
            case ClaudeEventKind.PermissionRequest:
                next = SessionState.WaitingForPermission;
                break;
            case ClaudeEventKind.Notification:
                switch (e.NotificationType)
                {
                    case ClaudeNotificationType.PermissionPrompt: next = SessionState.WaitingForPermission; break;
                    case ClaudeNotificationType.IdlePrompt:
                    case ClaudeNotificationType.AgentNeedsInput:
                    case ClaudeNotificationType.InputElicitation: next = SessionState.WaitingForReply; break;
                    default: return;
                }
                break;
            case ClaudeEventKind.Stop:
                next = e.HasActiveBackgroundWork ? SessionState.Running : SessionState.WaitingForReply;
                break;
            case ClaudeEventKind.SessionEnd:
                next = null;
                break;
            default:
                return;
        }

        _records.TryGetValue(e.Identity, out var previous);
        // Out-of-order events never move a record backwards in time.
        if (previous is not null && at < previous.LastActivityAt) return;

        var record = previous is null ? SessionRecord.From(e, next ?? SessionState.Running, at) : previous with { };
        record.SessionId = e.SessionId;
        record.ParentSessionId = e.ParentSessionId ?? record.ParentSessionId;
        record.ParentAgentId = e.ParentAgentId ?? record.ParentAgentId;
        record.Cwd = e.Cwd;
        record.Host = e.Host ?? record.Host;
        record.ProcessId = e.ProcessId ?? record.ProcessId;
        record.Tty = e.Tty ?? record.Tty;
        record.LastActivityAt = at;

        var wasFinished = record.Liveness is SessionLiveness.Ended or SessionLiveness.ConfirmedDead;
        if (next is { } state)
        {
            if (record.State != state || wasFinished)
            {
                record.State = state;
                record.StateChangedAt = at;
            }
            // Hook activity cannot establish process liveness, but it supersedes an old end.
            if (wasFinished)
            {
                record.Liveness = SessionLiveness.Unknown;
                record.LivenessChangedAt = null;
            }
        }
        else if (record.Liveness != SessionLiveness.Ended)
        {
            record.Liveness = SessionLiveness.Ended;
            record.LivenessChangedAt = at;
        }
        _records[e.Identity] = record;

        if (e.Kind == ClaudeEventKind.SessionEnd && e.AgentId is null)
        {
            foreach (var (id, child) in _records.ToList())
            {
                if (id.SessionId == e.SessionId && id.AgentId is not null &&
                    child.LastActivityAt <= at && child.Liveness != SessionLiveness.Ended)
                {
                    _records[id] = child with { Liveness = SessionLiveness.Ended, LivenessChangedAt = at };
                }
            }
        }
    }

    /// <summary>Actionable-only ordering: permission first, newest wait first, then stable identity order.</summary>
    public IReadOnlyList<SessionRecord> WaitingRecords =>
        _records.Values.Where(r => r.IsWaiting).Order(WaitingComparer.Instance).ToList();

    private sealed class WaitingComparer : IComparer<SessionRecord>
    {
        public static readonly WaitingComparer Instance = new();

        public int Compare(SessionRecord? x, SessionRecord? y)
        {
            if (x is null || y is null) return 0;
            if (x.State != y.State)
            {
                if (x.State == SessionState.WaitingForPermission) return -1;
                if (y.State == SessionState.WaitingForPermission) return 1;
            }
            var time = y.StateChangedAt.CompareTo(x.StateChangedAt);
            if (time != 0) return time;
            var session = string.CompareOrdinal(x.Id.SessionId, y.Id.SessionId);
            if (session != 0) return session;
            return (x.Id.AgentId, y.Id.AgentId) switch
            {
                (null, null) => 0,
                (null, _) => -1,
                (_, null) => 1,
                var (a, b) => string.CompareOrdinal(a, b),
            };
        }
    }
}
