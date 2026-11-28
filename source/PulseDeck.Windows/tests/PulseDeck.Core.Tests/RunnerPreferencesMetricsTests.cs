using System.Text;
using PulseDeck.Core;
using static PulseDeck.Core.Tests.Fixtures;

namespace PulseDeck.Core.Tests;

public class HookRunnerTests
{
    private static MemoryStream Input(string json) => new(Encoding.UTF8.GetBytes(json));

    [Fact]
    public void AcceptsMarkerAndExplicitStateDirectoryOnly()
    {
        var dir = Path.Combine(Path.GetTempPath(), "state");
        Assert.Equal("default", HookRunner.StateDirectory([], "default"));
        Assert.Equal("default", HookRunner.StateDirectory([ProductIdentity.OwnedMarker], "default"));
        Assert.Equal(dir, HookRunner.StateDirectory(["--state-directory", dir, ProductIdentity.OwnedMarker], "default"));
        Assert.Null(HookRunner.StateDirectory([ProductIdentity.OwnedMarker, ProductIdentity.OwnedMarker], "default"));
        Assert.Null(HookRunner.StateDirectory(["--state-directory", "relative"], "default"));
        Assert.Null(HookRunner.StateDirectory(["--state-directory"], "default"));
        Assert.Null(HookRunner.StateDirectory(["--unknown"], "default"));
    }

    [Fact]
    public void RunUpdatesStore()
    {
        using var dir = new TempDirectory();
        HookRunner.Run([ProductIdentity.OwnedMarker], Input("""{"session_id":"s1","cwd":"C:\\work\\app","hook_event_name":"Stop"}"""),
            T0, dir.Path, SessionHost.WindowsTerminal);
        var record = Assert.Single(new SessionStore(dir.Path).Read());
        Assert.Equal(SessionState.WaitingForReply, record.State);
        Assert.Equal(SessionHost.WindowsTerminal, record.Host);
    }

    [Fact]
    public void MalformedOrOversizedInputDoesNothing()
    {
        using var dir = new TempDirectory();
        HookRunner.Run([], Input("{broken"), T0, dir.Path, null);
        HookRunner.Run([], new MemoryStream(new byte[HookRunner.MaximumInputBytes + 10]), T0, dir.Path, null);
        Assert.False(File.Exists(dir.File("sessions.json")));
    }

    [Fact]
    public void NeverEndingInputTimesOut()
    {
        using var dir = new TempDirectory();
        var started = DateTime.UtcNow;
        HookRunner.Run([], new BlockingStream(), T0, dir.Path, null, TimeSpan.FromMilliseconds(100));
        Assert.True(DateTime.UtcNow - started < TimeSpan.FromSeconds(5));
        Assert.False(File.Exists(dir.File("sessions.json")));
    }

    [Fact]
    public void DetectsHostFromEnvironment()
    {
        Assert.Equal(SessionHost.VisualStudioCode, HookRunner.HostFromEnvironment(n => n == "TERM_PROGRAM" ? "vscode" : null));
        Assert.Equal(SessionHost.WindowsTerminal, HookRunner.HostFromEnvironment(n => n == "WT_SESSION" ? "guid" : null));
        Assert.Null(HookRunner.HostFromEnvironment(_ => null));
    }

    private sealed class BlockingStream : Stream
    {
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => 0; set => throw new NotSupportedException(); }
        public override int Read(byte[] buffer, int offset, int count) { Thread.Sleep(Timeout.Infinite); return 0; }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}

public class PreferencesTests
{
    [Fact]
    public void DefaultsMatchMacBuild()
    {
        var p = new Preferences();
        Assert.Equal(0.90, p.InteractiveOpacity);
        Assert.Equal(0.35, p.ClickThroughOpacity);
        Assert.Equal(2, p.RefreshIntervalSeconds);
        Assert.False(p.NotificationsEnabled);
        Assert.Equal("Ctrl+Shift+M", p.Shortcut.ToString());
    }

    [Fact]
    public void SanitizeClampsAndRepairs()
    {
        var p = new Preferences
        {
            InteractiveOpacity = 5, ClickThroughOpacity = double.NaN, RefreshIntervalSeconds = 3,
            Shortcut = new Shortcut(0x4D, Control: false, Shift: true), WindowLeft = double.PositiveInfinity,
        }.Sanitized();
        Assert.Equal(1.0, p.InteractiveOpacity);
        Assert.Equal(0.35, p.ClickThroughOpacity);
        Assert.Equal(2, p.RefreshIntervalSeconds);
        Assert.True(p.Shortcut.IsValid);
        Assert.Null(p.WindowLeft);
        Assert.Equal(0.10, new Preferences { InteractiveOpacity = 0 }.Sanitized().InteractiveOpacity);
    }

    [Fact]
    public void SaveLoadRoundTripAndTolerateCorruption()
    {
        using var dir = new TempDirectory();
        var path = dir.File("settings.json");
        var p = new Preferences { Compact = true, RefreshIntervalSeconds = 5, WindowLeft = -120, Shortcut = new Shortcut(0x71, Alt: true, Control: false, Shift: false) };
        p.Save(path);
        Assert.Equal(p, Preferences.Load(path));

        File.WriteAllText(path, """{"compact":"yes","refreshIntervalSeconds":1,"shortcut":5}""");
        var partial = Preferences.Load(path);
        Assert.False(partial.Compact);
        Assert.Equal(1, partial.RefreshIntervalSeconds);
        Assert.Equal(new Shortcut(), partial.Shortcut);

        File.WriteAllText(path, "garbage");
        Assert.Equal(new Preferences(), Preferences.Load(path));
    }
}

