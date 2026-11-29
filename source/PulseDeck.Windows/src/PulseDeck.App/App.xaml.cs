using System.Windows;
using System.Windows.Threading;
using PulseDeck.Core;

namespace PulseDeck.App;

public partial class App : Application
{
    private Mutex? _singleInstance;
    private AppController? _controller;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        DispatcherUnhandledException += OnDispatcherUnhandledException;
        AppDomain.CurrentDomain.UnhandledException += (_, args) => CrashLog.Write(args.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, args) => { CrashLog.Write(args.Exception); args.SetObserved(); };

        _singleInstance = new Mutex(initiallyOwned: true, @"Local\PulseDeck.SingleInstance", out var created);
        if (!created)
        {
            MessageBox.Show("PulseDeck is already running. Use its tray icon to show the overlay.", "PulseDeck",
                MessageBoxButton.OK, MessageBoxImage.Information);
            Shutdown();
            return;
        }
        try
        {
            _controller = new AppController();
            _controller.Start();
        }
        catch (Exception ex)
        {
            Fail(ex);
        }
    }

    private void OnDispatcherUnhandledException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        e.Handled = true;
        Fail(e.Exception);
    }

    private void Fail(Exception exception)
    {
        var path = CrashLog.Write(exception);
        MessageBox.Show($"PulseDeck stopped because of an unexpected error:\n\n{exception.Message}" +
                        (path is null ? "" : $"\n\nDetails were saved to:\n{path}"),
            "PulseDeck", MessageBoxButton.OK, MessageBoxImage.Error);
        Shutdown(1);
    }

    protected override void OnExit(ExitEventArgs e)
    {
        try { _controller?.Dispose(); }
        catch (Exception ex) { CrashLog.Write(ex); }
        _singleInstance?.Dispose();
        base.OnExit(e);
    }
}

/// <summary>Appends exception type, message and stack (no session data) to %LOCALAPPDATA%\PulseDeck\crash.log.</summary>
internal static class CrashLog
{
    private const long MaximumBytes = 256 * 1024;

    public static string? Write(Exception? exception)
    {
        if (exception is null) return null;
        try
        {
            Directory.CreateDirectory(ProductIdentity.DefaultStateDirectory);
            var path = Path.Combine(ProductIdentity.DefaultStateDirectory, "crash.log");
            if (File.Exists(path) && new FileInfo(path).Length > MaximumBytes) File.Delete(path);
            File.AppendAllText(path, $"[{DateTimeOffset.Now:O}] PulseDeck {ProductIdentity.Version}\n{exception}\n\n");
            return path;
        }
        catch (Exception)
        {
            return null;
        }
    }
}
