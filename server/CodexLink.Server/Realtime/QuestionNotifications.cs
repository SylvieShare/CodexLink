using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace CodexLink.Server.Realtime;

public sealed partial class TaskNotifications
{
    private const int PendingCapacity = 4096;
    private readonly Dictionary<(string ThreadId, string QuestionId), PendingChatQuestion> _pending = new();

    public void AddQuestionState(string thread, JsonObject snapshot)
    {
        lock (_gate)
        {
            snapshot["dismissedQuestionIds"] = new JsonArray(dismissals.ForThread(thread).Select(id => (JsonNode?)JsonValue.Create(id)).ToArray());
            var previews = _history.Where(n => n.ThreadId == thread && n.Status == "question")
                .ToDictionary(n => n.QuestionId!, n => n.Preview);
            snapshot["pendingQuestionReminders"] = new JsonArray(_pending.Values.Where(q => q.ThreadId == thread)
                .Select(q => (JsonNode?)Json.Object(("id", q.QuestionId), ("preview", previews.GetValueOrDefault(q.QuestionId)))).ToArray());
        }
    }

    public async Task DismissAsync(string thread, string id)
    {
        if (id is not { Length: > 0 and <= 1024 }) throw new ApiException(400, "invalid_question", "Укажите вопрос.");
        var native = id.StartsWith("native:", StringComparison.Ordinal);
        if (native)
        {
            if (!Guid.TryParseExact(id[7..], "N", out _)) throw new ApiException(400, "invalid_question", "Некорректный идентификатор запроса.");
            await rpc.SkipUserInputAsync(thread, id[7..]);
        }
        else
        {
            id = QuestionDismissals.CanonicalAsyncId(id);
            await dismissals.AddAsync(thread, id);
        }
        lock (_gate)
        {
            ResolveQuestions(n => n.ThreadId == thread && n.QuestionId == id);
            // Also covers historical cards the gateway never saw live or no longer retains.
            events.Publish("thread/question/dismissed", Json.Object(("threadId", thread), ("questionId", id),
                ("hasPendingQuestion", _pending.Values.Any(q => q.ThreadId == thread))));
        }
    }

    public void MarkQuestionRows(JsonNode? list)
    {
        if (list?["data"] is not JsonArray rows) return;
        lock (_gate)
        {
            var pending = _pending.Values.Select(q => q.ThreadId).ToHashSet(StringComparer.Ordinal);
            foreach (var row in rows.OfType<JsonObject>())
                row["hasPendingQuestion"] = row.String("id") is { } id && pending.Contains(id);
        }
    }

    private void PublishQuestionState(string threadId, bool pending) =>
        events.Publish("thread/questions/changed", Json.Object(("threadId", threadId), ("hasPendingQuestion", pending)));

