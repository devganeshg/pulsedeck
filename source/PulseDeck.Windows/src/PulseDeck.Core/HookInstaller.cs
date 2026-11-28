using System.Text;

namespace PulseDeck.Core;

public sealed class HookSettingsDriftException() : IOException("Claude settings changed since the preview. Create a new preview.");

public sealed record HookPreview(
    HookOperation Operation,
    byte[]? OriginalBytes,
    byte[]? ProposedBytes,
    bool IsNoOp,
    int OwnedCount,
    bool HelperNeedsCopy)
{
    public string ProposedText => ProposedBytes is null ? "(no settings file)" : Encoding.UTF8.GetString(ProposedBytes);
}

public sealed record HookStatus(bool SettingsInstalled, bool HelperPresent, int OwnedCount, string? Error)
{
    public bool IsInstalled => SettingsInstalled && HelperPresent;
}

/// <summary>
/// Explicit preview → confirm installer. Nothing is written until <see cref="Apply"/> is called with a
/// preview whose original settings bytes still match the file on disk.
/// </summary>
public sealed class HookInstaller
{
    public const int MaximumSettingsBytes = 4 * 1_048_576;

    private readonly string _settingsPath;
    private readonly string _supportDirectory;
    private readonly string? _helperSource;

    public HookInstaller(string? settingsPath = null, string? supportDirectory = null, string? helperSource = null)
    {
        _settingsPath = Path.GetFullPath(settingsPath ?? ProductIdentity.DefaultClaudeSettingsPath);
        _supportDirectory = Path.GetFullPath(supportDirectory ?? ProductIdentity.DefaultStateDirectory);
        _helperSource = helperSource is null ? null : Path.GetFullPath(helperSource);
    }

    public string SettingsPath => _settingsPath;
    public string InstalledHelperPath => Path.Combine(_supportDirectory, ProductIdentity.HelperFileName);
    public string BackupPath => Path.Combine(_supportDirectory, "settings.last-backup.json");

    public HookStatus Status()
    {
        try
        {
            var settings = ReadSettings();
            var configuration = new HookConfiguration(InstalledHelperPath);
            var installed = configuration.Transform(settings, HookOperation.Install).IsNoOp;
            return new HookStatus(installed, File.Exists(InstalledHelperPath), configuration.CountOwned(settings), null);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidHookSettingsException or ArgumentException)
        {
            return new HookStatus(false, File.Exists(InstalledHelperPath), 0, e.Message);
        }
    }

    public HookPreview CreatePreview(HookOperation operation)
    {
        var original = ReadSettings();
        var change = new HookConfiguration(InstalledHelperPath).Transform(original, operation);
        var needsCopy = operation == HookOperation.Install && HelperDiffers();
        return new HookPreview(operation, original, change.Bytes, change.IsNoOp, change.OwnedCount, needsCopy);
    }

    public void Apply(HookPreview preview)
    {
        var current = ReadSettings();
        if (!SameBytes(current, preview.OriginalBytes)) throw new HookSettingsDriftException();

        if (preview.Operation == HookOperation.Install && preview.HelperNeedsCopy) CopyHelper();
        if (preview.IsNoOp || preview.ProposedBytes is null) return;

        Directory.CreateDirectory(_supportDirectory);
        AtomicFile.RequireNotReparsePoint(_supportDirectory);
        if (preview.OriginalBytes is not null)
        {
            AtomicFile.RequireNotReparsePoint(BackupPath);
            AtomicFile.Write(BackupPath, preview.OriginalBytes);
        }

        var settingsDirectory = Path.GetDirectoryName(_settingsPath)!;
        Directory.CreateDirectory(settingsDirectory);
        AtomicFile.RequireNotReparsePoint(_settingsPath);
        // Compare immediately before replacing to narrow the race with other settings writers.
        if (!SameBytes(ReadSettings(), preview.OriginalBytes)) throw new HookSettingsDriftException();
        AtomicFile.Write(_settingsPath, preview.ProposedBytes);
    }

    private byte[]? ReadSettings()
    {
        AtomicFile.RequireNotReparsePoint(_settingsPath);
        if (!File.Exists(_settingsPath)) return null;
        if (new FileInfo(_settingsPath).Length > MaximumSettingsBytes) throw new IOException("Claude settings file is too large.");
        return File.ReadAllBytes(_settingsPath);
    }

    private bool HelperDiffers()
    {
        if (_helperSource is null || !File.Exists(_helperSource))
            throw new FileNotFoundException($"{ProductIdentity.HelperFileName} was not found next to PulseDeck.", _helperSource);
        if (!File.Exists(InstalledHelperPath)) return true;
        return !File.ReadAllBytes(_helperSource).AsSpan().SequenceEqual(File.ReadAllBytes(InstalledHelperPath));
    }

    private void CopyHelper()
    {
        if (_helperSource is null || !File.Exists(_helperSource))
            throw new FileNotFoundException($"{ProductIdentity.HelperFileName} was not found next to PulseDeck.", _helperSource);
        Directory.CreateDirectory(_supportDirectory);
        AtomicFile.RequireNotReparsePoint(_supportDirectory);
        AtomicFile.RequireNotReparsePoint(InstalledHelperPath);
        AtomicFile.Write(InstalledHelperPath, File.ReadAllBytes(_helperSource));
    }

    private static bool SameBytes(byte[]? a, byte[]? b) =>
        a is null ? b is null : b is not null && a.AsSpan().SequenceEqual(b);
}
