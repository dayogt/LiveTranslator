using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;

namespace LiveTranslator.Windows.Services;

public sealed record WritingStyleOption(string Id, string DisplayName, string PromptInstruction);

public sealed record AiProviderPreset(string Id, string DisplayName, string DefaultUrl, string DefaultModel, bool RequiresKey);

public sealed class AiConfig
{
    public string Provider { get; set; } = "deepseek";
    public string BaseUrl { get; set; } = "https://api.deepseek.com/v1/chat/completions";
    public string Model { get; set; } = "deepseek-chat";
    public string ApiKey { get; set; } = "";

    public bool IsConfigured =>
        !string.IsNullOrWhiteSpace(BaseUrl)
        && !string.IsNullOrWhiteSpace(Model)
        && (Provider == "ollama" || !string.IsNullOrWhiteSpace(ApiKey));

    private static string ConfigPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "LiveTranslator",
        "ai-config.json");

    public static AiConfig Load()
    {
        try
        {
            if (File.Exists(ConfigPath))
            {
                var json = File.ReadAllText(ConfigPath);
                return JsonSerializer.Deserialize<AiConfig>(json) ?? new AiConfig();
            }
        }
        catch { }
        return new AiConfig();
    }

    public void Save()
    {
        var dir = Path.GetDirectoryName(ConfigPath)!;
        Directory.CreateDirectory(dir);
        var json = JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true });
        File.WriteAllText(ConfigPath, json);
    }
}

public sealed record DiffSegment(string Text, DiffKind Kind);
public enum DiffKind { Equal, Deleted, Added }

public sealed record WritingResult(
    string OriginalText,
    string CorrectedText,
    IReadOnlyList<string> Notes,
    string EngineLabel,
    bool UsedAi);

public sealed class WritingAssistantService
{
    public static readonly WritingAssistantService Shared = new();

    public static readonly IReadOnlyList<WritingStyleOption> Styles =
    [
        new("proofread", "拼写与语法纠错", "Fix ONLY spelling, grammar, punctuation, and obvious word-choice errors. Preserve original tone and structure."),
        new("business", "商务邮件润色", "Fix all errors and polish into polite, clear, professional business/email communication."),
        new("natural", "地道自然表达", "Fix all errors and rewrite awkward phrasing so it sounds fluent and native."),
        new("concise", "精简干练", "Fix all errors and make the text tighter, clearer, and more direct without losing key facts."),
        new("formal", "正式学术", "Fix all errors and elevate vocabulary and structure to a formal, objective academic tone.")
    ];

    public static readonly IReadOnlyList<AiProviderPreset> Presets =
    [
        new("deepseek", "DeepSeek (推荐 · 国内直连)", "https://api.deepseek.com/v1/chat/completions", "deepseek-chat", true),
        new("gemini", "Google Gemini (OpenAI 兼容)", "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions", "gemini-2.5-flash", true),
        new("openai", "OpenAI", "https://api.openai.com/v1/chat/completions", "gpt-4o-mini", true),
        new("ollama", "本地 Ollama (离线免费)", "http://localhost:11434/v1/chat/completions", "qwen2.5:7b", false),
        new("custom", "自定义 OpenAI 兼容接口", "https://api.openai.com/v1/chat/completions", "gpt-4o-mini", true)
    ];

    private readonly HttpClient _http = new() { Timeout = TimeSpan.FromSeconds(30) };

    public async Task<WritingResult> ProcessAsync(string text, WritingStyleOption style, CancellationToken ct = default)
    {
        var trimmed = text.Trim();
        if (string.IsNullOrEmpty(trimmed))
            return new WritingResult("", "", [], "", false);

        var cfg = AiConfig.Load();
        if (cfg.IsConfigured)
        {
            try
            {
                return await RunOpenAiCompatibleAsync(trimmed, style, cfg, ct);
            }
            catch (Exception ex) when (style.Id == "proofread")
            {
                var free = await RunLanguageToolAsync(trimmed, style, ct);
                var notes = new List<string> { $"AI 请求失败（{ex.Message}），已自动降级为免费 LanguageTool 纠错。" };
                notes.AddRange(free.Notes);
                return free with { Notes = notes };
            }
        }

        return await RunLanguageToolAsync(trimmed, style, ct);
    }

