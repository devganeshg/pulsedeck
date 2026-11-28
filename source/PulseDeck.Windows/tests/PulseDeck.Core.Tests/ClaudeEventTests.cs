using PulseDeck.Core;
using static PulseDeck.Core.Tests.Fixtures;

namespace PulseDeck.Core.Tests;

public class ClaudeEventTests
{
    [Fact]
    public void ParsesMinimalPayload()
    {
        var e = ClaudeEvent.Parse(Utf8("""{"session_id":"abc","cwd":"C:\\work\\app","hook_event_name":"Stop"}"""));
        Assert.NotNull(e);
        Assert.Equal("abc", e.SessionId);
        Assert.Equal(@"C:\work\app", e.Cwd);
        Assert.Equal(ClaudeEventKind.Stop, e.Kind);
        Assert.Equal(new SessionIdentity("abc"), e.Identity);
    }

    [Theory]
    [InlineData("""{"cwd":"C:\\a","hook_event_name":"Stop"}""")]
    [InlineData("""{"session_id":"  ","cwd":"C:\\a","hook_event_name":"Stop"}""")]
    [InlineData("""{"session_id":"a","cwd":"","hook_event_name":"Stop"}""")]
    [InlineData("""{"session_id":"a","cwd":"C:\\a"}""")]
    [InlineData("""{"session_id":5,"cwd":"C:\\a","hook_event_name":"Stop"}""")]
    [InlineData("""{"session_id":"a","cwd":"C:\\a","hook_event_name":"Stop","pid":"12"}""")]
    [InlineData("""{"session_id":"a","cwd":"C:\\a","hook_event_name":"Stop","background_tasks":{}}""")]
    [InlineData("""[1,2]""")]
    [InlineData("""not json""")]
    public void RejectsMalformedPayloads(string json) => Assert.Null(ClaudeEvent.Parse(Utf8(json)));

    [Fact]
    public void UnknownKindIsNotActionable()
    {
        var e = ClaudeEvent.Parse(Utf8("""{"session_id":"a","cwd":"C:\\a","hook_event_name":"Future"}"""));
        Assert.Equal(ClaudeEventKind.Unknown, e!.Kind);
        Assert.False(e.IsActionable);
    }

    [Theory]
    [InlineData("permission_prompt", ClaudeNotificationType.PermissionPrompt)]
    [InlineData("idle_prompt", ClaudeNotificationType.IdlePrompt)]
    [InlineData("agent_needs_input", ClaudeNotificationType.AgentNeedsInput)]
    [InlineData("elicitation_dialog", ClaudeNotificationType.InputElicitation)]
    [InlineData("something_new", ClaudeNotificationType.Unknown)]
    public void MapsNotificationTypes(string raw, ClaudeNotificationType expected)
    {
        var e = ClaudeEvent.Parse(Utf8($$"""{"session_id":"a","cwd":"C:\\a","hook_event_name":"Notification","notification_type":"{{raw}}"}"""));
        Assert.Equal(expected, e!.NotificationType);
        Assert.Equal(expected != ClaudeNotificationType.Unknown, e.IsActionable);
    }

    [Fact]
    public void CountsBackgroundArraysWithoutRetainingContents()
    {
        var e = ClaudeEvent.Parse(Utf8("""{"session_id":"a","cwd":"C:\\a","hook_event_name":"Stop","background_tasks":[{"secret":"x"},{}],"session_crons":null,"prompt":"private"}"""));
        Assert.Equal(2, e!.BackgroundTaskCount);
        Assert.Null(e.SessionCronCount);
        Assert.True(e.HasActiveBackgroundWork);
    }

    [Fact]
    public void ChildIdentityUsesParentScope()
    {
        var e = ClaudeEvent.Parse(Utf8("""{"session_id":"child","cwd":"C:\\a","hook_event_name":"Stop","agent_id":"agent-1","parent_session_id":"root"}"""));
        Assert.Equal(new SessionIdentity("root", "agent-1"), e!.Identity);
    }
}
