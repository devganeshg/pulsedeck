namespace PulseDeck.Core;

public static class SessionPresentation
{
    public static IReadOnlyList<SessionRecord> Waiting(IEnumerable<SessionRecord> records) =>
        new SessionReducer(records).WaitingRecords;

    public static string Project(SessionRecord record)
    {
        var trimmed = record.Cwd.TrimEnd('\\', '/');
        var separator = trimmed.LastIndexOfAny(['\\', '/']);
        var name = separator >= 0 ? trimmed[(separator + 1)..] : trimmed;
        return string.IsNullOrEmpty(name) ? record.Cwd : name;
    }

    public static string Reason(SessionRecord record) =>
        record.State == SessionState.WaitingForPermission ? "Permission required" : "Waiting for reply";

    public static string Context(SessionRecord record)
    {
        var host = record.Host switch
        {
            SessionHost.VisualStudioCode => "VS Code",
            SessionHost.Terminal => "Terminal",
            SessionHost.WindowsTerminal => "Windows Terminal",
            _ => null,
        };
        return host is null ? Reason(record) : $"{host} · {Reason(record)}";
    }

    /// <summary>Disambiguates duplicate project names with the session ID, plus the child agent when present.</summary>
    public static string Label(SessionRecord record, IReadOnlyList<SessionRecord> among)
    {
        var shortId = Prefix(record.Id.SessionId);
        var collides = among.Any(r => r.Id != record.Id && Prefix(r.Id.SessionId) == shortId && r.Id.SessionId != record.Id.SessionId);
        var scope = collides ? record.Id.SessionId : shortId;
        return $"{Project(record)} · {scope}" + (record.Id.AgentId is { } agent ? $" · child {agent}" : "");
    }

    public static string Tooltip(SessionRecord record) =>
        record.Cwd + "\nSession " + record.Id.SessionId + (record.Id.AgentId is { } agent ? $"\nChild {agent}" : "");

    public static string Age(SessionRecord record, DateTimeOffset now)
    {
        var elapsed = now - record.StateChangedAt;
        if (elapsed < TimeSpan.FromMinutes(1)) return "now";
        if (elapsed < TimeSpan.FromHours(1)) return $"{(int)elapsed.TotalMinutes}m";
        if (elapsed < TimeSpan.FromDays(1)) return $"{(int)elapsed.TotalHours}h";
        return $"{(int)elapsed.TotalDays}d";
    }

    private static string Prefix(string id) => id.Length <= 8 ? id : id[..8];
}