    public async Task<string> TestConnectionAsync(AiConfig cfg, CancellationToken ct = default)
    {
        var res = await RunOpenAiCompatibleAsync("I has a apple.", Styles[0], cfg, ct);
        return $"连接成功！示例纠错：{res.CorrectedText}";
    }

    private async Task<WritingResult> RunOpenAiCompatibleAsync(string text, WritingStyleOption style, AiConfig cfg, CancellationToken ct)
    {
        var systemPrompt = """
            You are an expert bilingual writing editor and proofreader.
            Keep the same language as the user's input text.
            Return ONLY valid JSON with this exact schema (no markdown fences):
            {"corrected": "the improved text", "notes": ["brief explanation in Chinese"]}
            """ + "\nTask: " + style.PromptInstruction;

        var payload = new
        {
            model = cfg.Model.Trim(),
            temperature = style.Id == "proofread" ? 0.1 : 0.35,
            messages = new[]
            {
                new { role = "system", content = systemPrompt },
                new { role = "user", content = text }
            }
        };

        using var req = new HttpRequestMessage(HttpMethod.Post, cfg.BaseUrl.Trim());
        req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
        if (!string.IsNullOrWhiteSpace(cfg.ApiKey))
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", cfg.ApiKey.Trim());

        using var resp = await _http.SendAsync(req, ct);
        var raw = await resp.Content.ReadAsStringAsync(ct);
        if (!resp.IsSuccessStatusCode)
            throw new InvalidOperationException($"HTTP {(int)resp.StatusCode}: {raw[..Math.Min(200, raw.Length)]}");

        using var doc = JsonDocument.Parse(raw);
        var content = doc.RootElement.GetProperty("choices")[0].GetProperty("message").GetProperty("content").GetString() ?? "";
        var (corrected, notes) = ParseLlmContent(content, text);
        return new WritingResult(text, corrected, notes, $"AI · {cfg.Model}", true);
    }

    private static (string Corrected, List<string> Notes) ParseLlmContent(string raw, string original)
    {
        var cleaned = raw.Trim();
        if (cleaned.StartsWith("```"))
        {
            var nl = cleaned.IndexOf('\n');
            if (nl >= 0) cleaned = cleaned[(nl + 1)..];
            if (cleaned.EndsWith("```")) cleaned = cleaned[..^3];
            cleaned = cleaned.Trim();
        }

        var start = cleaned.IndexOf('{');
        var end = cleaned.LastIndexOf('}');
        var candidate = (start >= 0 && end > start) ? cleaned[start..(end + 1)] : cleaned;

        try
        {
            using var doc = JsonDocument.Parse(candidate);
            if (doc.RootElement.TryGetProperty("corrected", out var corrEl))
            {
                var corrected = corrEl.GetString()?.Trim() ?? original;
                var notes = new List<string>();
                if (doc.RootElement.TryGetProperty("notes", out var notesEl) && notesEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (var n in notesEl.EnumerateArray())
                    {
                        var s = n.GetString()?.Trim();
                        if (!string.IsNullOrEmpty(s)) notes.Add(s);
                    }
                }
                return (corrected, notes);
            }
        }
        catch { }

        return (string.IsNullOrEmpty(cleaned) ? original : cleaned, ["已完成润色"]);
    }

