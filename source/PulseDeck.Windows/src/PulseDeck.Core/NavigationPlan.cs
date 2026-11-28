using System.Text.RegularExpressions;

namespace PulseDeck.Core;

public sealed class UnsafeResumeException(string message) : Exception(message);

public static partial class NavigationPlan
{
    [GeneratedRegex("^[A-Za-z0-9][A-Za-z0-9_-]{0,255}$")]
    private static partial Regex SessionIdPattern();

    /// <summary>
    /// PowerShell command that resumes the root session. Every value is single-quoted; identifiers and
    /// paths that could break quoting are rejected rather than escaped heuristically.
    /// </summary>
    public static string ResumeCommand(SessionRecord record)
    {
        var id = record.Id.SessionId;
        if (!SessionIdPattern().IsMatch(id)) throw new UnsafeResumeException("Session ID is not safe to resume.");
        var cwd = record.Cwd;
        if (string.IsNullOrWhiteSpace(cwd) || !Path.IsPathFullyQualified(cwd) ||
            cwd.Any(c => char.IsControl(c) || c is '\u2018' or '\u2019' or '\u201A' or '\u201B'))
            throw new UnsafeResumeException("Working directory is not safe to resume.");
        return $"Set-Location -LiteralPath {Quote(cwd)}; claude --resume {Quote(id)}";
    }

    private static string Quote(string value) => "'" + value.Replace("'", "''") + "'";
}

/// <summary>Delivers at most one notification per wait transition (identity + StateChangedAt).</summary>
public sealed class NotificationDeduper
{
    public const int Capacity = 512;
    private readonly Dictionary<SessionIdentity, DateTimeOffset> _delivered = new();

    public bool ShouldDeliver(SessionRecord record) =>
        record.IsWaiting && !(_delivered.TryGetValue(record.Id, out var at) && at == record.StateChangedAt);

    public void RecordDelivered(SessionRecord record)
    {
        _delivered[record.Id] = record.StateChangedAt;
        if (_delivered.Count > Capacity)
        {
            foreach (var oldest in _delivered.OrderBy(p => p.Value).Take(_delivered.Count - Capacity).ToList())
                _delivered.Remove(oldest.Key);
        }
    }

    /// <summary>First load marks existing waits as seen so launch never floods notifications.</summary>
    public void Prime(IEnumerable<SessionRecord> records)
    {
        foreach (var record in records.Where(r => r.IsWaiting)) RecordDelivered(record);
    }

    public int Count => _delivered.Count;
}
