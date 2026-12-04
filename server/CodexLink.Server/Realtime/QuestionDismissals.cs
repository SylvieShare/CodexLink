using System.Text.Json;
using System.Text.Json.Nodes;

namespace CodexLink.Server.Realtime;

// Ordinary chat replies are not necessarily answers. Persist only the async question
// IDs the user explicitly dismissed, independently of the bounded notification journal.
public sealed class QuestionDismissals
{
    private readonly string _file;
    private readonly SemaphoreSlim _writer = new(1, 1);
    private volatile Dictionary<string, string[]> _threads;

    public QuestionDismissals(Configuration config)
    {
        _file = Path.Combine(config.DataDirectory, "dismissed-questions.json");
        _threads = File.Exists(_file)
            ? JsonSerializer.Deserialize(File.ReadAllText(_file), JsonContext.Default.DictionaryStringStringArray)
                ?? throw new InvalidDataException("Не удалось прочитать снятые вопросы.")
            : new(StringComparer.Ordinal);
    }

    public string[] ForThread(string thread) => _threads.GetValueOrDefault(thread) ?? [];
    public bool Contains(string thread, string question) => Array.IndexOf(ForThread(thread), question) >= 0;

    public async Task AddAsync(string thread, string question)
    {
        await _writer.WaitAsync();
        try
        {
            if (Contains(thread, question)) return;
            var next = new Dictionary<string, string[]>(_threads, StringComparer.Ordinal) {
                [thread] = [.. ForThread(thread), question]
            };
            await Configuration.WritePrivateAsync(_file, JsonSerializer.Serialize(next, JsonContext.Default.DictionaryStringStringArray));
            _threads = next;
        }
        finally { _writer.Release(); }
    }

    public static string CanonicalAsyncId(string id)
    {
        try
        {
            if (JsonNode.Parse(id) is JsonArray { Count: 3 } parts &&
                parts[0] is JsonValue kind && kind.TryGetValue<string>(out var tag) && tag == "request_user_input_async" &&
                parts[1] is JsonValue item && item.TryGetValue<string>(out var source) && source.Length is > 0 and <= 256 &&
                parts[2] is JsonValue number && number.TryGetValue<int>(out var index) && index >= 0)
                return Json.Compact(new JsonArray(tag, source, index));
        }
        catch (JsonException) { }
        throw new ApiException(400, "invalid_question", "Некорректный идентификатор вопроса.");
    }
}
