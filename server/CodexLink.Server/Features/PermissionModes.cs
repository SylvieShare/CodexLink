using System.Text.Json.Nodes;
using CodexLink.Server.Codex;

namespace CodexLink.Server.Features;

/// <summary>Four explicit presets over Codex's sandbox and approval controls.</summary>
public static class PermissionModes
{
    private sealed record Mode(string Id, string Label, string Description, string Profile, string Policy, string Reviewer, string Sandbox);
    private static readonly Mode[] Modes =
    [
        new("read-only", "Только чтение", "Для записи и доступа за пределы изолированной среды требуется ваше разрешение.", ":read-only", "on-request", "user", "read-only"),
        new("default", "Стандартные", "Можно читать и изменять файлы проекта и выполнять команды. Для выхода за пределы изолированной среды требуется разрешение.", ":workspace", "on-request", "user", "workspace-write"),
        new("auto-review", "Автопроверка", "Работа в пределах проекта. Система Codex проверяет запросы на дополнительные права.", ":workspace", "on-request", "auto_review", "workspace-write"),
        new("full-access", "Полный доступ", "Доступны файлы компьютера и сеть без обычных подтверждений и изоляции. Включайте только для доверенных задач.", ":danger-full-access", "never", "user", "danger-full-access")
    ];

    public static string Label(string preset) => preset == "inherit" ? "Как настроено в Codex"
        : Modes.FirstOrDefault(m => m.Id == preset)?.Label
            ?? throw new ApiException(400, "invalid_permissions", "Неизвестный режим доступа.");

    public static async Task RequireAllowedAsync(CodexRpc rpc, string path, string preset)
    {
        var options = await OptionsAsync(rpc, path);
        if (!options.Any(o => o.String("id") == preset && o?["allowed"]?.GetValue<bool>() == true))
            throw new ApiException(403, "permissions_not_allowed", "Политика Codex запрещает выбранные права для этой рабочей папки.");
    }

    public static JsonObject Parameters(string? preset)
    {
        var mode = Modes.FirstOrDefault(m => m.Id == preset)
            ?? throw new ApiException(400, "invalid_permissions", "Выберите один из четырёх режимов доступа.");
        return Json.Object(("permissions", mode.Profile), ("approvalPolicy", mode.Policy), ("approvalsReviewer", mode.Reviewer));
    }

    public static JsonObject Read(JsonNode? settings)
    {
        var sandbox = settings?["sandboxPolicy"] ?? settings?["sandbox"];
        var profile = settings?["activePermissionProfile"].String("id");
        var policy = settings?["approvalPolicy"];
        var reviewer = settings.String("approvalsReviewer");
        var kind = sandbox.String("type");
        // Preserve custom profiles and approval policies; never call them a preset.
        var inferredProfile = profile ?? (kind switch
        {
            "readOnly" when sandbox?["networkAccess"]?.GetValue<bool>() != true => ":read-only",
            "workspaceWrite" when sandbox?["networkAccess"]?.GetValue<bool>() != true && sandbox?["writableRoots"] is JsonArray { Count: 0 } => ":workspace",
            "dangerFullAccess" => ":danger-full-access",
            _ => null
        });
        var mode = Modes.FirstOrDefault(m => m.Profile == inferredProfile &&
            kind == (m.Sandbox switch { "read-only" => "readOnly", "workspace-write" => "workspaceWrite", _ => "dangerFullAccess" }) &&
            (kind == "dangerFullAccess" || sandbox?["networkAccess"]?.GetValue<bool>() != true) &&
            JsonNode.DeepEquals(policy, JsonValue.Create(m.Policy)) && m.Reviewer == reviewer);
        return Json.Object(("preset", mode?.Id), ("label", mode?.Label ?? (sandbox is null ? "Права неизвестны" : "Свои настройки доступа")),
            ("approvalPolicy", policy.Copy()), ("approvalsReviewer", reviewer), ("sandboxPolicy", sandbox.Copy()),
            ("activePermissionProfile", settings?["activePermissionProfile"].Copy()));
    }

    public static async Task<JsonArray> OptionsAsync(CodexRpc rpc, string cwd, CancellationToken ct = default)
    {
        var profilesTask = rpc.CallAsync("permissionProfile/list", Json.Object(("cwd", cwd), ("limit", 100)), ct);
        var requirementsTask = rpc.CallAsync("configRequirements/read", new JsonObject(), ct);
        await Task.WhenAll(profilesTask, requirementsTask);
        var profiles = (await profilesTask)?["data"]?.AsArray();
        var requirements = (await requirementsTask)?["requirements"];
        var options = new JsonArray();
        foreach (var mode in Modes)
        {
            var available = profiles?.Any(p => p.String("id") == mode.Profile && p?["allowed"]?.GetValue<bool>() == true) == true;
            var allowed = available && Allows(requirements?["allowedApprovalPolicies"], mode.Policy) &&
                Allows(requirements?["allowedApprovalsReviewers"], mode.Reviewer) &&
                Allows(requirements?["allowedSandboxModes"], mode.Sandbox);
            options.Add((JsonNode)Json.Object(("id", mode.Id), ("label", mode.Label), ("description", mode.Description),
                ("allowed", allowed), ("reason", allowed ? null : "Текущая среда или политика управления запрещает эти права.")));
        }
        return options;
    }

    private static bool Allows(JsonNode? values, string expected) => values is not JsonArray array ||
        array.Any(value => JsonNode.DeepEquals(value, JsonValue.Create(expected)));
}
