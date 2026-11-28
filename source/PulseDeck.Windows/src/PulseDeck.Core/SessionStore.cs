using System.Diagnostics;
using System.Text.Json;

namespace PulseDeck.Core;

public sealed class SessionStoreLockTimeoutException() : IOException("Session store is busy.");
public sealed class CorruptSessionStateException() : IOException("Session state is corrupt.");
public sealed class UnsupportedSessionStateException(int version) : IOException($"Unsupported session state version {version}.");
public sealed class SessionStateTooLargeException() : IOException("Session state exceeds the size limit.");

/// <summary>
/// Cross-process session store under %LOCALAPPDATA%\PulseDeck. Every operation holds an exclusive lock
/// file, writes atomically, and never follows links. Plain reads do not perform age-based cleanup.
/// </summary>
public sealed class SessionStore
{
    public const int MaximumStateBytes = 10 * 1_048_576;
    public static readonly TimeSpan LockBudget = TimeSpan.FromMilliseconds(500);
    public static readonly TimeSpan EndedRetention = TimeSpan.FromDays(1);
    public static readonly TimeSpan UnknownRetention = TimeSpan.FromDays(7);

    private const string StateFile = "sessions.json";
    private const string LockFile = ".sessions.lock";
    private const string CorruptMarker = "sessions.corrupt.json";

    private readonly Func<int, SessionLiveness> _processLiveness;

    public string Directory { get; }

    public SessionStore(string? directory = null, Func<int, SessionLiveness>? processLiveness = null)
    {
        Directory = Path.GetFullPath(directory ?? ProductIdentity.DefaultStateDirectory);
        _processLiveness = processLiveness ?? LocalProcessLiveness;
        PrepareDirectory();
    }

    public IReadOnlyList<SessionRecord> Read() => Transaction(Load);

    /// <summary>Only explicit local metadata can establish host/PID; payload host, PID and TTY are not trusted.</summary>
    public void Update(ClaudeEvent e, DateTimeOffset at, SessionHost? host = null)
    {
        if (!e.IsActionable) return;
        Transaction(() =>
        {
            var (records, _) = LoadRecovering();
            var projected = e with { Host = host, ProcessId = null, Tty = null };
            var reducer = new SessionReducer(records);
            reducer.Apply(projected, at);
            Persist(Cleaned(reducer.Records, at));
            return 0;
        });
    }

    /// <summary>App refresh may clean up; persists only when retention or recovery changed something.</summary>
    public IReadOnlyList<SessionRecord> Refresh(DateTimeOffset at) => Transaction(() =>
    {
        var (loaded, recovered) = LoadRecovering();
        var records = Ordered(Cleaned(loaded, at));
        if (recovered || !records.SequenceEqual(loaded)) Persist(records);
        return records;
    });

    /// <summary>
    /// Removes only waits the user was shown that are still the same wait (identity and StateChangedAt),
    /// so a session that resumed between the snapshot and the click is never dropped.
    /// </summary>
    public int ClearWaiting(IEnumerable<SessionRecord> shown, DateTimeOffset at)
    {
        var targets = new Dictionary<SessionIdentity, DateTimeOffset>();
        foreach (var record in shown) targets.TryAdd(record.Id, record.StateChangedAt);
        if (targets.Count == 0) return 0;
        return Transaction(() =>
        {
            var (loaded, recovered) = LoadRecovering();
            var kept = loaded.Where(r => !(r.IsWaiting && targets.TryGetValue(r.Id, out var t) && t == r.StateChangedAt)).ToList();
            var removed = loaded.Count - kept.Count;
            if (removed > 0 || recovered) Persist(Ordered(Cleaned(kept, at)));
            return removed;
        });
    }

    /// <summary>A caller must first validate that the PID belongs to its session.</summary>
    public static SessionLiveness LocalProcessLiveness(int pid)
    {
        if (pid <= 0) return SessionLiveness.Unknown;
        try
        {
            using var process = Process.GetProcessById(pid);
            return process.HasExited ? SessionLiveness.ConfirmedDead : SessionLiveness.Alive;
        }
        catch (ArgumentException) { return SessionLiveness.ConfirmedDead; }
        catch (Exception) { return SessionLiveness.Unknown; }
    }

