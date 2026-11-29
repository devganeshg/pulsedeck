using System.Drawing;
using System.Windows;
using Forms = System.Windows.Forms;

namespace PulseDeck.App;

/// <summary>System tray icon: the recovery path when the overlay is hidden, click-through, or the shortcut is taken.</summary>
internal sealed class TrayIcon : IDisposable
{
    private readonly Forms.NotifyIcon _icon;
    private readonly Forms.ToolStripMenuItem _clickThrough;
    private readonly Forms.ToolStripMenuItem _compact;
    private readonly Forms.ToolStripMenuItem _visible;

    public event Action? ToggleVisibility;
    public event Action? ToggleClickThrough;
    public event Action? ToggleCompact;
    public event Action? OpenSettings;
    public event Action? Quit;

    public TrayIcon()
    {
        _visible = new Forms.ToolStripMenuItem("Show overlay", null, (_, _) => ToggleVisibility?.Invoke());
        _clickThrough = new Forms.ToolStripMenuItem("Click-through", null, (_, _) => ToggleClickThrough?.Invoke());
        _compact = new Forms.ToolStripMenuItem("Compact", null, (_, _) => ToggleCompact?.Invoke());
        var menu = new Forms.ContextMenuStrip();
        menu.Items.AddRange([
            _visible, _clickThrough, _compact,
            new Forms.ToolStripSeparator(),
            new Forms.ToolStripMenuItem("Settings…", null, (_, _) => OpenSettings?.Invoke()),
            new Forms.ToolStripSeparator(),
            new Forms.ToolStripMenuItem("Quit PulseDeck", null, (_, _) => Quit?.Invoke()),
        ]);

        _icon = new Forms.NotifyIcon
        {
            Icon = LoadIcon(),
            Text = "PulseDeck",
            ContextMenuStrip = menu,
            Visible = true,
        };
        _icon.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) ToggleVisibility?.Invoke(); };
    }

    /// <summary>
    /// Uses the icon embedded in PulseDeck.exe (decoded by Windows itself), falling back to the generic
    /// application icon, so a resource decoding problem can never stop the app from starting.
    /// </summary>
    private static Icon LoadIcon()
    {
        try
        {
            if (Environment.ProcessPath is { } path && Icon.ExtractAssociatedIcon(path) is { } icon) return icon;
        }
        catch (Exception e) when (e is ArgumentException or IOException or System.ComponentModel.Win32Exception) { }
        return SystemIcons.Application;
    }

    public void Update(bool visible, bool clickThrough, bool compact, int waiting)
    {
        _visible.Checked = visible;
        _clickThrough.Checked = clickThrough;
        _compact.Checked = compact;
        _icon.Text = waiting > 0 ? $"PulseDeck — {waiting} waiting" : "PulseDeck";
    }

    public void Notify(string title, string text) =>
        _icon.ShowBalloonTip(5000, title, text, Forms.ToolTipIcon.Info);

    public void Dispose()
    {
        _icon.Visible = false;
        _icon.Dispose();
    }
}
