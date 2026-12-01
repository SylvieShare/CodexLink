using System.IO.Compression;

namespace CodexLink.Server.Features;

/// A small, non-installable resource archive for Android's own package parser.
public static class ApkPreview
{
    public const string ContentType = "application/vnd.codexlink.apk-preview+zip";
    private const int MiB = 1024 * 1024;

    public static async Task<IResult> ReadAsync(string path, string name, CancellationToken ct)
    {
        if (!name.EndsWith(".apk", StringComparison.OrdinalIgnoreCase))
            throw new ApiException(400, "not_apk", "Выберите файл APK.");
        using var file = File.OpenRead(path);
        if (file.Length > 512L * MiB) throw new ApiException(413, "apk_too_large", "Максимальный размер APK — 512 МиБ.");
        try
        {
            using var source = new ZipArchive(file, ZipArchiveMode.Read);
            var manifest = source.GetEntry("AndroidManifest.xml");
            if (source.Entries.Count > 65535 || manifest is null || manifest.Length > MiB)
                throw new InvalidDataException();
            using var output = new MemoryStream();
            using (var preview = new ZipArchive(output, ZipArchiveMode.Create, true))
            {
                async Task Copy(ZipArchiveEntry entry, CompressionLevel compression)
                {
                    using var input = entry.Open();
                    using var target = preview.CreateEntry(entry.FullName, compression).Open();
                    var bytes = new byte[checked((int)entry.Length)];
                    await input.ReadExactlyAsync(bytes, ct);
                    await target.WriteAsync(bytes, ct);
                }
                await Copy(manifest, CompressionLevel.Fastest);
                var table = source.GetEntry("resources.arsc");
                if (table is not null && table.Length <= 8 * MiB)
                    await Copy(table, CompressionLevel.NoCompression);
                var remaining = 2L * MiB;
                var count = 0;
                foreach (var entry in source.Entries.Where(e => e.FullName.StartsWith("res/", StringComparison.Ordinal)
                    || e.FullName.StartsWith("r/", StringComparison.Ordinal))
                    .OrderByDescending(e => e.FullName.Contains("mipmap", StringComparison.Ordinal)
                        || e.FullName.Contains("launcher", StringComparison.Ordinal)))
                {
                    if (count >= 1500) break;
                    if (entry.Length <= 0 || entry.Length > Math.Min(remaining, 512 * 1024) ||
                        entry.FullName.Length > 240 || entry.FullName.Contains("..") || entry.FullName.Contains('\\')) continue;
                    await Copy(entry, CompressionLevel.Fastest);
                    remaining -= entry.Length;
                    count++;
                }
            }
            return Results.Bytes(output.ToArray(), ContentType);
        }
        catch (Exception e) when (e is InvalidDataException or EndOfStreamException)
        { throw new ApiException(422, "invalid_apk", "Не удалось прочитать сведения об APK."); }
    }
}
