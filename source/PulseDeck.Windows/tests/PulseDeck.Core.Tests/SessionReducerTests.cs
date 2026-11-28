using PulseDeck.Core;
using static PulseDeck.Core.Tests.Fixtures;

namespace PulseDeck.Core.Tests;

public class SessionReducerTests
{
    [Theory]
    [InlineData(ClaudeEventKind.UserPromptSubmit, SessionState.Running)]
    [InlineData(ClaudeEventKind.SessionStart, SessionState.Running)]
    [InlineData(ClaudeEventKind.PostToolUse, SessionState.Running)]
    [InlineData(ClaudeEventKind.PermissionRequest, SessionState.WaitingForPermission)]
    [InlineData(ClaudeEventKind.Stop, SessionState.WaitingForReply)]
    public void MapsEventsToStates(ClaudeEventKind kind, SessionState expected)
    {
        var reducer = new SessionReducer();
        reducer.Apply(Event(kind), T0);
        Assert.Equal(expected, reducer.Records.Single().State);
    }

    [Fact]
    public void StopWithBackgroundWorkKeepsRunning()
    {
        var reducer = new SessionReducer();
        reducer.Apply(Event(ClaudeEventKind.Stop, tasks: 1), T0);
        Assert.Equal(SessionState.Running, reducer.Records.Single().State);
    }

    [Fact]
    public void PermissionThenToolCompletionResumes()
    {
        var reducer = new SessionReducer();
        reducer.Apply(Event(ClaudeEventKind.Notification, notification: ClaudeNotificationType.PermissionPrompt), T0);
        Assert.Single(reducer.WaitingRecords);
        reducer.Apply(Event(ClaudeEventKind.PostToolUse), T0.AddSeconds(1));
        Assert.Empty(reducer.WaitingRecords);
    }

    [Fact]
    public void DuplicateWaitKeepsOriginalTransitionTime()
    {
        var reducer = new SessionReducer();
        reducer.Apply(Event(ClaudeEventKind.Stop), T0);
        reducer.Apply(Event(ClaudeEventKind.Notification, notification: ClaudeNotificationType.IdlePrompt), T0.AddMinutes(1));
        var record = reducer.Records.Single();
        Assert.Equal(T0, record.StateChangedAt);
        Assert.Equal(T0.AddMinutes(1), record.LastActivityAt);
    }

    [Fact]
    public void OutOfOrderEventsAreIgnored()
    {
        var reducer = new SessionReducer();
        reducer.Apply(Event(ClaudeEventKind.Stop), T0.AddSeconds(10));
        reducer.Apply(Event(ClaudeEventKind.UserPromptSubmit), T0);
        Assert.Equal(SessionState.WaitingForReply, reducer.Records.Single().State);
    }

    [Fact]
    public void RootEndEndsChildrenButChildEndDoesNotEndRoot()
    {
        var reducer = new SessionReducer();
        reducer.Apply(Event(ClaudeEventKind.Stop, session: "root"), T0);
        reducer.Apply(Event(ClaudeEventKind.Stop, session: "child", agent: "a1", parent: "root"), T0);
        reducer.Apply(Event(ClaudeEventKind.SessionEnd, session: "child", agent: "a1", parent: "root"), T0.AddSeconds(1));
        Assert.Equal(SessionLiveness.Unknown, reducer.Records.Single(r => r.Id.AgentId is null).Liveness);

        reducer.Apply(Event(ClaudeEventKind.Stop, session: "child", agent: "a2", parent: "root"), T0.AddSeconds(2));
        reducer.Apply(Event(ClaudeEventKind.SessionEnd, session: "root"), T0.AddSeconds(3));
        Assert.All(reducer.Records, r => Assert.Equal(SessionLiveness.Ended, r.Liveness));
        Assert.Empty(reducer.WaitingRecords);
    }

    [Fact]
    public void ActivityAfterEndRevivesSession()
    {
        var reducer = new SessionReducer();
        reducer.Apply(Event(ClaudeEventKind.SessionEnd), T0);
        reducer.Apply(Event(ClaudeEventKind.Stop), T0.AddSeconds(1));
        var record = reducer.Records.Single();
        Assert.Equal(SessionLiveness.Unknown, record.Liveness);
        Assert.True(record.IsWaiting);
    }

    [Fact]
    public void WaitingOrderPutsPermissionFirstThenNewest()
    {
        var reducer = new SessionReducer();
        reducer.Apply(Event(ClaudeEventKind.Stop, session: "old"), T0);
        reducer.Apply(Event(ClaudeEventKind.Stop, session: "new"), T0.AddMinutes(5));
        reducer.Apply(Event(ClaudeEventKind.PermissionRequest, session: "perm"), T0.AddMinutes(1));
        reducer.Apply(Event(ClaudeEventKind.UserPromptSubmit, session: "busy"), T0);
        Assert.Equal(["perm", "new", "old"], reducer.WaitingRecords.Select(r => r.Id.SessionId));
    }
}
