using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace CodexLink.Server.Features;

public sealed class ProjectAppearance(Configuration configuration)
{
    private readonly SemaphoreSlim _edit = new(1, 1);
    private static readonly JsonSerializerOptions IndentedJson = new(JsonContext.Default.Options) { WriteIndented = true };
    private const int MaxIconBytes = 512 * 1024;
    private static readonly string[] DefaultIcons = [
        "apple-touch-icon.png", "frontend/public/apple-touch-icon.png", "public/apple-touch-icon.png",
        "web/icons/Icon-192.png", "frontend/public/favicon.png", "public/favicon.png", "favicon.png",
        "frontend/public/favicon-32.png", "public/favicon-32.png", "favicon-32.png",
        "android/app/src/main/res/mipmap-xhdpi/ic_launcher.png",
        "native/app/src/main/res/mipmap-xhdpi/ic_launcher.png",
        "public/icons/icon-192.png", "frontend/public/icons/icon-192.png",
        "favicon.ico", "public/favicon.ico", "frontend/public/favicon.ico"
    ];

    public async Task<JsonObject?> SettingsAsync(CancellationToken ct)
    {
        var bytes = await ReadFileAsync(configuration.DataDirectory, "project-appearance.json", 128 * 1024, ct);
        if (bytes is null) return null;
        try
        {
            // Accept files saved with a UTF-8 BOM by Windows text editors.
            var start = bytes.AsSpan().StartsWith("\uFEFF"u8) ? 3 : 0;
            return JsonNode.Parse(bytes.AsSpan(start)) as JsonObject;
        }
        catch (JsonException) { return null; }
    }

    private static string? Field(JsonObject? value, string key) =>
        value?[key] is JsonValue field && field.TryGetValue<string>(out var text) ? text : null;

    private static string? Root(JsonNode project) =>
        project["roots"] is JsonArray { Count: > 0 } roots ? Field(roots[0] as JsonObject, "path") : null;

    private static string? MatchKey(JsonObject? settings, string root)
    {
        if (settings is null) return null;
        var compare = OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        foreach (var (path, _) in settings)
        {
            if (string.Equals(Path.TrimEndingDirectorySeparator(path.Replace(Path.AltDirectorySeparatorChar, Path.DirectorySeparatorChar)),
                    Path.TrimEndingDirectorySeparator(root.Replace(Path.AltDirectorySeparatorChar, Path.DirectorySeparatorChar)), compare))
                return path;
        }
        return null;
    }

    public async Task<(string? Name, string? Color, byte[]? Icon)> ResolveAsync(JsonNode project, JsonObject? settings, CancellationToken ct, bool includeIcon = true)
    {
        var root = Root(project);
        if (string.IsNullOrEmpty(root)) return default;
        var key = MatchKey(settings, root);
        var options = key is null ? null : settings?[key] as JsonObject;
        var name = Field(options, "displayName")?.Trim();
        if (name is not { Length: > 0 and <= 120 } || name.Any(char.IsControl)) name = null;
        var color = Field(options, "color");
        if (!ValidColor(color)) color = null;
        if (!includeIcon) return (name, color, null);
        var filename = Field(options, "icon");
        if (filename is { Length: > 0 and <= 128 } && filename.EndsWith(".png", StringComparison.OrdinalIgnoreCase)
            && filename.All(c => char.IsLetterOrDigit(c) || c is '-' or '_' or '.'))
        {
            var custom = await ReadIconAsync(configuration.DataDirectory, "project-icons/" + filename, ct);
            if (custom is not null) return (name, color, custom);
        }
        if (!LocalDirectory(root)) return (name, color, null);
        foreach (var candidate in DefaultIcons)
        {
            var icon = await ReadIconAsync(root, candidate, ct);
            if (icon is not null) return (name, color, icon);
        }
        return (name, color, null);
    }

    public async Task DescribeAsync(JsonNode project, JsonObject? settings, CancellationToken ct, bool includeIcon = true)
    {
        var (name, color, icon) = await ResolveAsync(project, settings, ct, includeIcon);
        if (name is null && color is null && icon is null) return;
        project["appearance"] = Json.Object(("displayName", name), ("color", color),
            ("iconRevision", icon is null ? null : Convert.ToHexString(SHA256.HashData(icon))));
    }

