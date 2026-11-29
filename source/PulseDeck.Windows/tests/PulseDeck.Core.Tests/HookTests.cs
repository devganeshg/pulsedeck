using System.Text;
using System.Text.Json.Nodes;
using PulseDeck.Core;
using static PulseDeck.Core.Tests.Fixtures;

namespace PulseDeck.Core.Tests;

public class HookConfigurationTests
{
    private static readonly string Helper = Path.Combine(Path.GetTempPath(), "PulseDeck", "pulsedeck-hook.exe");

    private static JsonObject Parse(byte[]? bytes) => (JsonObject)JsonNode.Parse(bytes!)!;

    [Fact]
    public void InstallIntoEmptySettingsAddsEveryEventOnce()
    {
        var config = new HookConfiguration(Helper);
        var change = config.Transform(null, HookOperation.Install);
        Assert.False(change.IsNoOp);
        Assert.Equal(HookConfiguration.Events.Count, change.OwnedCount);
        var hooks = (JsonObject)Parse(change.Bytes)["hooks"]!;
        foreach (var name in HookConfiguration.Events)
        {
            var entry = (JsonObject)hooks[name]![0]!["hooks"]![0]!;
            Assert.Equal("powershell", entry["shell"]!.GetValue<string>());
            Assert.True(entry["async"]!.GetValue<bool>());
        }
        Assert.Equal(".*", hooks["PermissionRequest"]![0]!["matcher"]!.GetValue<string>());
    }

    [Fact]
    public void InstallIsIdempotent()
    {
        var config = new HookConfiguration(Helper);
        var first = config.Transform(null, HookOperation.Install);
        var second = config.Transform(first.Bytes, HookOperation.Install);
        Assert.True(second.IsNoOp);
        Assert.Same(first.Bytes, second.Bytes);
    }

    [Fact]
    public void PreservesForeignHooksAndUnrelatedSettings()
    {
        var original = Utf8("""
        {"model":"opus","env":{"KEY":"value"},
         "hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo done"}]}],
                  "PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"lint"}]}]}}
        """);
        var config = new HookConfiguration(Helper);
        var installed = config.Transform(original, HookOperation.Install);
        var root = Parse(installed.Bytes);
        Assert.Equal("opus", root["model"]!.GetValue<string>());
        Assert.Equal("value", root["env"]!["KEY"]!.GetValue<string>());
        Assert.Equal("echo done", root["hooks"]!["Stop"]![0]!["hooks"]![0]!["command"]!.GetValue<string>());
        Assert.Equal("lint", root["hooks"]!["PreToolUse"]![0]!["hooks"]![0]!["command"]!.GetValue<string>());

        var removed = Parse(config.Transform(installed.Bytes, HookOperation.Uninstall).Bytes);
        Assert.True(JsonNode.DeepEquals(Parse(original), removed));
    }

    [Fact]
    public void MarkerInsideForeignCommandIsNotOwned()
    {
        var config = new HookConfiguration(Helper);
        var original = Utf8($$$"""{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo {{{ProductIdentity.OwnedMarker}}}"},{"type":"command","command":{{{System.Text.Json.JsonSerializer.Serialize(config.Command)}}},"args":["x"]}]}]}}""");
        var change = config.Transform(original, HookOperation.Uninstall);
        Assert.True(change.IsNoOp);
        Assert.Equal(0, change.OwnedCount);
    }

    [Fact]
    public void RemovesDuplicateOwnedEntriesAndRepairsWrongMatcher()
    {
        var config = new HookConfiguration(Helper);
        var owned = $$"""{"type":"command","command":{{System.Text.Json.JsonSerializer.Serialize(config.Command)}}}""";
        var original = Utf8($$$"""{"hooks":{"Stop":[{"hooks":[{{{owned}}},{{{owned}}}]}],"PostToolUse":[{"matcher":"Bash","hooks":[{{{owned}}},{"type":"command","command":"keep"}]}]}}""");
        var change = config.Transform(original, HookOperation.Install);
        Assert.Equal(HookConfiguration.Events.Count, change.OwnedCount);
        var hooks = (JsonObject)Parse(change.Bytes)["hooks"]!;
        Assert.Single(hooks["Stop"]![0]!["hooks"]!.AsArray());
        var postToolUse = hooks["PostToolUse"]!.AsArray();
        Assert.Equal("keep", postToolUse[0]!["hooks"]![0]!["command"]!.GetValue<string>());
        Assert.Equal(".*", postToolUse[1]!["matcher"]!.GetValue<string>());
    }

    [Theory]
    [InlineData("not json")]
    [InlineData("[]")]
    [InlineData("""{"hooks":[]}""")]
    [InlineData("""{"hooks":{"Stop":{}}}""")]
    [InlineData("""{"hooks":{"Stop":[{"matcher":1,"hooks":[]}]}}""")]
    [InlineData("""{"hooks":{"Stop":[{"hooks":[{"type":"command"}]}]}}""")]
    public void RejectsInvalidSettingsWithoutRewriting(string json) =>
        Assert.Throws<InvalidHookSettingsException>(() => new HookConfiguration(Helper).Transform(Utf8(json), HookOperation.Install));

