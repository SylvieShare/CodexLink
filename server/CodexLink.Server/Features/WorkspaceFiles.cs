namespace CodexLink.Server.Features;

public static class WorkspaceFiles
{
    // Resolve every component, so an in-project symlink cannot expose a file
    // outside the directory authorized by the thread's own Codex metadata.
    private static string Canonical(string path)
    {
        var full = Path.GetFullPath(path);
        var current = Path.GetPathRoot(full)!;
        foreach (var part in full[current.Length..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries))
        {
            current = Path.Combine(current, part);
            FileSystemInfo info = Directory.Exists(current) ? new DirectoryInfo(current) : new FileInfo(current);
            if (info.LinkTarget is not null) current = info.ResolveLinkTarget(true)?.FullName
                ?? throw new ApiException(404, "file_missing", "Ссылка на файл устарела.");
        }
        return Path.TrimEndingDirectorySeparator(current);
    }

    public static string Resolve(string root, string path)
    {
        if (string.IsNullOrWhiteSpace(path) || path.Length > 4096 || path.Contains('\0'))
            throw new ApiException(400, "invalid_path", "Недопустимый путь к файлу.");
        if (path.StartsWith("sandbox:", StringComparison.Ordinal)) path = path[8..];
        if (path.StartsWith("file:", StringComparison.Ordinal) && Uri.TryCreate(path, UriKind.Absolute, out var uri)) path = uri.LocalPath;
        var candidate = Path.GetFullPath(Path.IsPathFullyQualified(path) ? path : Path.Combine(root, path));
        var allowed = Canonical(root);
        var comparison = OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        bool Within(string file, string directory) => file.StartsWith(
            Path.EndsInDirectorySeparator(directory) ? directory : directory + Path.DirectorySeparatorChar, comparison);
        // Reject unrelated paths before probing their components (including network shares).
        if (!Within(candidate, Path.GetFullPath(root)) && !Within(candidate, allowed))
            throw new ApiException(403, "file_outside_workspace", "Можно открывать только файлы из рабочей папки чата.");
        var target = Canonical(candidate);
        if (!Within(target, allowed))
            throw new ApiException(403, "file_outside_workspace", "Можно открывать только файлы из рабочей папки чата.");
        if (!File.Exists(target)) throw new ApiException(404, "file_missing", "Файл перемещён или удалён.");
        return target;
    }

    public static string ContentType(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".png" => "image/png", ".jpg" or ".jpeg" => "image/jpeg", ".webp" => "image/webp",
        ".gif" => "image/gif", ".svg" => "image/svg+xml", ".pdf" => "application/pdf",
        ".txt" or ".md" or ".json" or ".dart" or ".cs" or ".yaml" or ".yml" or ".log" => "text/plain; charset=utf-8",
        _ => "application/octet-stream"
    };
}
