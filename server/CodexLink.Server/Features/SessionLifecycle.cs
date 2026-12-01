using System.Text.Json.Nodes;

namespace CodexLink.Server.Features;

public sealed partial class SessionService
{
    public async Task SetNameAsync(string id, SetThreadNameRequest request, CancellationToken ct)
    {
        var name = request.Name?.Trim();
        if (string.IsNullOrEmpty(name) || name.Any(char.IsControl))
            throw new ApiException(400, "invalid_thread_name", "Введите название чата в одну строку.");
        await AuthorizeAsync(id, ct);
        await _rpc.CallAsync("thread/name/set", Json.Object(("threadId", id), ("name", name)), ct);
    }

    public Task<JsonNode?> ArchiveAsync(string id, ThreadActionRequest request, string device) =>
        _operations.RunAsync(device, request.RequestId, "archive:" + id, async () =>
        {
            await AuthorizeAsync(id);
            var session = _sessions[id];
            await session.Gate.WaitAsync();
            try
            {
                if (!session.Archived)
                    await _rpc.CallAsync("thread/archive", Json.Object(("threadId", id)));
                session.Archived = true;
                session.Closed = true;
                session.CloseRequested = false;
                session.Loaded = false;
                session.ActiveTurn = null;
                session.ControlReason = "Чат в архиве. Сначала восстановите его.";
                var result = Json.Object(("threadId", id), ("state", "archived"));
                _events.Publish("thread/lifecycle/changed", result);
                return result;
            }
            finally { session.Gate.Release(); }
        });

    public Task<JsonNode?> CloseAsync(string id, ThreadActionRequest request, string device) =>
        _operations.RunAsync(device, request.RequestId, "close:" + id, async () =>
        {
            await AuthorizeAsync(id);
            var session = _sessions[id];
            await session.Gate.WaitAsync();
            try
            {
                // A refresh must not resubscribe while native unload is pending.
                // Explicitly opening the conversation clears this barrier.
                var closeVersion = session.CloseEventVersion;
                JsonNode? response;
                try { response = await _rpc.CallAsync("thread/unsubscribe", Json.Object(("threadId", id))); }
                catch (ApiException e) when (e.Code is "rpc_timeout" or "codex_disconnected")
                {
                    // The peer may have accepted unsubscribe before the response was lost.
                    // Keep refresh from silently undoing it; only an explicit reopen resumes.
                    session.Closed = true;
                    session.Loaded = false;
                    session.CloseRequested = true;
                    session.ControlReason = "Не удалось подтвердить закрытие. Обновите список или откройте чат снова.";
                    throw;
                }
                var status = response.String("status");
                if (status == "notSubscribed")
                    throw new ApiException(409, "thread_not_subscribed", "Этот шлюз не управляет чатом. Закройте чат в клиенте, который им управляет.");
                if (status is not ("unsubscribed" or "notLoaded"))
                    throw new ApiException(502, "invalid_close_result", "Не удалось подтвердить закрытие. Обновите состояние чата.");
                session.Closed = true;
                session.Loaded = false;
                session.CloseRequested = status != "notLoaded" && session.CloseEventVersion == closeVersion;
                if (!session.CloseRequested) session.ActiveTurn = null;
                session.ControlReason = "Чат закрыт или закрывается. Для продолжения откройте его снова.";
                var result = Json.Object(("threadId", id), ("state", session.CloseRequested ? "closing" : "closed"));
                _events.Publish("thread/lifecycle/changed", result);
                return result;
            }
            finally { session.Gate.Release(); }
        });
}
