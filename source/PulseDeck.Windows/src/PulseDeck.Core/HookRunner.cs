namespace PulseDeck.Core;

/// <summary>
/// Hook helper logic: read one bounded payload from stdin, update local state, and return.
/// Never prints, blocks, prompts, or launches anything, and never reports failure to Claude Code.
/// </summary>
public static class HookRunner
{
    public const int MaximumInputBytes = 1_048_576;
    public static readonly TimeSpan InputTimeout = TimeSpan.FromMilliseconds(750);

    /// <summary>
    /// Accepts only the ownership marker and an explicit absolute --state-directory override (tests and
    /// diagnostics). Any other argument returns null so a malformed command does nothing.
    /// </summary>
    public static string? StateDirectory(IReadOnlyList<string> args, string defaultDirectory)
    {
        var directory = defaultDirectory;
        bool sawMarker = false, sawDirectory = false;
        for (var i = 0; i < args.Count; i++)
        {
            switch (args[i])
            {
                case ProductIdentity.OwnedMarker:
                    if (sawMarker) return null;
                    sawMarker = true;
                    break;
                case "--state-directory":
                    if (sawDirectory || i + 1 >= args.Count) return null;
                    var path = args[++i];
                    if (!Path.IsPathFullyQualified(path) || Path.GetPathRoot(path) == path) return null;
                    directory = path;
                    sawDirectory = true;
                    break;
                default:
                    return null;
            }
        }
        return directory;
    }

    public static ClaudeEvent? ReadEvent(Stream input, TimeSpan timeout)
    {
        var read = Task.Run(() =>
        {
            var buffer = new MemoryStream();
            var chunk = new byte[8192];
            int count;
            while ((count = input.Read(chunk, 0, chunk.Length)) > 0)
            {
                buffer.Write(chunk, 0, count);
                if (buffer.Length > MaximumInputBytes) return null;
            }
            return buffer.ToArray();
        });
        if (!read.Wait(timeout) || read.Result is not { } bytes) return null;
        return ClaudeEvent.Parse(bytes);
    }

    public static SessionHost? HostFromEnvironment(Func<string, string?> variable)
    {
        if (string.Equals(variable("TERM_PROGRAM"), "vscode", StringComparison.OrdinalIgnoreCase)) return SessionHost.VisualStudioCode;
        if (!string.IsNullOrEmpty(variable("WT_SESSION"))) return SessionHost.WindowsTerminal;
        return null;
    }

    public static void Run(IReadOnlyList<string> args, Stream input, DateTimeOffset now, string defaultDirectory,
        SessionHost? host, TimeSpan? timeout = null)
    {
        try
        {
            if (StateDirectory(args, defaultDirectory) is not { } directory) return;
            if (ReadEvent(input, timeout ?? InputTimeout) is not { IsActionable: true } e) return;
            new SessionStore(directory).Update(e, now, host);
        }
        catch (Exception)
        {
            // Best effort by design: Claude Code must never be blocked or shown helper errors.
        }
    }
}
