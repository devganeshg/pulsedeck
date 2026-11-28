using System.Text;
using PulseDeck.Core;

namespace PulseDeck.Core.Tests;

internal sealed class TempDirectory : IDisposable
{
    public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "pulsedeck-tests-" + Guid.NewGuid().ToString("N"));

    public TempDirectory() => Directory.CreateDirectory(Path);

    public string File(string name) => System.IO.Path.Combine(Path, name);

    public void Dispose()
    {
        try { Directory.Delete(Path, recursive: true); } catch (IOException) { }
    }
}

internal static class Fixtures
{
    public static readonly DateTimeOffset T0 = new(2026, 1, 1, 12, 0, 0, TimeSpan.Zero);

    public static ClaudeEvent Event(ClaudeEventKind kind, string session = "session-1", string cwd = @"C:\work\project",
        ClaudeNotificationType? notification = null, string? agent = null, string? parent = null, int? tasks = null) =>
        ClaudeEvent.Create(session, cwd, kind, notification, agent, parent, backgroundTaskCount: tasks);

    public static byte[] Utf8(string text) => Encoding.UTF8.GetBytes(text);
}
