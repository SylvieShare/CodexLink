using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using CodexLink.Server.Codex;
using CodexLink.Server.Features;

namespace CodexLink.Server.Realtime;

internal static class NoticeLabels
{
    // Resolve titles at delivery, outside the RPC notification callback and the journal.
    public static async Task<Dictionary<string, string>> ReadAsync(TaskNotice[] items, CodexRpc rpc,
        ProjectCatalog catalog, CancellationToken ct)
    {
        var ids = items.Where(n => n.Status != "resolved").Select(n => n.ThreadId).Distinct().ToArray();
        if (ids.Length == 0 || !rpc.Ready) return [];
        using var budget = CancellationTokenSource.CreateLinkedTokenSource(ct);
        budget.CancelAfter(TimeSpan.FromSeconds(2));
        var metadata = new ConcurrentDictionary<string, JsonNode>();
        var projects = ReadProjectsAsync();
        try
        {
            await Parallel.ForEachAsync(ids, new ParallelOptions { MaxDegreeOfParallelism = 4, CancellationToken = budget.Token },
                async (id, token) =>
                {
                    try
                    {
                        var result = await rpc.CallAsync("thread/read", Json.Object(("threadId", id), ("includeTurns", false)), token);
                        if (result?["thread"] is JsonObject thread) metadata[id] = thread;
                    }
                    catch (Exception) when (!ct.IsCancellationRequested) { /* Deliver even when the title is unavailable. */ }
                });
        }
        catch (OperationCanceledException) when (budget.IsCancellationRequested) { }
        var groups = await projects;
        ct.ThrowIfCancellationRequested();
        return metadata.ToDictionary(pair => pair.Key, pair =>
        {
            var thread = pair.Value;
            var project = groups is null ? "Проект недоступен" : FindProject(groups, thread) ?? "Без проекта";
            var title = Clean(Field(thread, "name"), 112);
            return $"{Clean(project, 64)} · {(title.Length == 0 ? "Чат без названия" : title)}";
        });

        async Task<JsonArray?> ReadProjectsAsync()
        {
            try { return await catalog.ListAsync(budget.Token, includeIcons: false); }
            catch (Exception) when (!ct.IsCancellationRequested) { return null; }
        }
    }

    private static string? FindProject(JsonArray projects, JsonNode thread)
    {
        static string Name(JsonObject project) =>
            Field(project["appearance"], "displayName") ?? Field(project, "name") ?? "Без названия";
        if (Field(thread, "projectId") is { } id && projects.OfType<JsonObject>().FirstOrDefault(p => Field(p, "id") == id) is { } direct)
            return Name(direct);
        var cwd = PathKey(Field(thread, "cwd"));
        var result = Match(cwd);
        if (result is not null) return result;
        var mount = cwd.Length > 2 && cwd[1] == ':' ? cwd[2..] : cwd;
        if (mount.StartsWith("/mnt/", StringComparison.OrdinalIgnoreCase) && mount.Length >= 6 &&
            char.IsAsciiLetter(mount[5]) && (mount.Length == 6 || mount[6] == '/'))
            return Match(PathKey(mount[5] + ":" + mount[6..]));
        return null;

        string? Match(string path)
        {
            var best = (-1, false);
            string? name = null;
            foreach (var project in projects.OfType<JsonObject>())
            {
                if (project["roots"] is not JsonArray roots) continue;
                for (var i = 0; i < roots.Count; i++)
                {
                    var root = PathKey(Field(roots[i], "path"));
                    if (root.Length == 0 || (root != path && !path.StartsWith(root.EndsWith('/') ? root : root + "/", StringComparison.Ordinal))) continue;
                    var rank = (root.Length, i == 0);
                    var score = rank.CompareTo(best);
                    if (score > 0) { best = rank; name = Name(project); }
                    else if (score == 0 && name != Name(project)) name = null;
                }
            }
            return name;
        }
    }

    private static string PathKey(string? value)
    {
        var path = value?.Replace('\\', '/') ?? "";
        if (path.StartsWith("//?/UNC/", StringComparison.OrdinalIgnoreCase)) path = "//" + path[8..];
        else if (path.StartsWith("//?/", StringComparison.Ordinal)) path = path[4..];
        if (path.Length > 1) path = path.TrimEnd('/');
        return path.StartsWith("//", StringComparison.Ordinal) || (path.Length >= 2 && path[1] == ':') ? path.ToLowerInvariant() : path;
    }

    private static string? Field(JsonNode? node, string key) =>
        node is JsonObject obj && obj[key] is JsonValue field && field.TryGetValue<string>(out var text) &&
        !string.IsNullOrWhiteSpace(text) ? text : null;

    private static string Clean(string? value, int limit) =>
        Limit(string.Join(' ', (value ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)), limit);

    private static string Limit(string text, int limit) => text.Length <= limit ? text :
        text[..(char.IsHighSurrogate(text[limit - 2]) ? limit - 2 : limit - 1)] + "…";

    // Existing Android clients already show preview in both collapsed and expanded notifications.
    public static string Body(string label, string? question) =>
        string.IsNullOrEmpty(question) ? label : Limit(label + "\n" + question, 240);
}
