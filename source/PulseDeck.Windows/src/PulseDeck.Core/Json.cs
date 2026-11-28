using System.Text.Json;
using System.Text.Json.Serialization;

namespace PulseDeck.Core;

internal sealed record SessionEnvelope(int Version, List<SessionRecord> Records);

/// <summary>Source-generated serialization keeps Core trimming/AOT safe for the native hook helper.</summary>
[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, WriteIndented = true,
    UseStringEnumConverter = true, PropertyNameCaseInsensitive = true)]
[JsonSerializable(typeof(SessionEnvelope))]
[JsonSerializable(typeof(Preferences))]
internal sealed partial class CoreJsonContext : JsonSerializerContext;

internal static class AtomicFile
{
    /// <summary>Writes to a sibling temporary file, flushes it to disk, then replaces the destination.</summary>
    public static void Write(string path, byte[] bytes)
    {
        var directory = Path.GetDirectoryName(Path.GetFullPath(path))!;
        var temporary = Path.Combine(directory, $".{Path.GetFileName(path)}-{Guid.NewGuid():N}.tmp");
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporary, path, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    /// <summary>Rejects symbolic links and junctions so state never follows a redirected path.</summary>
    public static void RequireNotReparsePoint(string path)
    {
        var info = new FileInfo(path);
        if (info.Exists && info.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new UnsafePathException(path);
        var directory = new DirectoryInfo(path);
        if (directory.Exists && directory.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new UnsafePathException(path);
    }
}

public sealed class UnsafePathException(string path) : IOException($"Refusing linked or unsafe path: {path}");
