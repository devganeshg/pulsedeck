using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows.Media;
using PulseDeck.Core;

namespace PulseDeck.App;

internal abstract class Observable : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    protected void Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return;
        field = value;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    }

    protected void Raise(string name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

internal sealed class SessionRow(SessionRecord record, string label, string context, string age)
{
    public SessionRecord Record { get; } = record;
    public string Label { get; } = label;
    public string Context { get; } = context;
    public string Age { get; } = age;
    public string Tooltip { get; } = SessionPresentation.Tooltip(record) + "\nClick to copy a resume command.";
    public Brush Dot { get; } = record.State == SessionState.WaitingForPermission ? Palette.Critical : Palette.Warning;
}

internal static class Palette
{
    public static readonly Brush Normal = Frozen(0x34, 0xC7, 0x59);
    public static readonly Brush Warning = Frozen(0xFF, 0xCC, 0x00);
    public static readonly Brush Critical = Frozen(0xFF, 0x45, 0x3A);
    public static readonly Brush Unavailable = Frozen(0x80, 0x80, 0x80);

    public static Brush For(double? percent) => percent is not { } p ? Unavailable : MetricMath.Level(p) switch
    {
        UtilizationLevel.Critical => Critical,
        UtilizationLevel.Warning => Warning,
        _ => Normal,
    };

    private static Brush Frozen(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }
}

internal sealed class OverlayViewModel : Observable
{
    private double? _cpu;
    private MemoryReading? _memory;
    private bool _compact;
    private bool _clickThrough;
    private string? _sessionError;
    private string? _status;
    private ImageSource _headerPicture = Logo;

    /// <summary>The bundled PulseDeck logo, used when no custom picture is chosen.</summary>
    public static readonly ImageSource Logo = LoadLogo();

    private static ImageSource LoadLogo()
    {
        var logo = new System.Windows.Media.Imaging.BitmapImage(OverlayPictureStore.LogoUri);
        logo.Freeze();
        return logo;
    }

    /// <summary>Shown in a circle in the overlay header: the user's picture or the PulseDeck logo.</summary>
    public ImageSource HeaderPicture { get => _headerPicture; set => Set(ref _headerPicture, value); }

    public ObservableCollection<SessionRow> Sessions { get; } = [];

    /// <summary>Exactly the records shown to the user; Clear all removes only these.</summary>
    public IReadOnlyList<SessionRecord> ShownWaits { get; private set; } = [];

    public double? Cpu
    {
        get => _cpu;
        set { Set(ref _cpu, value); Raise(nameof(CpuText)); Raise(nameof(CpuBar)); Raise(nameof(CpuBrush)); Raise(nameof(CompactText)); }
    }

    public MemoryReading? Memory
    {
        get => _memory;
        set { Set(ref _memory, value); Raise(nameof(MemoryText)); Raise(nameof(MemoryBar)); Raise(nameof(MemoryBrush)); Raise(nameof(CompactText)); }
    }

    public string CpuText => Cpu is { } c ? $"{c:0}%" : "—";
    public double CpuBar => Cpu ?? 0;
    public Brush CpuBrush => Palette.For(Cpu);

    public string MemoryText => Memory is { } m
        ? $"{m.Percent:0}% · {MetricMath.FormatGigabytes(m.UsedBytes)} / {MetricMath.FormatGigabytes(m.TotalBytes)} GB"
        : "—";
    public double MemoryBar => Memory?.Percent ?? 0;
    public Brush MemoryBrush => Palette.For(Memory?.Percent);

    public string CompactText => $"CPU {CpuText}   MEM {(Memory is { } m ? $"{m.Percent:0}%" : "—")}";

    public bool Compact { get => _compact; set { Set(ref _compact, value); Raise(nameof(IsExpanded)); } }
    public bool IsExpanded => !Compact;
    public bool ClickThrough { get => _clickThrough; set => Set(ref _clickThrough, value); }

    public int WaitingCount => ShownWaits.Count;
    public bool HasWaiting => WaitingCount > 0;
    public bool CanClearAll => HasWaiting && SessionError is null;
    public bool ShowEmpty => !HasWaiting && SessionError is null;

    /// <summary>Store failures stay visible instead of looking like an empty, healthy list.</summary>
    public string? SessionError
    {
        get => _sessionError;
        set { Set(ref _sessionError, value); Raise(nameof(HasSessionError)); Raise(nameof(CanClearAll)); Raise(nameof(ShowEmpty)); }
    }
    public bool HasSessionError => SessionError is not null;

    public string? Status { get => _status; set { Set(ref _status, value); Raise(nameof(HasStatus)); } }
    public bool HasStatus => !string.IsNullOrEmpty(Status);

    public void SetWaiting(IReadOnlyList<SessionRecord> waiting, DateTimeOffset now)
    {
        ShownWaits = waiting;
        Sessions.Clear();
        foreach (var record in waiting)
            Sessions.Add(new SessionRow(record, SessionPresentation.Label(record, waiting),
                SessionPresentation.Context(record), SessionPresentation.Age(record, now)));
        Raise(nameof(WaitingCount));
        Raise(nameof(HasWaiting));
        Raise(nameof(CanClearAll));
        Raise(nameof(ShowEmpty));
    }
}
