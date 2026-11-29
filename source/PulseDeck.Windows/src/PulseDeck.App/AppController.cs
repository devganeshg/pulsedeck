using System.IO;
using System.Windows;
using System.Windows.Threading;
using PulseDeck.Core;

namespace PulseDeck.App;

/// <summary>Owns the overlay, tray, hotkey, sampling loop and session store for the app's lifetime.</summary>
internal sealed class AppController : IDisposable
{
    private readonly string _preferencesPath = Path.Combine(ProductIdentity.DefaultPreferencesDirectory, "settings.json");
    private readonly OverlayViewModel _model = new();
    private readonly OverlayWindow _overlay;
    private readonly TrayIcon _tray = new();
    private readonly DispatcherTimer _timer = new();
    private readonly DispatcherTimer _placementSave = new() { Interval = TimeSpan.FromMilliseconds(500) };
    private readonly NotificationDeduper _deduper = new();
    private readonly HookInstaller _installer =
        new(helperSource: Path.Combine(AppContext.BaseDirectory, ProductIdentity.HelperFileName));
    private readonly OverlayPictureStore _picture = new();
    private SessionStore? _store;
    private GlobalHotKey? _hotKey;
    private FileSystemWatcher? _watcher;
    private SettingsWindow? _settings;
    private Preferences _preferences;
    private SystemTimes? _previousCpu;
    private bool _sampling;
    private bool _primed;

    public AppController()
    {
        _preferences = Preferences.Load(_preferencesPath);
        _overlay = new OverlayWindow(_model);
        _overlay.CompactToggled += () => Apply(_preferences with { Compact = !_preferences.Compact });
        _overlay.SettingsRequested += ShowSettings;
        _overlay.ClearAllRequested += ClearAll;
        _overlay.ResumeRequested += CopyResume;
        _overlay.CopyPathRequested += record => CopyText(record.Cwd, "Folder path copied.");
        _overlay.LocationChanged += (_, _) => { _placementSave.Stop(); _placementSave.Start(); };
        _placementSave.Tick += (_, _) => { _placementSave.Stop(); SavePlacement(); };

        _tray.ToggleVisibility += ToggleVisibility;
        _tray.ToggleClickThrough += () => Apply(_preferences with { ClickThrough = !_preferences.ClickThrough });
        _tray.ToggleCompact += () => Apply(_preferences with { Compact = !_preferences.Compact });
        _tray.OpenSettings += ShowSettings;
        _tray.Quit += () => Application.Current.Shutdown();

        _timer.Tick += async (_, _) => await TickAsync();
        _picture.Changed += RefreshPicture;
        RefreshPicture();
        SystemEvents_DisplaySettingsChanged();
        Microsoft.Win32.SystemEvents.DisplaySettingsChanged += (_, _) => _overlay.Dispatcher.Invoke(SystemEvents_DisplaySettingsChanged);
    }

    public void Start()
    {
        PlaceOverlay();
        _overlay.Show();
        _hotKey = new GlobalHotKey(_overlay.Handle);
        _hotKey.Pressed += () => Apply(_preferences with { ClickThrough = !_preferences.ClickThrough });
        if (!_hotKey.Register(_preferences.Shortcut))
            _tray.Notify("PulseDeck", $"{_preferences.Shortcut} is used by another app. Use the tray icon to toggle click-through.");

        try
        {
            _store = new SessionStore();
            _watcher = new FileSystemWatcher(_store.Directory, "sessions.json")
            {
                NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size,
                EnableRaisingEvents = true,
            };
            _watcher.Changed += (_, _) => _overlay.Dispatcher.InvokeAsync(() => _ = TickAsync(sessionsOnly: true));
            _watcher.Renamed += (_, _) => _overlay.Dispatcher.InvokeAsync(() => _ = TickAsync(sessionsOnly: true));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            _model.SessionError = $"Session store unavailable: {e.Message}";
        }

        Apply(_preferences);
        _ = TickAsync();
        _timer.Start();
    }

