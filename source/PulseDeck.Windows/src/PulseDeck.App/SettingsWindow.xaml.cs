using System.Windows;
using System.Windows.Controls;
using PulseDeck.Core;

namespace PulseDeck.App;

public partial class SettingsWindow : Window
{
    private readonly HookInstaller _installer;
    private readonly OverlayPictureStore _picture;
    private readonly Func<Preferences> _current;
    private readonly Action<Preferences> _apply;
    private HookPreview? _pending;
    private bool _loading;

    internal SettingsWindow(HookInstaller installer, OverlayPictureStore picture, Func<Preferences> current, Action<Preferences> apply)
    {
        InitializeComponent();
        _installer = installer;
        _picture = picture;
        _current = current;
        _apply = apply;
        Load();
        RefreshHookStatus();
        RefreshPicture();
        _picture.Changed += RefreshPicture;
        Closed += (_, _) => _picture.Changed -= RefreshPicture;
    }

    private void RefreshPicture()
    {
        PicturePreview.ImageSource = _picture.LoadCustom() ?? OverlayViewModel.Logo;
        ResetPicture.IsEnabled = _picture.IsCustom;
    }

    private void ShowPictureError(string? message)
    {
        PictureError.Text = message ?? "";
        PictureError.Visibility = message is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private void ChoosePicture_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.OpenFileDialog
        {
            Title = "Choose overlay picture",
            Filter = "Images|*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.tif;*.tiff;*.ico;*.heic;*.webp|All files|*.*",
            CheckFileExists = true,
        };
        if (dialog.ShowDialog(this) != true) return;
        try
        {
            _picture.SetPicture(dialog.FileName);
            ShowPictureError(null);
        }
        catch (Exception ex) when (ex is OverlayPictureException or IOException or UnauthorizedAccessException)
        {
            ShowPictureError(ex.Message);
        }
    }

    private void ResetPicture_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            _picture.Reset();
            ShowPictureError(null);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            ShowPictureError(ex.Message);
        }
    }

    private void Load()
    {
        _loading = true;
        var p = _current();
        InteractiveOpacity.Value = p.InteractiveOpacity;
        ClickThroughOpacity.Value = p.ClickThroughOpacity;
        RefreshInterval.SelectedItem = RefreshInterval.Items.OfType<ComboBoxItem>()
            .FirstOrDefault(i => double.Parse((string)i.Tag, System.Globalization.CultureInfo.InvariantCulture) == p.RefreshIntervalSeconds);
        Notifications.IsChecked = p.NotificationsEnabled;
        ShortcutText.Text = p.Shortcut.ToString();
        StartWithWindows.IsChecked = StartupRegistration.IsEnabled();
        _loading = false;
    }

    private void Preference_Changed(object sender, RoutedEventArgs e)
    {
        if (_loading || !IsInitialized) return;
        var interval = RefreshInterval.SelectedItem is ComboBoxItem { Tag: string tag }
            ? double.Parse(tag, System.Globalization.CultureInfo.InvariantCulture)
            : 2;
        _apply(_current() with
        {
            InteractiveOpacity = InteractiveOpacity.Value,
            ClickThroughOpacity = ClickThroughOpacity.Value,
            RefreshIntervalSeconds = interval,
            NotificationsEnabled = Notifications.IsChecked == true,
        });
    }

    private void StartWithWindows_Click(object sender, RoutedEventArgs e)
    {
        try { StartupRegistration.Set(StartWithWindows.IsChecked == true); }
        catch (Exception ex) when (ex is UnauthorizedAccessException or System.Security.SecurityException or IOException)
        {
            MessageBox.Show(this, ex.Message, "PulseDeck", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        StartWithWindows.IsChecked = StartupRegistration.IsEnabled();
    }

    private void RefreshHookStatus()
    {
        var status = _installer.Status();
        HookStatus.Text = status switch
        {
            { Error: { } error } => $"Cannot read Claude settings: {error}",
            { IsInstalled: true } => $"Installed ({status.OwnedCount} hook entries). Settings: {_installer.SettingsPath}",
            { OwnedCount: > 0 } => $"Partially installed ({status.OwnedCount} entries{(status.HelperPresent ? "" : ", helper missing")}). Preview install to repair.",
            _ => "Not installed. Claude sessions will not appear until hooks are installed.",
        };
    }

    private void PreviewInstall_Click(object sender, RoutedEventArgs e) => ShowPreview(HookOperation.Install);
    private void PreviewUninstall_Click(object sender, RoutedEventArgs e) => ShowPreview(HookOperation.Uninstall);

    private void ShowPreview(HookOperation operation)
    {
        try
        {
            _pending = _installer.CreatePreview(operation);
            var summary = operation == HookOperation.Install
                ? $"Install preview for {_installer.SettingsPath}\n" +
                  (_pending.HelperNeedsCopy ? $"Helper will be copied to {_installer.InstalledHelperPath}\n" : "") +
                  (_pending.IsNoOp ? "Settings already contain the PulseDeck hooks; no settings change is needed.\n" : "") +
                  "Claude Code must be restarted (or run /hooks) to load changes.\n"
                : $"Uninstall preview for {_installer.SettingsPath}\n" +
                  (_pending.IsNoOp ? "No PulseDeck hook entries found; nothing to remove.\n" : "Only PulseDeck-owned entries will be removed.\n");
            PreviewText.Text = summary + "\n--- Proposed settings ---\n" + _pending.ProposedText;
            var actionable = !_pending.IsNoOp || _pending.HelperNeedsCopy;
            Confirm.IsEnabled = actionable;
            Cancel.IsEnabled = true;
            if (!actionable) _pending = null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidHookSettingsException or ArgumentException)
        {
            _pending = null;
            Confirm.IsEnabled = false;
            Cancel.IsEnabled = false;
            PreviewText.Text = $"Preview failed: {ex.Message}\n\nYour Claude settings were not changed.";
        }
    }

    private void Confirm_Click(object sender, RoutedEventArgs e)
    {
        if (_pending is not { } preview) return;
        try
        {
            _installer.Apply(preview);
            PreviewText.Text = preview.Operation == HookOperation.Install
                ? "Hooks installed. Restart Claude Code or run /hooks to activate them."
                : "PulseDeck hooks removed. The helper executable was left in place.";
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidHookSettingsException)
        {
            PreviewText.Text = $"Not applied: {ex.Message}";
        }
        _pending = null;
        Confirm.IsEnabled = false;
        Cancel.IsEnabled = false;
        RefreshHookStatus();
    }

    private void Cancel_Click(object sender, RoutedEventArgs e)
    {
        _pending = null;
        Confirm.IsEnabled = false;
        Cancel.IsEnabled = false;
        PreviewText.Text = "Preview discarded. Nothing was changed.";
    }
}
