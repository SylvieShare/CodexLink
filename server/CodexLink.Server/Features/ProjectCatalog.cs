using System.Text.Json.Nodes;
using CodexLink.Server.Codex;

namespace CodexLink.Server.Features;

// Project identities and membership belong to Codex, never to gateway config.
public sealed class ProjectCatalog(CodexRpc rpc, ProjectAppearance appearance)
{
    public async Task<JsonArray> ListAsync(CancellationToken ct, bool includeIcons = true)
    {
        var projects = new JsonArray();
        var settings = await appearance.SettingsAsync(ct);
        string? cursor = null;
        do
        {
            var page = await rpc.CallAsync("project/list", Json.Object(("cursor", cursor), ("limit", 100)), ct);
            if (page?["data"] is JsonArray data)
                foreach (var project in data.OfType<JsonObject>())
                {
                    var item = project.DeepClone();
                    await appearance.DescribeAsync(item, settings, ct, includeIcons);
                    projects.Add(item);
                }
            cursor = page.String("nextCursor");
        } while (cursor is not null);
        return projects;
    }

    public async Task<JsonNode> ReadAsync(string id, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(id) || id.Length > 200)
            throw new ApiException(400, "invalid_project", "Выберите существующий проект.");
        var response = await rpc.CallAsync("project/read", Json.Object(("projectId", id)), ct);
        return response?["project"]?.DeepClone()
            ?? throw new ApiException(404, "project_not_found", "Проект не найден. Обновите список.");
    }

    public async Task<JsonNode?> CreateAsync(CreateProjectRequest request)
    {
        var name = request.Name?.Trim();
        if (string.IsNullOrEmpty(name) || name.Length > 120 || name.Any(char.IsControl))
            throw new ApiException(400, "invalid_project_name", "Длина названия проекта — 1–120 видимых символов.");
        if (!Guid.TryParse(request.RequestId, out _))
            throw new ApiException(400, "invalid_request_id", "Для создания проекта требуется действительный requestId.");
        var path = HostDirectories.Existing(request.Path);
        return await rpc.CallAsync("project/create", Json.Object(("name", name),
            ("idempotencyKey", "codexlink-" + request.RequestId),
            ("roots", new JsonArray(Json.Object(("path", path))))));
    }
}

public static class HostDirectories
{
    public static string Home => Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    public static string Existing(string? path)
    {
        if (string.IsNullOrWhiteSpace(path) || !Path.IsPathFullyQualified(path) || path.IndexOf('\0') >= 0)
            throw new ApiException(400, "invalid_directory", "Укажите полный путь к папке на компьютере.");
        var full = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
        if (!Directory.Exists(full)) throw new ApiException(404, "directory_not_found", "Папка отсутствует или недоступна.");
        return full;
    }

    public static JsonObject List(string? path, bool hidden, string? search, int offset)
    {
        var current = Existing(string.IsNullOrEmpty(path) ? Home : path);
        if (offset < 0) throw new ApiException(400, "invalid_offset", "Неверный указатель страницы списка папок.");
        try
        {
            // Only one level, only directories. Paging bounds the response/UI.
            var dirs = Directory.EnumerateDirectories(current)
                .Select(p => new DirectoryInfo(p))
                .Where(p => (hidden || (!p.Name.StartsWith('.') && !p.Attributes.HasFlag(FileAttributes.Hidden))) &&
                    (string.IsNullOrWhiteSpace(search) || p.Name.Contains(search, StringComparison.OrdinalIgnoreCase)))
                .OrderBy(p => p.Name, StringComparer.OrdinalIgnoreCase).Skip(offset).Take(201).ToArray();
            return Json.Object(("path", current), ("parentPath", Directory.GetParent(current)?.FullName), ("homePath", Home),
                ("entries", new JsonArray(dirs.Take(200).Select(p => (JsonNode)Json.Object(("name", p.Name), ("path", p.FullName))).ToArray())),
                ("nextOffset", dirs.Length > 200 ? JsonValue.Create(offset + 200) : null));
        }
        catch (UnauthorizedAccessException) { throw new ApiException(403, "directory_forbidden", "У пользователя компьютера нет доступа к этой папке."); }
        catch (IOException) { throw new ApiException(409, "directory_unavailable", "Папка изменилась или временно недоступна. Повторите попытку."); }
    }

    public static JsonObject Create(CreateDirectoryRequest request)
    {
        var parent = Existing(request.ParentPath);
        var name = request.Name?.Trim();
        if (string.IsNullOrEmpty(name) || name is "." or ".." || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || name.Contains('/') || name.Contains('\\'))
            throw new ApiException(400, "invalid_directory_name", "Введите имя папки без разделителей пути.");
        var path = Path.Combine(parent, name);
        if (Path.Exists(path)) throw new ApiException(409, "directory_exists", "Это имя уже занято.");
        try { Directory.CreateDirectory(path); }
        catch (UnauthorizedAccessException) { throw new ApiException(403, "directory_forbidden", "Нет прав на создание папки."); }
        catch (IOException) { throw new ApiException(409, "directory_unavailable", "Не удалось создать папку. Обновите список и повторите попытку."); }
        return Json.Object(("path", path));
    }
}
