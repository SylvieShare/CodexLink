using System.Text.Json.Nodes;
using CodexLink.Server.Codex;
using CodexLink.Server.Realtime;

namespace CodexLink.Server.Features;

public sealed class SharedChatPermissions
{
    private readonly string _file;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private volatile string _selected;

    public SharedChatPermissions(Configuration config)
    {
        _file = Path.Combine(config.DataDirectory, "chat-permissions.json");
        _selected = File.Exists(_file)
            ? JsonNode.Parse(File.ReadAllText(_file)).String("preset")
                ?? throw new InvalidDataException("В настройках доступа отсутствует режим.")
            : "inherit";
        _ = PermissionModes.Label(_selected);
    }

    public string? Preset
    {
        get
        {
            var selected = _selected;
            return selected == "inherit" ? null : selected;
        }
    }

    public JsonObject Current() => Describe(_selected);
    private static JsonObject Describe(string value) =>
        Json.Object(("preset", value), ("label", PermissionModes.Label(value)));

    public async Task<JsonObject> OptionsAsync(CodexRpc rpc, CancellationToken ct)
    {
        var options = await PermissionModes.OptionsAsync(rpc, Path.GetDirectoryName(_file)!, ct);
        options.Insert(0, Json.Object(("id", "inherit"), ("label", PermissionModes.Label("inherit")),
            ("description", "Сохранять текущие права каждого чата."), ("allowed", true)));
        return Json.Object(("current", Current()), ("options", options));
    }

    public async Task<JsonObject> SaveAsync(string preset, CodexRpc rpc, EventHub events)
    {
        var result = Describe(preset);
        await _gate.WaitAsync();
        try
        {
            if (preset != "inherit") await PermissionModes.RequireAllowedAsync(rpc, Path.GetDirectoryName(_file)!, preset);
            await Configuration.WritePrivateAsync(_file, Json.Compact(Json.Object(("preset", preset))));
            _selected = preset;
            events.Publish("settings/chatPermissions/updated", result);
            return result;
        }
        finally { _gate.Release(); }
    }
}
