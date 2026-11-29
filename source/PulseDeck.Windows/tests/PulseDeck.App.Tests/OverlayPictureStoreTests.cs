using System.Windows.Media;
using System.Windows.Media.Imaging;
using PulseDeck.App;

namespace PulseDeck.App.Tests;

public class OverlayPictureStoreTests
{
    /// <summary>WPF imaging objects require a single-threaded apartment.</summary>
    private static void Sta(Action body)
    {
        Exception? failure = null;
        var thread = new Thread(() => { try { body(); } catch (Exception e) { failure = e; } });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        if (failure is not null) throw new Exception("STA test failed", failure);
    }

    private static string TempDirectory()
    {
        var path = Path.Combine(Path.GetTempPath(), "pulsedeck-picture-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(path);
        return path;
    }

    private static void WritePng(string path, int width, int height)
    {
        var pixels = new byte[width * height * 4];
        for (var i = 0; i < pixels.Length; i += 4) { pixels[i] = 0x90; pixels[i + 1] = 0xC0; pixels[i + 2] = 0x30; pixels[i + 3] = 0xFF; }
        var bitmap = BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgra32, null, pixels, width * 4);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var file = File.Create(path);
        encoder.Save(file);
    }

    [Fact]
    public void NormalizesToSquarePngAndKeepsOriginal() => Sta(() =>
    {
        var dir = TempDirectory();
        var store = new OverlayPictureStore(Path.Combine(dir, "support"));
        Assert.False(store.IsCustom);
        Assert.Null(store.LoadCustom());
        var source = Path.Combine(dir, "wide.png");
        WritePng(source, 400, 200);
        var changed = 0;
        store.Changed += () => changed++;

        store.SetPicture(source);

        Assert.True(store.IsCustom);
        var picture = store.LoadCustom();
        Assert.NotNull(picture);
        Assert.Equal(OverlayPictureStore.PixelSize, picture!.PixelWidth);
        Assert.Equal(OverlayPictureStore.PixelSize, picture.PixelHeight);
        Assert.True(File.Exists(source));
        Assert.Equal(1, changed);
    });

    [Fact]
    public void RejectsNonImageAndKeepsPrevious() => Sta(() =>
    {
        var dir = TempDirectory();
        var store = new OverlayPictureStore(dir);
        var good = Path.Combine(dir, "good.png");
        WritePng(good, 64, 64);
        store.SetPicture(good);
        var before = File.ReadAllBytes(store.PicturePath);
        var text = Path.Combine(dir, "notes.png");
        File.WriteAllText(text, "not an image");

        Assert.Throws<OverlayPictureException>(() => store.SetPicture(text));
        Assert.Equal(before, File.ReadAllBytes(store.PicturePath));
    });

    [Fact]
    public void RejectsOversizedFile() => Sta(() =>
    {
        var dir = TempDirectory();
        var store = new OverlayPictureStore(dir);
        var huge = Path.Combine(dir, "huge.png");
        using (var stream = File.Create(huge)) stream.SetLength(OverlayPictureStore.MaximumSourceBytes + 1);

        Assert.Throws<OverlayPictureException>(() => store.SetPicture(huge));
        Assert.False(store.IsCustom);
    });

    [Fact]
    public void ResetReturnsToLogo() => Sta(() =>
    {
        var dir = TempDirectory();
        var store = new OverlayPictureStore(dir);
        var source = Path.Combine(dir, "square.png");
        WritePng(source, 32, 32);
        store.SetPicture(source);
        var changed = 0;
        store.Changed += () => changed++;

        store.Reset();
        store.Reset();

        Assert.False(store.IsCustom);
        Assert.Null(store.LoadCustom());
        Assert.Equal(2, changed);
    });
}