    [Fact]
    public void QuotesApostrophesForPowerShell()
    {
        var path = Path.Combine(Path.GetTempPath(), "O'Brien", "pulsedeck-hook.exe");
        var config = new HookConfiguration(path);
        Assert.Equal($"& '{path.Replace("'", "''")}' {ProductIdentity.OwnedMarker}", config.Command);
    }

    [Fact]
    public void WritesReadableJsonWithoutHtmlEscaping()
    {
        var config = new HookConfiguration(Helper);
        var original = Utf8("""{"note":"Café ünïcode — keep me","hooks":{}}""");
        var text = Encoding.UTF8.GetString(config.Transform(original, HookOperation.Install).Bytes!);
        Assert.Contains("\"command\": \"& '", text);
        Assert.Contains("Café ünïcode — keep me", text);
        Assert.DoesNotContain("\\u00", text);
    }

    [Theory]
    [InlineData("relative\\pulsedeck-hook.exe")]
    [InlineData("")]
    public void RejectsUnsafeHelperPaths(string path) =>
        Assert.Throws<ArgumentException>(() => new HookConfiguration(path));

    [Fact]
    public void RejectsControlCharactersAndTypographicQuotes()
    {
        Assert.False(HookConfiguration.IsSafeHelperPath(Path.Combine(Path.GetTempPath(), "a\nb.exe")));
        Assert.False(HookConfiguration.IsSafeHelperPath(Path.Combine(Path.GetTempPath(), "a\u2019b.exe")));
        Assert.False(HookConfiguration.IsSafeHelperPath(Path.Combine(Path.GetTempPath(), "x", "..", "a.exe")));
    }
}

public class HookInstallerTests
{
    private static (HookInstaller Installer, string Settings, string Support) Create(TempDirectory dir)
    {
        var source = dir.File("source-hook.exe");
        File.WriteAllBytes(source, Encoding.UTF8.GetBytes("helper-v1"));
        var settings = Path.Combine(dir.Path, ".claude", "settings.json");
        var support = Path.Combine(dir.Path, "support");
        return (new HookInstaller(settings, support, source), settings, support);
    }

    [Fact]
    public void PreviewIsReadOnly()
    {
        using var dir = new TempDirectory();
        var (installer, settings, support) = Create(dir);
        var preview = installer.CreatePreview(HookOperation.Install);
        Assert.False(preview.IsNoOp);
        Assert.True(preview.HelperNeedsCopy);
        Assert.False(File.Exists(settings));
        Assert.False(Directory.Exists(support));
    }

    [Fact]
    public void ApplyInstallsHelperSettingsAndBackup()
    {
        using var dir = new TempDirectory();
        var (installer, settings, _) = Create(dir);
        Directory.CreateDirectory(Path.GetDirectoryName(settings)!);
        File.WriteAllText(settings, """{"model":"opus"}""");

        installer.Apply(installer.CreatePreview(HookOperation.Install));

        Assert.True(installer.Status().IsInstalled);
        Assert.Equal("helper-v1", File.ReadAllText(installer.InstalledHelperPath));
        Assert.Equal("""{"model":"opus"}""", File.ReadAllText(installer.BackupPath));
        Assert.True(installer.CreatePreview(HookOperation.Install).IsNoOp);
    }

    [Fact]
    public void ApplyRefusesWhenSettingsDrifted()
    {
        using var dir = new TempDirectory();
        var (installer, settings, _) = Create(dir);
        var preview = installer.CreatePreview(HookOperation.Install);
        Directory.CreateDirectory(Path.GetDirectoryName(settings)!);
        File.WriteAllText(settings, "{}");
        Assert.Throws<HookSettingsDriftException>(() => installer.Apply(preview));
        Assert.Equal("{}", File.ReadAllText(settings));
    }

    [Fact]
    public void UninstallRemovesOwnedEntriesAndRetainsHelper()
    {
        using var dir = new TempDirectory();
        var (installer, settings, _) = Create(dir);
        installer.Apply(installer.CreatePreview(HookOperation.Install));
        installer.Apply(installer.CreatePreview(HookOperation.Uninstall));
        Assert.Equal(0, installer.Status().OwnedCount);
        Assert.False(installer.Status().IsInstalled);
        Assert.True(File.Exists(installer.InstalledHelperPath));
        Assert.DoesNotContain(ProductIdentity.OwnedMarker, File.ReadAllText(settings));
    }

    [Fact]
    public void MissingHelperSourceFailsPreview()
    {
        using var dir = new TempDirectory();
        var installer = new HookInstaller(dir.File("settings.json"), dir.File("support"), dir.File("missing.exe"));
        Assert.Throws<FileNotFoundException>(() => installer.CreatePreview(HookOperation.Install));
    }
}
