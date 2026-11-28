using System.Windows.Interop;
using PulseDeck.Core;

namespace PulseDeck.App;

/// <summary>Registers one system-wide shortcut and raises <see cref="Pressed"/> on the UI thread.</summary>
internal sealed class GlobalHotKey : IDisposable
{
    private const int Id = 0x5044; // "PD"
    private readonly HwndSource _source;
    private bool _registered;

    public event Action? Pressed;

    public GlobalHotKey(nint hwnd)
    {
        _source = HwndSource.FromHwnd(hwnd) ?? throw new InvalidOperationException("Window handle is not available.");
        _source.AddHook(WndProc);
    }

    /// <summary>Returns false when another application already owns the combination.</summary>
    public bool Register(Shortcut shortcut)
    {
        Unregister();
        if (!shortcut.IsValid) return false;
        uint modifiers = NativeMethods.MOD_NOREPEAT;
        if (shortcut.Control) modifiers |= NativeMethods.MOD_CONTROL;
        if (shortcut.Shift) modifiers |= NativeMethods.MOD_SHIFT;
        if (shortcut.Alt) modifiers |= NativeMethods.MOD_ALT;
        if (shortcut.Windows) modifiers |= NativeMethods.MOD_WIN;
        _registered = NativeMethods.RegisterHotKey(_source.Handle, Id, modifiers, (uint)shortcut.VirtualKey);
        return _registered;
    }

    private void Unregister()
    {
        if (_registered) NativeMethods.UnregisterHotKey(_source.Handle, Id);
        _registered = false;
    }

    private nint WndProc(nint hwnd, int message, nint wParam, nint lParam, ref bool handled)
    {
        if (message == NativeMethods.WM_HOTKEY && wParam == Id)
        {
            handled = true;
            Pressed?.Invoke();
        }
        return 0;
    }

    public void Dispose()
    {
        Unregister();
        _source.RemoveHook(WndProc);
    }
}