    private void Apply(Preferences next)
    {
        _preferences = next.Sanitized();
        _model.Compact = _preferences.Compact;
        _model.ClickThrough = _preferences.ClickThrough;
        _overlay.ApplyClickThrough(_preferences.ClickThrough);
        _overlay.Opacity = _preferences.ClickThrough ? _preferences.ClickThroughOpacity : _preferences.InteractiveOpacity;
        _timer.Interval = TimeSpan.FromSeconds(_preferences.RefreshIntervalSeconds);
        _tray.Update(_overlay.IsVisible, _preferences.ClickThrough, _preferences.Compact, _model.WaitingCount);
        try { _preferences.Save(_preferencesPath); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { _model.Status = $"Preferences not saved: {e.Message}"; }
    }

    private async Task TickAsync(bool sessionsOnly = false)
    {
        if (_sampling) return;
        _sampling = true;
        try
        {
            var store = _store;
            var now = DateTimeOffset.UtcNow;
            var result = await Task.Run(() =>
            {
                var cpu = sessionsOnly ? null : NativeMethods.ReadSystemTimes();
                var memory = sessionsOnly ? null : NativeMethods.ReadMemory();
                IReadOnlyList<SessionRecord>? records = null;
                string? error = null;
                try { records = store?.Refresh(now); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { error = e.Message; }
                return (cpu, memory, records, error);
            });

            if (!sessionsOnly)
            {
                if (result.cpu is { } cpu)
                {
                    if (_previousCpu is { } previous) _model.Cpu = MetricMath.CpuPercent(previous, cpu);
                    _previousCpu = cpu;
                }
                else _model.Cpu = null;
                _model.Memory = result.memory;
            }

            if (result.error is not null)
                _model.SessionError = $"Session store unavailable: {result.error}";
            else if (result.records is { } records)
            {
                _model.SessionError = null;
                var waiting = SessionPresentation.Waiting(records);
                _model.SetWaiting(waiting, now);
                NotifyNewWaits(waiting);
            }
            _tray.Update(_overlay.IsVisible, _preferences.ClickThrough, _preferences.Compact, _model.WaitingCount);
        }
        finally
        {
            _sampling = false;
        }
    }

    private void NotifyNewWaits(IReadOnlyList<SessionRecord> waiting)
    {
        // Waits that already existed at launch are not announced.
        if (!_primed) { _deduper.Prime(waiting); _primed = true; return; }
        foreach (var record in waiting.Where(_deduper.ShouldDeliver))
        {
            _deduper.RecordDelivered(record);
            if (_preferences.NotificationsEnabled)
                _tray.Notify(ProductIdentity.AppName, $"{SessionPresentation.Project(record)} · {SessionPresentation.Reason(record)}");
        }
    }

    private void ClearAll()
    {
        if (_store is null || _model.ShownWaits.Count == 0) return;
        try
        {
            var removed = _store.ClearWaiting(_model.ShownWaits, DateTimeOffset.UtcNow);
            _model.Status = removed == 1 ? "Cleared 1 wait." : $"Cleared {removed} waits.";
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            _model.Status = $"Clear all failed: {e.Message}";
        }
        _ = TickAsync(sessionsOnly: true);
    }

    private void CopyResume(SessionRecord record)
    {
        try { CopyText(NavigationPlan.ResumeCommand(record), "Resume command copied. Paste it into PowerShell."); }
        catch (UnsafeResumeException e) { _model.Status = e.Message; }
    }

    private void CopyText(string text, string status)
    {
        try
        {
            Clipboard.SetText(text);
            _model.Status = status;
        }
        catch (System.Runtime.InteropServices.COMException)
        {
            _model.Status = "Clipboard is busy; try again.";
        }
    }

    private void RefreshPicture() => _model.HeaderPicture = _picture.LoadCustom() ?? OverlayViewModel.Logo;

    private void ShowSettings()
    {
        if (_settings is { IsLoaded: true })
        {
            _settings.Activate();
            return;
        }
        _settings = new SettingsWindow(_installer, _picture, () => _preferences, Apply);
        _settings.Closed += (_, _) => _settings = null;
        _settings.Show();
        _settings.Activate();
    }

    private void ToggleVisibility()
    {
        if (_overlay.IsVisible) _overlay.Hide();
        else
        {
            _overlay.Show();
            // Showing the overlay from the tray also recovers from click-through.
            if (_preferences.ClickThrough) Apply(_preferences with { ClickThrough = false });
        }
        _tray.Update(_overlay.IsVisible, _preferences.ClickThrough, _preferences.Compact, _model.WaitingCount);
    }

    private void PlaceOverlay()
    {
        var work = SystemParameters.WorkArea;
        _overlay.Left = _preferences.WindowLeft ?? work.Right - 340;
        _overlay.Top = _preferences.WindowTop ?? work.Top + 20;
        SystemEvents_DisplaySettingsChanged();
    }

    /// <summary>Keeps the title area reachable after display or resolution changes.</summary>
    private void SystemEvents_DisplaySettingsChanged()
    {
        var left = SystemParameters.VirtualScreenLeft;
        var top = SystemParameters.VirtualScreenTop;
        var right = left + SystemParameters.VirtualScreenWidth;
        var bottom = top + SystemParameters.VirtualScreenHeight;
        var width = double.IsNaN(_overlay.ActualWidth) || _overlay.ActualWidth <= 0 ? 320 : _overlay.ActualWidth;
        if (double.IsNaN(_overlay.Left) || _overlay.Left < left || _overlay.Left + 60 > right)
            _overlay.Left = Math.Clamp(double.IsNaN(_overlay.Left) ? right - width - 20 : _overlay.Left, left, Math.Max(left, right - width));
        if (double.IsNaN(_overlay.Top) || _overlay.Top < top || _overlay.Top + 30 > bottom)
            _overlay.Top = Math.Clamp(double.IsNaN(_overlay.Top) ? top + 20 : _overlay.Top, top, Math.Max(top, bottom - 40));
    }

    private void SavePlacement()
    {
        _preferences = _preferences with { WindowLeft = _overlay.Left, WindowTop = _overlay.Top };
        try { _preferences.Save(_preferencesPath); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { _model.Status = $"Placement not saved: {e.Message}"; }
    }

    public void Dispose()
    {
        _timer.Stop();
        SavePlacement();
        _watcher?.Dispose();
        _hotKey?.Dispose();
        _tray.Dispose();
        _settings?.Close();
        _overlay.Close();
    }
}