    private static string QuestionNoticeId(string thread, string question, string status) =>
        "q:" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(thread + "\n" + question))) + ":" + status;

    private static bool ValidNotice(TaskNotice n) => n.QuestionId is null
        ? n.Id == n.ThreadId + ":" + n.TurnId && n.Status is "completed" or "failed" && n.Preview is null
        : n.QuestionId.Length is > 0 and <= 1024 && n.Status is "question" or "resolved" &&
          n.Id == QuestionNoticeId(n.ThreadId, n.QuestionId, n.Status) && (n.Preview?.Length ?? 0) <= 240;

    private void AddNotice(TaskNotice notice)
    {
        foreach (var expired in _history.Where(n => DateTimeOffset.UtcNow - n.CompletedAt > Retention).ToArray())
        {
            _discardedThrough = Math.Max(_discardedThrough, expired.Sequence);
            _history.Remove(expired);
        }
        _history.Add(notice);
        if (_history.Count > Capacity)
        {
            var count = _history.Count - Capacity;
            _discardedThrough = Math.Max(_discardedThrough, _history[count - 1].Sequence);
            _history.RemoveRange(0, count);
        }
        var changed = _changed;
        _changed = NewSignal();
        changed.TrySetResult();
        _dirty.Writer.TryWrite(true);
    }

    private void Question(string? thread, string? turn, string question, string preview)
    {
        if (string.IsNullOrEmpty(thread) || string.IsNullOrEmpty(turn) || thread.Length > 256 || turn.Length > 256 || question.Length > 1024) return;
        if (dismissals.Contains(thread, question) || _pending.ContainsKey((thread, question)) || _history.Any(n => n.ThreadId == thread && n.QuestionId == question)) return;
        if (_pending.Count >= PendingCapacity)
        {
            var evicted = _pending.Values.First();
            _pending.Remove((evicted.ThreadId, evicted.QuestionId));
            if (evicted.ThreadId != thread && !_pending.Values.Any(q => q.ThreadId == evicted.ThreadId))
                PublishQuestionState(evicted.ThreadId, false);
        }
        var first = !_pending.Values.Any(q => q.ThreadId == thread);
        _pending[(thread, question)] = new(thread, turn, question);
        if (first) PublishQuestionState(thread, true);
        preview = string.Join(' ', preview.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        if (preview.Length > 240) preview = preview[..(char.IsHighSurrogate(preview[238]) ? 238 : 239)] + "…";
        if (preview.Length == 0) preview = "Откройте чат, чтобы ответить на вопрос.";
        AddNotice(new(++_sequence, QuestionNoticeId(thread, question, "question"), thread, turn, "question", DateTimeOffset.UtcNow, question, preview));
    }

    private void ResolveQuestions(Func<PendingChatQuestion, bool> matches)
    {
        var resolved = _pending.Values.Where(matches).ToArray();
        foreach (var notice in resolved)
        {
            // Replace the earlier alert so reconnect replay cannot briefly
            // re-alert a question that has already been answered elsewhere.
            _pending.Remove((notice.ThreadId, notice.QuestionId));
            events.Publish("thread/question/resolved", Json.Object(("threadId", notice.ThreadId), ("questionId", notice.QuestionId)));
            _history.RemoveAll(n => n.ThreadId == notice.ThreadId && n.QuestionId == notice.QuestionId);
            AddNotice(new(++_sequence, QuestionNoticeId(notice.ThreadId, notice.QuestionId, "resolved"),
                notice.ThreadId, notice.TurnId, "resolved", DateTimeOffset.UtcNow, notice.QuestionId));
        }
        foreach (var thread in resolved.Select(q => q.ThreadId).Distinct())
            if (!_pending.Values.Any(q => q.ThreadId == thread)) PublishQuestionState(thread, false);
    }

    private void CaptureQuestions(string method, JsonNode? parameters)
    {
        var thread = parameters.String("threadId");
        if (method == "approval/requested" && parameters.String("method") == "item/tool/requestUserInput")
        {
            var p = parameters?["params"];
            if (p?["questions"] is not JsonArray questions) return;
            var preview = string.Join(". ", questions.Take(16).Select(q => q?["isSecret"]?.GetValue<bool>() == true ? "Личный вопрос. Откройте чат для просмотра" : q.String("question") ?? ""));
            Question(p.String("threadId"), p.String("turnId"), "native:" + parameters.String("id"), preview);
        }
        else if (method == "approval/resolved") ResolveQuestions(n => n.QuestionId == "native:" + parameters.String("id"));
        else if (method == "runtime/stopped") ResolveQuestions(n => n.QuestionId!.StartsWith("native:", StringComparison.Ordinal));
        else if (method == "thread/archived") ResolveQuestions(n => n.ThreadId == thread);
        else if (method is "item/started" or "item/completed")
        {
            var item = parameters?["item"];
            if (method == "item/completed" && item.String("type") == "agentMessage" && item?["questions"] is JsonArray questions && item.String("id") is { Length: > 0 and <= 256 } itemId)
            {
                for (var index = 0; index < Math.Min(16, questions.Count); index++)
                {
                    var questionId = Json.Compact(new JsonArray("request_user_input_async", itemId, index));
                    Question(thread, parameters.String("turnId"), questionId,
                        questions[index]?["isSecret"]?.GetValue<bool>() == true ? "Личный вопрос. Откройте чат для просмотра" : questions[index].String("title") ?? "");
                }
            }
            else if (item.String("type") == "userMessage") ResolveAsyncReplies(thread, item?["content"] as JsonArray);
        }
    }

    private void ResolveAsyncReplies(string? thread, JsonArray? content)
    {
        var parts = content?.Where(p => p.String("type") is not ("skill" or "mention")).ToArray();
        if (parts is not { Length: 1 } || parts[0].String("type") != "text") return;
        var text = (parts[0].String("text") ?? "").Trim();
        if (text.StartsWith("# Context from my IDE setup:\n", StringComparison.Ordinal))
            text = text.Split("\n## My request for Codex:\n").Last().Trim();
        const string open = "<send_user_message_question_reply>", close = "</send_user_message_question_reply>";
        if (!text.StartsWith(open, StringComparison.Ordinal) || !text.EndsWith(close, StringComparison.Ordinal)) return;
        try
        {
            var decoded = JsonNode.Parse(text[open.Length..^close.Length]);
            var replies = decoded is JsonArray array ? array.ToArray() : [decoded];
            if (replies.Any(r => r?["questionItemId"] is not JsonValue q || !q.TryGetValue<string>(out _) ||
                r?["question"] is not JsonValue t || !t.TryGetValue<string>(out _) || r?["answer"] is not JsonValue a || !a.TryGetValue<string>(out _))) return;
            foreach (var reply in replies)
            {
                var id = reply.String("questionItemId");
                ResolveQuestions(n => n.ThreadId == thread && !n.QuestionId!.StartsWith("native:", StringComparison.Ordinal) && AsyncMatches(n.QuestionId, id));
            }
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { }
    }

    private static bool AsyncMatches(string question, string? answered)
    {
        var id = JsonNode.Parse(question) as JsonArray;
        if (id?[1]?.GetValue<string>() == answered) return true; // Older clients answered a complete question group.
        try { return JsonNode.DeepEquals(id, JsonNode.Parse(answered ?? "")); }
        catch (JsonException) { return false; }
    }
}
