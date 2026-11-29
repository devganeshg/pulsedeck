using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using PulseDeck.Core;

namespace PulseDeck.App;

public sealed class OverlayPictureException(string message) : Exception(message);

/// <summary>
/// The user's optional overlay picture. A chosen image is validated, center-cropped, scaled to a small
/// square PNG, and stored in %LOCALAPPDATA%\PulseDeck; the original file is never retained.
/// </summary>
internal sealed class OverlayPictureStore
{
    public const long MaximumSourceBytes = 20 * 1_048_576;
    public const int PixelSize = 256;
    public static readonly Uri LogoUri = new("pack://application:,,,/PulseDeckLogo.png");

    public event Action? Changed;

    public OverlayPictureStore(string? directory = null) =>
        Directory = Path.GetFullPath(directory ?? ProductIdentity.DefaultStateDirectory);

    public string Directory { get; }
    public string PicturePath => Path.Combine(Directory, "overlay-picture.png");
    public bool IsCustom => File.Exists(PicturePath);

    /// <summary>The chosen picture, or null when the PulseDeck logo should be shown.</summary>
    public BitmapSource? LoadCustom()
    {
        if (!IsCustom) return null;
        try
        {
            using var stream = new MemoryStream(File.ReadAllBytes(PicturePath));
            var frame = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
            frame.Freeze();
            return frame;
        }
        catch (Exception e) when (e is IOException or NotSupportedException or FileFormatException or ArgumentException)
        {
            return null;
        }
    }

    public void SetPicture(string sourcePath)
    {
        var info = new FileInfo(sourcePath);
        if (!info.Exists) throw new OverlayPictureException("That file no longer exists.");
        if (info.Length > MaximumSourceBytes) throw new OverlayPictureException("That file is larger than 20 MB. Choose a smaller image.");

        BitmapSource decoded;
        try
        {
            using var stream = new MemoryStream(File.ReadAllBytes(sourcePath));
            var decoder = BitmapDecoder.Create(stream, BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.OnLoad);
            decoded = decoder.Frames[0];
        }
        catch (Exception e) when (e is NotSupportedException or FileFormatException or ArgumentException or IOException or InvalidOperationException)
        {
            throw new OverlayPictureException("That file is not a supported image.");
        }
        if (decoded.PixelWidth <= 0 || decoded.PixelHeight <= 0) throw new OverlayPictureException("That file is not a supported image.");

        var side = Math.Min(decoded.PixelWidth, decoded.PixelHeight);
        var square = new CroppedBitmap(decoded, new Int32Rect((decoded.PixelWidth - side) / 2, (decoded.PixelHeight - side) / 2, side, side));
        var visual = new DrawingVisual();
        RenderOptions.SetBitmapScalingMode(visual, BitmapScalingMode.HighQuality);
        using (var context = visual.RenderOpen()) context.DrawImage(square, new Rect(0, 0, PixelSize, PixelSize));
        var target = new RenderTargetBitmap(PixelSize, PixelSize, 96, 96, PixelFormats.Pbgra32);
        target.Render(visual);

        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(target));
        using var png = new MemoryStream();
        encoder.Save(png);

        System.IO.Directory.CreateDirectory(Directory);
        var temporary = Path.Combine(Directory, $".overlay-picture-{Guid.NewGuid():N}.tmp");
        try
        {
            File.WriteAllBytes(temporary, png.ToArray());
            File.Move(temporary, PicturePath, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
        Changed?.Invoke();
    }

    public void Reset()
    {
        if (IsCustom) File.Delete(PicturePath);
        Changed?.Invoke();
    }
}