    private List<SessionRecord> Cleaned(IEnumerable<SessionRecord> records, DateTimeOffset at)
    {
        var result = new List<SessionRecord>();
        foreach (var original in records)
        {
            var record = original with { };
            if (record.Liveness is not (SessionLiveness.Ended or SessionLiveness.ConfirmedDead))
            {
                var status = record.ProcessId is > 0 ? _processLiveness(record.ProcessId.Value) : SessionLiveness.Unknown;
                var next = status is SessionLiveness.Alive or SessionLiveness.ConfirmedDead ? status : SessionLiveness.Unknown;
                if (next != record.Liveness)
                {
                    record.Liveness = next;
                    record.LivenessChangedAt = next == SessionLiveness.Unknown ? null : at;
                }
            }
            switch (record.Liveness)
            {
                case SessionLiveness.Alive:
                    result.Add(record);
                    break;
                case SessionLiveness.Ended:
                case SessionLiveness.ConfirmedDead:
                    record.LivenessChangedAt ??= at;
                    if (at - record.LivenessChangedAt.Value < EndedRetention) result.Add(record);
                    break;
                default:
                    if (at - record.LastActivityAt < UnknownRetention) result.Add(record);
                    break;
            }
        }
        return result;
    }

    private T Transaction<T>(Func<T> body)
    {
        PrepareDirectory();
        var lockPath = Path.Combine(Directory, LockFile);
        AtomicFile.RequireNotReparsePoint(lockPath);
        var deadline = Stopwatch.StartNew();
        FileStream? handle = null;
        while (handle is null)
        {
            try
            {
                handle = new FileStream(lockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
            }
            catch (IOException) when (deadline.Elapsed < LockBudget)
            {
                Thread.Sleep(1);
            }
            catch (IOException)
            {
                throw new SessionStoreLockTimeoutException();
            }
        }
        using (handle)
        {
            AtomicFile.RequireNotReparsePoint(Path.Combine(Directory, CorruptMarker));
            return body();
        }
    }

    private List<SessionRecord> Load()
    {
        var path = Path.Combine(Directory, StateFile);
        AtomicFile.RequireNotReparsePoint(path);
        if (!File.Exists(path)) return [];
        var length = new FileInfo(path).Length;
        if (length > MaximumStateBytes) throw new SessionStateTooLargeException();
        var bytes = File.ReadAllBytes(path);
        if (bytes.Length > MaximumStateBytes) throw new SessionStateTooLargeException();

        int version;
        try
        {
            using var document = JsonDocument.Parse(bytes);
            if (document.RootElement.ValueKind != JsonValueKind.Object ||
                !document.RootElement.TryGetProperty("version", out var v) || !v.TryGetInt32(out version))
                throw new CorruptSessionStateException();
        }
        catch (JsonException) { throw new CorruptSessionStateException(); }
        if (version != 1) throw new UnsupportedSessionStateException(version);

        SessionEnvelope? envelope;
        try { envelope = JsonSerializer.Deserialize(bytes, CoreJsonContext.Default.SessionEnvelope); }
        catch (JsonException) { throw new CorruptSessionStateException(); }
        var records = envelope?.Records;
        if (records is null || records.Any(r => r is null || string.IsNullOrEmpty(r.Id.SessionId) ||
                                                string.IsNullOrEmpty(r.SessionId) || string.IsNullOrEmpty(r.Cwd)) ||
            records.Select(r => r.Id).Distinct().Count() != records.Count)
            throw new CorruptSessionStateException();
        return Ordered(records);
    }

    private (List<SessionRecord> Records, bool Recovered) LoadRecovering()
    {
        try { return (Load(), false); }
        catch (CorruptSessionStateException)
        {
            // Corrupt bytes may contain prompts or tool output. Keep only a fixed, redacted marker.
            try
            {
                using var marker = new FileStream(Path.Combine(Directory, CorruptMarker), FileMode.CreateNew, FileAccess.Write, FileShare.None);
                marker.Write("{\"version\":1,\"reason\":\"corrupt-state\",\"rawBytesOmitted\":true}\n"u8);
                marker.Flush(flushToDisk: true);
            }
            catch (IOException) when (File.Exists(Path.Combine(Directory, CorruptMarker))) { }
            return ([], true);
        }
    }

    private void Persist(List<SessionRecord> records)
    {
        var bytes = JsonSerializer.SerializeToUtf8Bytes(new SessionEnvelope(1, Ordered(records)), CoreJsonContext.Default.SessionEnvelope);
        if (bytes.Length > MaximumStateBytes) throw new SessionStateTooLargeException();
        var path = Path.Combine(Directory, StateFile);
        AtomicFile.RequireNotReparsePoint(path);
        AtomicFile.Write(path, bytes);
    }

    private static List<SessionRecord> Ordered(IEnumerable<SessionRecord> records) =>
        records.OrderBy(r => r.Id.SessionId, StringComparer.Ordinal)
            .ThenBy(r => r.Id.AgentId is null ? 0 : 1)
            .ThenBy(r => r.Id.AgentId ?? "", StringComparer.Ordinal)
            .ToList();

    private void PrepareDirectory()
    {
        System.IO.Directory.CreateDirectory(Directory);
        AtomicFile.RequireNotReparsePoint(Directory);
    }
}
