using PulseDeck.Core;
using static PulseDeck.Core.Tests.Fixtures;

namespace PulseDeck.Core.Tests;

public class SessionStoreTests
{
    [Fact]
    public void UpdateThenReadRoundTrips()
    {
        using var dir = new TempDirectory();
        var store = new SessionStore(dir.Path);
        store.Update(Event(ClaudeEventKind.Stop), T0, SessionHost.VisualStudioCode);
        var record = Assert.Single(store.Read());
        Assert.Equal(SessionState.WaitingForReply, record.State);
        Assert.Equal(SessionHost.VisualStudioCode, record.Host);
        Assert.Equal(T0, record.StateChangedAt);
    }

    [Fact]
    public void PayloadHostAndPidAreNotTrusted()
    {
        using var dir = new TempDirectory();
        var store = new SessionStore(dir.Path, _ => SessionLiveness.Alive);
        store.Update(Event(ClaudeEventKind.Stop) with { Host = SessionHost.Terminal, ProcessId = 42 }, T0);
        var record = Assert.Single(store.Read());
        Assert.Null(record.Host);
        Assert.Null(record.ProcessId);
    }

    [Fact]
    public void ClearWaitingRemovesOnlyTheShownSnapshot()
    {
        using var dir = new TempDirectory();
        var store = new SessionStore(dir.Path);
        store.Update(Event(ClaudeEventKind.Stop, session: "a"), T0);
        store.Update(Event(ClaudeEventKind.Stop, session: "b"), T0);
        var shown = SessionPresentation.Waiting(store.Read());

        // "b" resumed and waited again after the snapshot: a new wait must survive Clear all.
        store.Update(Event(ClaudeEventKind.UserPromptSubmit, session: "b"), T0.AddSeconds(1));
        store.Update(Event(ClaudeEventKind.Stop, session: "b"), T0.AddSeconds(2));

        Assert.Equal(1, store.ClearWaiting(shown, T0.AddSeconds(3)));
        var remaining = Assert.Single(store.Read());
        Assert.Equal("b", remaining.Id.SessionId);

        store.Update(Event(ClaudeEventKind.UserPromptSubmit, session: "a"), T0.AddSeconds(4));
        store.Update(Event(ClaudeEventKind.Stop, session: "a"), T0.AddSeconds(5));
        Assert.Contains(SessionPresentation.Waiting(store.Read()), r => r.Id.SessionId == "a");
    }

    [Fact]
    public void ClearWaitingKeepsSessionThatResumedSinceSnapshot()
    {
        using var dir = new TempDirectory();
        var store = new SessionStore(dir.Path);
        store.Update(Event(ClaudeEventKind.Stop), T0);
        var shown = SessionPresentation.Waiting(store.Read());
        store.Update(Event(ClaudeEventKind.UserPromptSubmit), T0.AddSeconds(1));
        Assert.Equal(0, store.ClearWaiting(shown, T0.AddSeconds(2)));
        Assert.Single(store.Read());
    }

    [Fact]
    public void RefreshAppliesRetention()
    {
        using var dir = new TempDirectory();
        var store = new SessionStore(dir.Path);
        store.Update(Event(ClaudeEventKind.Stop, session: "ended"), T0);
        store.Update(Event(ClaudeEventKind.SessionEnd, session: "ended"), T0);
        store.Update(Event(ClaudeEventKind.Stop, session: "idle"), T0);

        Assert.Equal(2, store.Refresh(T0.AddHours(23)).Count);
        Assert.Equal(["idle"], store.Refresh(T0.AddDays(1)).Select(r => r.Id.SessionId));
        Assert.Empty(store.Refresh(T0.AddDays(7)));
    }

    [Fact]
    public void PlainReadDoesNotCleanUp()
    {
        using var dir = new TempDirectory();
        var store = new SessionStore(dir.Path);
        store.Update(Event(ClaudeEventKind.Stop), T0);
        var before = File.ReadAllBytes(dir.File("sessions.json"));
        Assert.Single(store.Read());
        Assert.Equal(before, File.ReadAllBytes(dir.File("sessions.json")));
    }

    [Fact]
    public void CorruptStateIsRecoveredWithoutCopyingRawBytes()
    {
        using var dir = new TempDirectory();
        File.WriteAllText(dir.File("sessions.json"), "{\"version\":1,\"records\":[{\"secret prompt\"");
        var store = new SessionStore(dir.Path);
        Assert.Throws<CorruptSessionStateException>(() => store.Read());
        Assert.Empty(store.Refresh(T0));
        var marker = File.ReadAllText(dir.File("sessions.corrupt.json"));
        Assert.DoesNotContain("secret", marker);
        Assert.Contains("rawBytesOmitted", marker);
    }

    [Fact]
    public void UnsupportedVersionIsNotOverwritten()
    {
        using var dir = new TempDirectory();
        File.WriteAllText(dir.File("sessions.json"), "{\"version\":2,\"records\":[]}");
        var store = new SessionStore(dir.Path);
        Assert.Throws<UnsupportedSessionStateException>(() => store.Refresh(T0));
        Assert.Contains("\"version\":2", File.ReadAllText(dir.File("sessions.json")));
    }

    [Fact]
    public void DuplicateIdentitiesAreCorrupt()
    {
        using var dir = new TempDirectory();
        var record = """{"id":{"sessionId":"a"},"sessionId":"a","cwd":"C:\\a","state":"waitingForReply","stateChangedAt":"2026-01-01T00:00:00Z","lastActivityAt":"2026-01-01T00:00:00Z","liveness":"unknown"}""";
        File.WriteAllText(dir.File("sessions.json"), $"{{\"version\":1,\"records\":[{record},{record}]}}");
        Assert.Throws<CorruptSessionStateException>(() => new SessionStore(dir.Path).Read());
    }

    [Fact]
    public void HeldLockTimesOut()
    {
        using var dir = new TempDirectory();
        var store = new SessionStore(dir.Path);
        using var held = new FileStream(dir.File(".sessions.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        Assert.Throws<SessionStoreLockTimeoutException>(() => store.Read());
    }

    [Fact]
    public void UnknownEventsDoNotCreateState()
    {
        using var dir = new TempDirectory();
        var store = new SessionStore(dir.Path);
        store.Update(Event(ClaudeEventKind.Unknown), T0);
        store.Update(Event(ClaudeEventKind.Notification, notification: ClaudeNotificationType.Unknown), T0);
        Assert.False(File.Exists(dir.File("sessions.json")));
    }
}
