namespace PulseDeck.Core;

public enum UtilizationLevel { Normal, Warning, Critical }

/// <summary>GetSystemTimes values in 100ns units. Kernel time includes idle time.</summary>
public readonly record struct SystemTimes(ulong Idle, ulong Kernel, ulong User);

public readonly record struct MemoryReading(ulong TotalBytes, ulong UsedBytes)
{
    public double Percent => TotalBytes == 0 ? 0 : Math.Clamp(UsedBytes * 100.0 / TotalBytes, 0, 100);
}

public static class MetricMath
{
    /// <summary>Returns null on counter reset, inconsistent deltas, or an empty interval.</summary>
    public static double? CpuPercent(SystemTimes previous, SystemTimes current)
    {
        if (current.Idle < previous.Idle || current.Kernel < previous.Kernel || current.User < previous.User)
            return null;
        var idle = current.Idle - previous.Idle;
        var kernel = current.Kernel - previous.Kernel;
        var user = current.User - previous.User;
        if (kernel < idle) return null;
        var busy = (kernel - idle) + user;
        var total = kernel + user;
        if (total == 0 || total < kernel) return null;
        return Math.Clamp(busy * 100.0 / total, 0, 100);
    }

    public static MemoryReading? Memory(ulong totalBytes, ulong availableBytes) =>
        totalBytes == 0 ? null : new MemoryReading(totalBytes, totalBytes - Math.Min(availableBytes, totalBytes));

    public static UtilizationLevel Level(double percent) =>
        percent >= 85 ? UtilizationLevel.Critical : percent >= 60 ? UtilizationLevel.Warning : UtilizationLevel.Normal;

    /// <summary>Decimal gigabytes, matching the macOS build.</summary>
    public static string FormatGigabytes(ulong bytes) => (bytes / 1_000_000_000.0).ToString("0.0", System.Globalization.CultureInfo.InvariantCulture);
}
