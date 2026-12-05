using System.Net.Http;
using System.Text.Json;

namespace LiveTranslator.Windows.Services;

public sealed record TargetLanguageOption(string Code, string DisplayName, string ShortLabel);

public sealed record TranslationResult(string TranslatedText, string SourceLang, string TargetLang);

public sealed class TranslatorEngine
{
    public static readonly TranslatorEngine Shared = new();

    public static readonly IReadOnlyList<TargetLanguageOption> AllLanguages =
    [
        new("auto", "Auto (CN ↔ EN / Others → CN)", "Auto"),
        new("zh-CN", "简体中文 (Simplified Chinese)", "简体中文"),
        new("zh-TW", "繁體中文 (Traditional Chinese)", "繁體中文"),
        new("en", "English (英语)", "English"),
        new("ja", "日本語 (日语)", "日本語"),
        new("ko", "한국어 (韩语)", "한국어"),
        new("es", "Español (西班牙语)", "Español"),
        new("fr", "Français (法语)", "Français"),
        new("de", "Deutsch (德语)", "Deutsch"),
        new("ru", "Русский (俄语)", "Русский"),
        new("pt", "Português (葡萄牙语)", "Português"),
        new("it", "Italiano (意大利语)", "Italiano"),
        new("vi", "Tiếng Việt (越南语)", "Tiếng Việt"),
        new("th", "ไทย (泰语)", "ไทย"),
        new("ar", "العربية (阿拉伯语)", "العربية"),
        new("nl", "Nederlands (荷兰语)", "Nederlands")
    ];

    private readonly HttpClient _http;

    private TranslatorEngine()
    {
        _http = new HttpClient { Timeout = TimeSpan.FromSeconds(12) };
        _http.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64)");
    }

    public async Task<TranslationResult> TranslateAsync(string text, string targetCode, CancellationToken ct = default)
    {
        var trimmed = text.Trim();
        if (string.IsNullOrEmpty(trimmed))
            return new TranslationResult("", "auto", targetCode);

        var resolvedTarget = ResolveTargetLanguage(trimmed, targetCode);
        try
        {
            return await TranslateViaGoogleAsync(trimmed, resolvedTarget, ct);
        }
        catch
        {
            return await TranslateViaMyMemoryAsync(trimmed, resolvedTarget, ct);
        }
    }

    private static string ResolveTargetLanguage(string text, string targetCode)
    {
        if (targetCode != "auto") return targetCode;
        int cjkCount = 0;
        bool hasKana = false;
        foreach (var ch in text)
        {
            if (ch is >= '\u3040' and <= '\u30FF') hasKana = true;
            if (ch is >= '\u4E00' and <= '\u9FFF') cjkCount++;
        }
        if (hasKana) return "zh-CN";
        return cjkCount > 0 && cjkCount * 3 >= text.Length ? "en" : "zh-CN";
    }

    private async Task<TranslationResult> TranslateViaGoogleAsync(string text, string targetLang, CancellationToken ct)
    {
        var url = $"https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl={Uri.EscapeDataString(targetLang)}&dt=t&q={Uri.EscapeDataString(text)}";
        using var resp = await _http.GetAsync(url, ct);
        resp.EnsureSuccessStatusCode();
        var body = await resp.Content.ReadAsStringAsync(ct);

        using var doc = JsonDocument.Parse(body);
        var root = doc.RootElement;
        var chunks = root[0];
        var parts = new List<string>();
        foreach (var item in chunks.EnumerateArray())
        {
            if (item.GetArrayLength() > 0 && item[0].ValueKind == JsonValueKind.String)
                parts.Add(item[0].GetString() ?? "");
        }

        var detected = root.GetArrayLength() > 2 && root[2].ValueKind == JsonValueKind.String
            ? root[2].GetString() ?? "auto"
            : "auto";
        return new TranslationResult(string.Concat(parts), detected, targetLang);
    }

    private async Task<TranslationResult> TranslateViaMyMemoryAsync(string text, string targetLang, CancellationToken ct)
    {
        var src = targetLang == "en" ? "zh-CN" : "en";
        var url = $"https://api.mymemory.translated.net/get?q={Uri.EscapeDataString(text)}&langpair={src}|{targetLang}";
        using var resp = await _http.GetAsync(url, ct);
        resp.EnsureSuccessStatusCode();
        var body = await resp.Content.ReadAsStringAsync(ct);

        using var doc = JsonDocument.Parse(body);
        var translated = doc.RootElement.GetProperty("responseData").GetProperty("translatedText").GetString() ?? text;
        return new TranslationResult(translated, src, targetLang);
    }
}