public class MetricMathTests
{
    [Fact]
    public void CpuPercentUsesKernelIncludingIdle()
    {
        var previous = new SystemTimes(Idle: 1000, Kernel: 1500, User: 500);
        var current = new SystemTimes(Idle: 1600, Kernel: 2300, User: 900);
        // idle 600, kernel 800 (200 busy), user 400 → busy 600 / total 1200.
        Assert.Equal(50, MetricMath.CpuPercent(previous, current));
    }

    [Fact]
    public void CpuPercentRejectsResetAndEmptyIntervals()
    {
        var sample = new SystemTimes(10, 20, 30);
        Assert.Null(MetricMath.CpuPercent(sample, sample));
        Assert.Null(MetricMath.CpuPercent(sample, new SystemTimes(5, 20, 30)));
        Assert.Null(MetricMath.CpuPercent(new SystemTimes(0, 0, 0), new SystemTimes(100, 50, 0)));
    }

    [Fact]
    public void MemoryAndThresholds()
    {
        var reading = MetricMath.Memory(16_000_000_000, 4_000_000_000)!.Value;
        Assert.Equal(12_000_000_000UL, reading.UsedBytes);
        Assert.Equal(75, reading.Percent);
        Assert.Equal(0UL, MetricMath.Memory(10, 20)!.Value.UsedBytes);
        Assert.Null(MetricMath.Memory(0, 0));
        Assert.Equal(UtilizationLevel.Normal, MetricMath.Level(59.9));
        Assert.Equal(UtilizationLevel.Warning, MetricMath.Level(60));
        Assert.Equal(UtilizationLevel.Critical, MetricMath.Level(85));
        Assert.Equal("12.0", MetricMath.FormatGigabytes(12_000_000_000));
    }
}

public class NavigationAndPresentationTests
{
    private static SessionRecord Waiting(string id = "session-1", string cwd = @"C:\work\project", string? agent = null) =>
        SessionRecord.From(ClaudeEvent.Create(id, cwd, ClaudeEventKind.Stop, agentId: agent, parentSessionId: agent is null ? null : id),
            SessionState.WaitingForReply, T0);

    [Fact]
    public void ResumeCommandQuotesEveryValue()
    {
        var cwd = Path.Combine(Path.GetTempPath(), "it's; $(rm)");
        Assert.Equal($"Set-Location -LiteralPath '{cwd.Replace("'", "''")}'; claude --resume 'session-1'",
            NavigationPlan.ResumeCommand(Waiting(cwd: cwd)));
    }

    [Theory]
    [InlineData("")]
    [InlineData("-x")]
    [InlineData("a;evil")]
    [InlineData("a b")]
    [InlineData("unicode.invalid")]
    public void ResumeRejectsUnsafeSessionIds(string id) =>
        Assert.Throws<UnsafeResumeException>(() => NavigationPlan.ResumeCommand(Waiting(id: id, cwd: Path.GetTempPath())));

    [Fact]
    public void ResumeRejectsRelativeOrControlPaths()
    {
        Assert.Throws<UnsafeResumeException>(() => NavigationPlan.ResumeCommand(Waiting(cwd: "relative")));
        Assert.Throws<UnsafeResumeException>(() => NavigationPlan.ResumeCommand(Waiting(cwd: Path.Combine(Path.GetTempPath(), "a\nb"))));
    }

    [Fact]
    public void PresentationLabelsAndContext()
    {
        var record = Waiting() with { Host = SessionHost.VisualStudioCode };
        Assert.Equal("project", SessionPresentation.Project(record));
        Assert.Equal("project", SessionPresentation.Project(Waiting(cwd: "/home/me/project/")));
        Assert.Equal("VS Code · Waiting for reply", SessionPresentation.Context(record));
        Assert.Equal("Waiting for reply", SessionPresentation.Context(Waiting()));
        Assert.Equal("project · session-", SessionPresentation.Label(record, [record]));
        var a = Waiting(id: "abcdefgh-1");
        var b = Waiting(id: "abcdefgh-2");
        Assert.Equal("project · abcdefgh-1", SessionPresentation.Label(a, [a, b]));
        Assert.Contains("child a1", SessionPresentation.Label(Waiting(agent: "a1"), []));
        Assert.Equal("5m", SessionPresentation.Age(record, T0.AddMinutes(5)));
    }

    [Fact]
    public void DeduperNotifiesOncePerTransition()
    {
        var deduper = new NotificationDeduper();
        var record = Waiting();
        Assert.True(deduper.ShouldDeliver(record));
        deduper.RecordDelivered(record);
        Assert.False(deduper.ShouldDeliver(record));
        Assert.True(deduper.ShouldDeliver(record with { StateChangedAt = T0.AddSeconds(1) }));
        Assert.False(deduper.ShouldDeliver(record with { State = SessionState.Running }));

        var primed = new NotificationDeduper();
        primed.Prime([record]);
        Assert.False(primed.ShouldDeliver(record));

        for (var i = 0; i < 600; i++) deduper.RecordDelivered(Waiting(id: $"s{i}") with { StateChangedAt = T0.AddSeconds(i) });
        Assert.Equal(NotificationDeduper.Capacity, deduper.Count);
    }
}