    private async Task<WritingResult> RunLanguageToolAsync(string text, WritingStyleOption style, CancellationToken ct)
    {
        using var form = new FormUrlEncodedContent(new Dictionary<string, string>
        {
            ["text"] = text,
            ["language"] = "auto"
        });
        using var resp = await _http.PostAsync("https://api.languagetool.org/v2/check", form, ct);
        resp.EnsureSuccessStatusCode();
        var raw = await resp.Content.ReadAsStringAsync(ct);

        using var doc = JsonDocument.Parse(raw);
        var matches = doc.RootElement.GetProperty("matches");
        var ops = new List<(int Offset, int Length, string Orig, string Rep, string Msg)>();

        foreach (var m in matches.EnumerateArray())
        {
            int offset = m.GetProperty("offset").GetInt32();
            int length = m.GetProperty("length").GetInt32();
            var reps = m.GetProperty("replacements");
            if (reps.GetArrayLength() == 0 || offset < 0 || length < 0 || offset + length > text.Length) continue;
            var rep = reps[0].GetProperty("value").GetString() ?? "";
            var orig = text.Substring(offset, length);
            if (orig == rep) continue;
            var msg = m.TryGetProperty("shortMessage", out var sm) && !string.IsNullOrEmpty(sm.GetString())
                ? sm.GetString()!
                : m.GetProperty("message").GetString() ?? "建议修改";
            ops.Add((offset, length, orig, rep, msg));
        }

        ops.Sort((a, b) => a.Offset.CompareTo(b.Offset));
        var nonOverlap = new List<(int Offset, int Length, string Orig, string Rep, string Msg)>();
        int lastEnd = 0;
        foreach (var op in ops)
        {
            if (op.Offset >= lastEnd)
            {
                nonOverlap.Add(op);
                lastEnd = op.Offset + op.Length;
            }
        }

        var sb = new StringBuilder(text);
        for (int i = nonOverlap.Count - 1; i >= 0; i--)
        {
            var op = nonOverlap[i];
            sb.Remove(op.Offset, op.Length);
            sb.Insert(op.Offset, op.Rep);
        }

        var notes = nonOverlap.Take(8).Select(o => $"「{o.Orig}」→「{o.Rep}」：{o.Msg}").ToList();
        if (style.Id != "proofread")
            notes.Add($"提示：免费模式仅提供拼写与语法纠错；点击右上角 ⚙️ 配置 DeepSeek / Gemini / OpenAI / Ollama 即可解锁「{style.DisplayName}」。");
        if (notes.Count == 0)
            notes.Add("未发现拼写或语法错误。");

        return new WritingResult(text, sb.ToString(), notes, "LanguageTool (免费)", false);
    }

    public static IReadOnlyList<DiffSegment> ComputeWordDiff(string original, string corrected)
    {
        var a = Tokenize(original);
        var b = Tokenize(corrected);
        int m = a.Count, n = b.Count;
        if (m * n > 250_000) return [new DiffSegment(corrected, DiffKind.Equal)];

        var dp = new int[m + 1, n + 1];
        for (int i = m - 1; i >= 0; i--)
            for (int j = n - 1; j >= 0; j--)
                dp[i, j] = a[i] == b[j] ? dp[i + 1, j + 1] + 1 : Math.Max(dp[i + 1, j], dp[i, j + 1]);

        var result = new List<DiffSegment>();
        int x = 0, y = 0;
        while (x < m && y < n)
        {
            if (a[x] == b[y]) { result.Add(new DiffSegment(b[y], DiffKind.Equal)); x++; y++; }
            else if (dp[x + 1, y] >= dp[x, y + 1]) { result.Add(new DiffSegment(a[x], DiffKind.Deleted)); x++; }
            else { result.Add(new DiffSegment(b[y], DiffKind.Added)); y++; }
        }
        while (x < m) result.Add(new DiffSegment(a[x++], DiffKind.Deleted));
        while (y < n) result.Add(new DiffSegment(b[y++], DiffKind.Added));
        return result;
    }

    private static List<string> Tokenize(string text)
    {
        var list = new List<string>();
        var word = new StringBuilder();
        void Flush() { if (word.Length > 0) { list.Add(word.ToString()); word.Clear(); } }

        foreach (var ch in text)
        {
            bool isCjk = ch is (>= '\u4E00' and <= '\u9FFF') or (>= '\u3040' and <= '\u30FF') or (>= '\uAC00' and <= '\uD7AF');
            bool isWord = char.IsLetterOrDigit(ch) || ch is '\'' or '-';
            if (isCjk) { Flush(); list.Add(ch.ToString()); }
            else if (isWord) { word.Append(ch); }
            else { Flush(); list.Add(ch.ToString()); }
        }
        Flush();
        return list;
    }
}