    private static bool LocalDirectory(string root)
    {
        if (!Path.IsPathFullyQualified(root) || root.StartsWith(@"\\") || root.StartsWith("//")) return false;
        try
        {
            var full = Path.GetFullPath(root);
            var path = Path.GetPathRoot(full)!;
            foreach (var part in full[path.Length..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries))
            {
                path = Path.Combine(path, part);
                if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)) return false;
            }
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        { return false; }
    }

    private static bool ValidColor(string? color) =>
        color is { Length: 7 } && color[0] == '#' && color.Skip(1).All(char.IsAsciiHexDigit);

    public async Task UpdateAsync(JsonNode project, HttpRequest request, CancellationToken ct)
    {
        var root = Root(project);
        if (string.IsNullOrEmpty(root)) throw new ApiException(409, "missing_root", "У проекта нет рабочей папки.");
        if (!request.HasFormContentType || request.ContentLength is null or <= 0 or > MaxIconBytes + 16384)
            throw new ApiException(400, "invalid_appearance", "Форма слишком велика или имеет неверный формат.");
        var form = await request.ReadFormAsync(ct);
        var color = form["color"].ToString();
        if (color.Length > 0 && !ValidColor(color))
            throw new ApiException(400, "invalid_color", "Введите цвет в формате #RRGGBB.");
        var upload = form.Files.GetFile("icon");
        var reset = form["resetIcon"] == "true";
        byte[]? image = null;
        if (form.Files.Count > (upload is null ? 0 : 1) || (upload is not null && reset))
            throw new ApiException(400, "invalid_icon", "Выберите одну иконку.");
        if (upload is not null)
        {
            if (upload.Length is <= 0 or > MaxIconBytes)
                throw new ApiException(400, "invalid_icon", "Выберите PNG до 512 КиБ.");
            image = new byte[(int)upload.Length];
            using var stream = upload.OpenReadStream();
            await stream.ReadExactlyAsync(image, ct);
            if (!ValidPng(image)) throw new ApiException(400, "invalid_icon", "Выберите PNG размером до 1024 × 1024.");
        }

        await _edit.WaitAsync(ct);
        try
        {
            var file = Path.Combine(configuration.DataDirectory, "project-appearance.json");
            var settings = await SettingsAsync(ct);
            if (settings is null && File.Exists(file))
                throw new ApiException(409, "invalid_settings", "Проверьте файл настроек оформления на компьютере.");
            settings ??= new JsonObject();
            var key = MatchKey(settings, root) ?? root;
            var options = settings[key] as JsonObject;
            if (options is null) settings[key] = options = new JsonObject();
            var previous = Field(options, "icon");
            var folder = Path.Combine(configuration.DataDirectory, "project-icons");
            var prefix = "mobile-" + Configuration.HashToken(key)[..16] + "-";
            string? uploadPath = null;
            if (image is not null)
            {
                Directory.CreateDirectory(folder);
                if (File.GetAttributes(folder).HasFlag(FileAttributes.ReparsePoint))
                    throw new ApiException(409, "invalid_icon_directory", "Папка иконок должна быть локальной.");
                var filename = prefix + Convert.ToHexString(SHA256.HashData(image)) + ".png";
                uploadPath = Path.Combine(folder, filename);
                options["icon"] = filename;
            }
            else if (reset) options.Remove("icon");
            if (form.ContainsKey("color"))
            {
                if (color.Length == 0) options.Remove("color");
                else options["color"] = color;
            }
            if (options.Count == 0) settings.Remove(key);
            var contents = System.Text.Encoding.UTF8.GetBytes(settings.ToJsonString(IndentedJson) + "\n");
            if (contents.Length > 128 * 1024) throw new ApiException(413, "settings_too_large", "Файл настроек оформления слишком велик.");
            var newFile = uploadPath is not null && !File.Exists(uploadPath);
            try
            {
                if (uploadPath is not null && image is not null) await WriteAtomicallyAsync(uploadPath, image, ct);
                await WriteAtomicallyAsync(file, contents, ct);
            }
            catch
            {
                if (newFile && uploadPath is not null) File.Delete(uploadPath);
                throw;
            }
            if (previous is not null && previous.StartsWith(prefix, StringComparison.Ordinal) &&
                previous.Length == prefix.Length + 64 + 4 && previous.EndsWith(".png", StringComparison.Ordinal) &&
                previous.Skip(prefix.Length).Take(64).All(char.IsAsciiHexDigit) &&
                !settings.Any(e => string.Equals(Field(e.Value as JsonObject, "icon"), previous, StringComparison.OrdinalIgnoreCase)) &&
                Directory.Exists(folder) && !File.GetAttributes(folder).HasFlag(FileAttributes.ReparsePoint))
            {
                try { File.Delete(Path.Combine(folder, previous)); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            }
        }
        finally { _edit.Release(); }
    }

    private static async Task WriteAtomicallyAsync(string path, byte[] bytes, CancellationToken ct)
    {
        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            await File.WriteAllBytesAsync(temporary, bytes, ct);
            File.Move(temporary, path, overwrite: true);
        }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }

    private static async Task<byte[]?> ReadIconAsync(string root, string relative, CancellationToken ct)
    {
        var data = await ReadFileAsync(root, relative, MaxIconBytes, ct);
        if (data is null) return null;
        return relative.EndsWith(".ico", StringComparison.OrdinalIgnoreCase)
            ? PngFromIcon(data) : ValidPng(data) ? data : null;
    }

    private static byte[]? PngFromIcon(ReadOnlySpan<byte> file)
    {
        if (file.Length < 6 || !file[..4].SequenceEqual(new byte[] { 0, 0, 1, 0 })) return null;
        int count = BinaryPrimitives.ReadUInt16LittleEndian(file[4..]);
        if (count > 128 || file.Length < 6 + count * 16) return null;
        ReadOnlySpan<byte> best = default;
        uint bestWidth = 0;
        for (var i = 0; i < count; i++)
        {
            var entry = file.Slice(6 + 16 * i, 16);
            var length = BinaryPrimitives.ReadUInt32LittleEndian(entry[8..]);
            var offset = BinaryPrimitives.ReadUInt32LittleEndian(entry[12..]);
            if (offset > file.Length || length > (uint)file.Length - offset) continue;
            var candidate = file.Slice((int)offset, (int)length);
            if (!ValidPng(candidate)) continue;
            var width = BinaryPrimitives.ReadUInt32BigEndian(candidate[16..]);
            if (width <= bestWidth) continue;
            bestWidth = width;
            best = candidate;
        }
        return best.IsEmpty ? null : best.ToArray();
    }

    private static bool ValidPng(ReadOnlySpan<byte> data)
    {
        if (data is not { Length: >= 33 } ||
            !data.Slice(0, 8).SequenceEqual(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 }) ||
            !data.Slice(12, 4).SequenceEqual("IHDR"u8)) return false;
        var width = BinaryPrimitives.ReadUInt32BigEndian(data.Slice(16));
        var height = BinaryPrimitives.ReadUInt32BigEndian(data.Slice(20));
        if (width is 0 or > 1024 || height is 0 or > 1024 ||
            BinaryPrimitives.ReadUInt32BigEndian(data.Slice(8)) != 13) return false;
        var hasPixels = false;
        for (var offset = 8; offset <= data.Length - 12;)
        {
            var size = BinaryPrimitives.ReadUInt32BigEndian(data.Slice(offset));
            if (size > data.Length - offset - 12) return false;
            var type = data.Slice(offset + 4, 4);
            offset += (int)size + 12;
            if (type.SequenceEqual("IDAT"u8)) hasPixels |= size > 0;
            if (type.SequenceEqual("IEND"u8)) return hasPixels && size == 0 && offset == data.Length;
        }
        return false;
    }

    private static async Task<byte[]?> ReadFileAsync(string root, string relative, int maxBytes, CancellationToken ct)
    {
        try
        {
            var path = root;
            foreach (var part in relative.Split('/'))
            {
                path = Path.Combine(path, part);
                if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)) return null;
            }
            var info = new FileInfo(path);
            if (info.Length <= 0 || info.Length > maxBytes) return null;
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var length = stream.Length;
            if (length <= 0 || length > maxBytes) return null;
            var bytes = new byte[(int)length];
            await stream.ReadExactlyAsync(bytes, ct);
            return bytes;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException or ArgumentException)
        { return null; }
    }
}
