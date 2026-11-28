using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using PulseDeck.Core;

namespace PulseDeck.App;

public partial class OverlayWindow : Window
{
    internal event Action? CompactToggled;
    internal event Action? SettingsRequested;
    internal event Action? ClearAllRequested;
    internal event Action<SessionRecord>? ResumeRequested;
    internal event Action<SessionRecord>? CopyPathRequested;

    internal OverlayWindow(OverlayViewModel model)
    {
        InitializeComponent();
        DataContext = model;
    }

    internal nint Handle => new WindowInteropHelper(this).EnsureHandle();

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        // Tool window: hidden from Alt+Tab. No-activate: clicking the overlay never steals focus.
        NativeMethods.SetExtendedStyle(Handle, NativeMethods.WS_EX_TOOLWINDOW | NativeMethods.WS_EX_NOACTIVATE, 0);
    }

    /// <summary>Click-through passes all mouse input to the window below; interactive mode restores it.</summary>
    internal void ApplyClickThrough(bool enabled)
    {
        if (enabled) NativeMethods.SetExtendedStyle(Handle, NativeMethods.WS_EX_TRANSPARENT | NativeMethods.WS_EX_LAYERED, 0);
        else NativeMethods.SetExtendedStyle(Handle, 0, NativeMethods.WS_EX_TRANSPARENT);
    }

    private void Header_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount == 2) { CompactToggled?.Invoke(); return; }
        try { DragMove(); } catch (InvalidOperationException) { }
    }

    private void Compact_Click(object sender, RoutedEventArgs e) => CompactToggled?.Invoke();
    private void Settings_Click(object sender, RoutedEventArgs e) => SettingsRequested?.Invoke();
    private void ClearAll_Click(object sender, RoutedEventArgs e) => ClearAllRequested?.Invoke();

    private void Session_Click(object sender, MouseButtonEventArgs e)
    {
        if (RowFrom(sender) is { } row) ResumeRequested?.Invoke(row.Record);
    }

    private void CopyResume_Click(object sender, RoutedEventArgs e)
    {
        if (RowFrom(sender) is { } row) ResumeRequested?.Invoke(row.Record);
    }

    private void CopyPath_Click(object sender, RoutedEventArgs e)
    {
        if (RowFrom(sender) is { } row) CopyPathRequested?.Invoke(row.Record);
    }

    private static SessionRow? RowFrom(object sender) => (sender as FrameworkElement)?.DataContext as SessionRow;
}
