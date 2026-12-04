import Cocoa
import Foundation

enum WritingStyle: String, CaseIterable {
    case proofread = "proofread"
    case business = "business"
    case natural = "natural"
    case concise = "concise"
    case formal = "formal"

    var displayName: String {
        switch self {
        case .proofread: return "拼写与语法纠错"
        case .business: return "商务邮件润色"
        case .natural: return "地道自然表达"
        case .concise: return "精简干练"
        case .formal: return "正式学术"
        }
    }

    var systemPrompt: String {
        let base = """
        You are an expert bilingual writing editor and proofreader.
        Keep the same language as the user's input text (do NOT translate unless mixed errors require fixing).
        Return ONLY valid JSON with this exact schema (no markdown code fences):
        {"corrected": "the improved text", "notes": ["brief explanation 1 in Chinese", "brief explanation 2 in Chinese"]}
        If the text has no issues and needs no changes, return the original text in "corrected" and ["原文拼写与语法正确，无需修改。"] in "notes".
        """
        switch self {
        case .proofread:
            return base + "\nTask: Fix ONLY spelling, grammar, punctuation, and obvious word-choice errors. Preserve the author's original tone, structure, and meaning as closely as possible."
        case .business:
            return base + "\nTask: Fix all spelling/grammar errors and polish the text into polite, clear, professional business/email communication suitable for clients and colleagues."
        case .natural:
            return base + "\nTask: Fix all spelling/grammar errors and rewrite awkward or non-native phrasing so it sounds fluent, idiomatic, and natural to a native speaker."
        case .concise:
            return base + "\nTask: Fix all spelling/grammar errors and make the text tighter, clearer, and more direct by removing fluff and redundancy while preserving all key facts."
        case .formal:
            return base + "\nTask: Fix all spelling/grammar errors and elevate the vocabulary and structure to a formal, objective, academic/official tone."
        }
    }
}

enum AIProviderPreset: String, CaseIterable {
    case deepseek = "deepseek"
    case gemini = "gemini"
    case openai = "openai"
    case ollama = "ollama"
    case custom = "custom"

    var displayName: String {
        switch self {
        case .deepseek: return "DeepSeek (推荐 · 国内直连)"
        case .gemini: return "Google Gemini (OpenAI 兼容)"
        case .openai: return "OpenAI"
        case .ollama: return "本地 Ollama (离线免费)"
        case .custom: return "自定义 OpenAI 兼容接口"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com/v1/chat/completions"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        case .openai: return "https://api.openai.com/v1/chat/completions"
        case .ollama: return "http://localhost:11434/v1/chat/completions"
        case .custom: return "https://api.openai.com/v1/chat/completions"
        }
    }

    var defaultModel: String {
        switch self {
        case .deepseek: return "deepseek-chat"
        case .gemini: return "gemini-2.5-flash"
        case .openai: return "gpt-4o-mini"
        case .ollama: return "qwen2.5:7b"
        case .custom: return "gpt-4o-mini"
        }
    }

    var requiresAPIKey: Bool {
        self != .ollama
    }
}

struct AIConfig {
    private static let providerKey = "LiveTranslator.AI.Provider"
    private static let baseURLKey = "LiveTranslator.AI.BaseURL"
    private static let modelKey = "LiveTranslator.AI.Model"
    private static let apiKeyKey = "LiveTranslator.AI.APIKey"

    var provider: AIProviderPreset
    var baseURL: String
    var model: String
    var apiKey: String

    var isConfigured: Bool {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, !trimmedModel.isEmpty else { return false }
        if provider.requiresAPIKey {
            return !trimmedKey.isEmpty
        }
        return true
    }

    static func load() -> AIConfig {
        let defaults = UserDefaults.standard
        let providerRaw = defaults.string(forKey: providerKey) ?? AIProviderPreset.deepseek.rawValue
        let provider = AIProviderPreset(rawValue: providerRaw) ?? .deepseek
        let baseURL = defaults.string(forKey: baseURLKey) ?? provider.defaultBaseURL
        let model = defaults.string(forKey: modelKey) ?? provider.defaultModel
        let apiKey = defaults.string(forKey: apiKeyKey) ?? ""
        return AIConfig(provider: provider, baseURL: baseURL, model: model, apiKey: apiKey)
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(provider.rawValue, forKey: Self.providerKey)
        defaults.set(baseURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.baseURLKey)
        defaults.set(model.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.modelKey)
        defaults.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.apiKeyKey)
    }
}

struct WritingResult {
    let originalText: String
    let correctedText: String
    let notes: [String]
    let engineLabel: String
    let usedAI: Bool
}

final class WritingAssistantService {
    static let shared = WritingAssistantService()

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 35
        self.session = URLSession(configuration: cfg)
    }

    func process(
        _ text: String,
        style: WritingStyle,
        completion: @escaping (Result<WritingResult, Error>) -> Void
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion(.success(WritingResult(
                originalText: "",
                correctedText: "",
                notes: [],
                engineLabel: "",
                usedAI: false
            )))
            return
        }

        let config = AIConfig.load()
        if config.isConfigured {
            runOpenAICompatible(trimmed, style: style, config: config) { [weak self] aiResult in
                switch aiResult {
                case .success(let res):
                    completion(.success(res))
                case .failure(let aiError):
                    // If proofread mode, fallback to free LanguageTool + NSSpellChecker
                    if style == .proofread, let self = self {
                        self.runFreeProofread(trimmed, style: style, fallbackNote: "AI 请求失败（\(aiError.localizedDescription)），已自动切换免费拼写语法纠错。", completion: completion)
                    } else {
                        completion(.failure(aiError))
                    }
                }
            }
        } else {
            runFreeProofread(trimmed, style: style, fallbackNote: nil, completion: completion)
        }
    }

    func testConnection(config: AIConfig, completion: @escaping (Result<String, Error>) -> Void) {
        runOpenAICompatible("I has a apple.", style: .proofread, config: config) { result in
            switch result {
            case .success(let res):
                completion(.success("连接成功！示例纠错：\(res.correctedText)"))
            case .failure(let err):
                completion(.failure(err))
            }
        }
    }

    // MARK: - OpenAI-Compatible LLM (DeepSeek / Gemini / OpenAI / Ollama / Custom)

    private func runOpenAICompatible(
        _ text: String,
        style: WritingStyle,
        config: AIConfig,
        completion: @escaping (Result<WritingResult, Error>) -> Void
    ) {
        guard let url = URL(string: config.baseURL) else {
            completion(.failure(makeError("无效的 API 地址：\(config.baseURL)")))
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.apiKey.isEmpty {
            req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }

        let payload: [String: Any] = [
            "model": config.model,
            "temperature": style == .proofread ? 0.1 : 0.35,
            "messages": [
                ["role": "system", "content": style.systemPrompt],
                ["role": "user", "content": text]
            ]
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion(.failure(makeError("无法构造请求数据")))
            return
        }
        req.httpBody = body

        session.dataTask(with: req) { [weak self] data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data = data else {
                completion(.failure(self?.makeError("服务器未返回数据") ?? NSError()))
                return
            }
            if statusCode < 200 || statusCode >= 300 {
                let errMsg = Self.extractAPIErrorMessage(from: data) ?? "HTTP \(statusCode)"
                completion(.failure(self?.makeError(errMsg) ?? NSError()))
                return
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let message = first["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                completion(.failure(self?.makeError("无法解析 AI 返回内容") ?? NSError()))
                return
            }

            let parsed = Self.parseLLMContent(content, original: text)
            let engineName = "AI · \(config.model)"
            completion(.success(WritingResult(
                originalText: text,
                correctedText: parsed.corrected,
                notes: parsed.notes,
                engineLabel: engineName,
                usedAI: true
            )))
        }.resume()
    }

    private static func extractAPIErrorMessage(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any],
           let msg = err["message"] as? String {
            return msg
        }
        return String(data: data, encoding: .utf8)?.prefix(200).description
    }

    private static func parseLLMContent(_ rawContent: String, original: String) -> (corrected: String, notes: [String]) {
        var cleaned = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if cleaned.hasSuffix("```") {
                cleaned = String(cleaned.dropLast(3))
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Try direct JSON parse or extract first {...} block
        let candidates: [String] = {
            var list = [cleaned]
            if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") , start < end {
                list.append(String(cleaned[start...end]))
            }
            return list
        }()

        for candidate in candidates {
            if let data = candidate.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let corrected = obj["corrected"] as? String {
                let notes = (obj["notes"] as? [String])?.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? []
                return (corrected.trimmingCharacters(in: .whitespacesAndNewlines), notes)
            }
        }

        // Fallback: treat entire content as corrected text
        let finalText = cleaned.isEmpty ? original : cleaned
        return (finalText, ["已完成润色"])
    }

    // MARK: - Free Proofread (LanguageTool Public API + macOS Native NSSpellChecker Fallback)

    private func runFreeProofread(
        _ text: String,
        style: WritingStyle,
        fallbackNote: String?,
        completion: @escaping (Result<WritingResult, Error>) -> Void
    ) {
        checkWithLanguageTool(text) { [weak self] ltResult in
            switch ltResult {
            case .success(let (corrected, ltNotes, langLabel)):
                var notes = ltNotes
                if let fb = fallbackNote {
                    notes.insert(fb, at: 0)
                }
                if style != .proofread {
                    notes.append("提示：免费模式仅提供拼写与语法纠错；点击右上角 ⚙️ 配置 DeepSeek / Gemini / OpenAI / Ollama 即可解锁「\(style.displayName)」AI 深度润色。")
                }
                if notes.isEmpty {
                    notes = ["未发现拼写或语法错误。"]
                }
                let label = langLabel.isEmpty ? "LanguageTool (免费)" : "LanguageTool · \(langLabel)"
                completion(.success(WritingResult(
                    originalText: text,
                    correctedText: corrected,
                    notes: notes,
                    engineLabel: label,
                    usedAI: false
                )))
            case .failure:
                // Offline fallback: macOS native NSSpellChecker
                DispatchQueue.main.async {
                    let (corrected, spellNotes) = self?.checkWithNativeSpellChecker(text) ?? (text, [])
                    var notes = spellNotes
                    if let fb = fallbackNote {
                        notes.insert(fb, at: 0)
                    }
                    if style != .proofread {
                        notes.append("提示：当前为离线原生拼写检查；点击右上角 ⚙️ 配置 AI 接口可解锁「\(style.displayName)」。")
                    }
                    if notes.isEmpty {
                        notes = ["未发现明显拼写错误（离线原生检查）。"]
                    }
                    completion(.success(WritingResult(
                        originalText: text,
                        correctedText: corrected,
                        notes: notes,
                        engineLabel: "macOS 原生拼写检查 (离线)",
                        usedAI: false
                    )))
                }
            }
        }
    }

    private func checkWithLanguageTool(
        _ text: String,
        completion: @escaping (Result<(String, [String], String), Error>) -> Void
    ) {
        guard let url = URL(string: "https://api.languagetool.org/v2/check") else {
            completion(.failure(makeError("Invalid LanguageTool URL")))
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("LiveTranslator/1.5", forHTTPHeaderField: "User-Agent")

        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "text", value: text),
            URLQueryItem(name: "language", value: "auto")
        ]
        req.httpBody = components.percentEncodedQuery?.data(using: .utf8)

        session.dataTask(with: req) { [weak self] data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let matches = json["matches"] as? [[String: Any]] else {
                completion(.failure(self?.makeError("LanguageTool HTTP \(status)") ?? NSError()))
                return
            }

            let langDict = json["language"] as? [String: Any]
            let detectedDict = langDict?["detectedLanguage"] as? [String: Any]
            let langName = (detectedDict?["name"] as? String) ?? (langDict?["name"] as? String) ?? ""

            struct ReplacementOp {
                let offset: Int
                let length: Int
                let originalSlice: String
                let replacement: String
                let message: String
            }

            let nsText = text as NSString
            var ops: [ReplacementOp] = []

            for match in matches {
                guard let offset = match["offset"] as? Int,
                      let length = match["length"] as? Int,
                      let replacements = match["replacements"] as? [[String: Any]],
                      let firstRep = replacements.first?["value"] as? String,
                      offset >= 0, length >= 0, offset + length <= nsText.length else {
                    continue
                }
                let orig = nsText.substring(with: NSRange(location: offset, length: length))
                if orig == firstRep { continue }
                let msg = (match["shortMessage"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (match["message"] as? String)
                    ?? "建议修改"
                ops.append(ReplacementOp(
                    offset: offset,
                    length: length,
                    originalSlice: orig,
                    replacement: firstRep,
                    message: msg
                ))
            }

            // Filter overlapping matches (keep earliest) and apply from back to front
            let sortedAsc = ops.sorted { $0.offset < $1.offset }
            var nonOverlapping: [ReplacementOp] = []
            var lastEnd = 0
            for op in sortedAsc {
                if op.offset >= lastEnd {
                    nonOverlapping.append(op)
                    lastEnd = op.offset + op.length
                }
            }

            let mutable = NSMutableString(string: text)
            for op in nonOverlapping.reversed() {
                mutable.replaceCharacters(in: NSRange(location: op.offset, length: op.length), with: op.replacement)
            }

            let notes = nonOverlapping.prefix(8).map { op in
                "「\(op.originalSlice)」→「\(op.replacement)」：\(op.message)"
            }
            completion(.success((mutable as String, Array(notes), langName)))
        }.resume()
    }

    private func checkWithNativeSpellChecker(_ text: String) -> (String, [String]) {
        let checker = NSSpellChecker.shared
        let mutable = NSMutableString(string: text)
        var notes: [String] = []
        var searchOffset = 0
        var iterations = 0

        while searchOffset < mutable.length && iterations < 50 {
            iterations += 1
            let misspelled = checker.checkSpelling(
                of: mutable as String,
                startingAt: searchOffset,
                language: nil,
                wrap: false,
                inSpellDocumentWithTag: 0,
                wordCount: nil
            )
            if misspelled.location == NSNotFound || misspelled.length == 0 {
                break
            }
            let wrongWord = mutable.substring(with: misspelled)
            let guesses = checker.guesses(
                forWordRange: misspelled,
                in: mutable as String,
                language: nil,
                inSpellDocumentWithTag: 0
            )
            if let best = guesses?.first, best != wrongWord {
                mutable.replaceCharacters(in: misspelled, with: best)
                notes.append("「\(wrongWord)」→「\(best)」：拼写纠正")
                searchOffset = misspelled.location + (best as NSString).length
            } else {
                searchOffset = misspelled.location + misspelled.length
            }
        }
        return (mutable as String, notes)
    }

    // MARK: - Word-Level Diff Builder for Visual Highlighting

    static func buildDiffAttributedString(
        original: String,
        corrected: String,
        fontSize: CGFloat = 14.5
    ) -> NSAttributedString {
        let origTokens = tokenize(original)
        let corrTokens = tokenize(corrected)

        let m = origTokens.count
        let n = corrTokens.count

        // Guard against huge inputs (O(m*n) LCS)
        if m * n > 250_000 {
            return NSAttributedString(
                string: corrected,
                attributes: [
                    .font: NSFont.systemFont(ofSize: fontSize),
                    .foregroundColor: NSColor.labelColor
                ]
            )
        }

        // LCS DP table
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if origTokens[i] == corrTokens[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        let normalAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: NSColor.labelColor
        ]
        let deletedAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: NSColor.systemRed.withAlphaComponent(0.85),
            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            .backgroundColor: NSColor.systemRed.withAlphaComponent(0.12)
        ]
        let addedAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: NSColor.systemGreen,
            .backgroundColor: NSColor.systemGreen.withAlphaComponent(0.14)
        ]

        let result = NSMutableAttributedString()
        var i = 0
        var j = 0
        while i < m && j < n {
            if origTokens[i] == corrTokens[j] {
                result.append(NSAttributedString(string: corrTokens[j], attributes: normalAttrs))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                result.append(NSAttributedString(string: origTokens[i], attributes: deletedAttrs))
                i += 1
            } else {
                result.append(NSAttributedString(string: corrTokens[j], attributes: addedAttrs))
                j += 1
            }
        }
        while i < m {
            result.append(NSAttributedString(string: origTokens[i], attributes: deletedAttrs))
            i += 1
        }
        while j < n {
            result.append(NSAttributedString(string: corrTokens[j], attributes: addedAttrs))
            j += 1
        }
        return result
    }

    /// Splits text into words, whitespace, punctuation, and individual CJK characters for clean diffs.
    private static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var currentWord = ""

        func flushWord() {
            if !currentWord.isEmpty {
                tokens.append(currentWord)
                currentWord = ""
            }
        }

        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isCJK = (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3040...0x30FF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
            let isASCIIWord = CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "-"

            if isCJK {
                flushWord()
                tokens.append(String(scalar))
            } else if isASCIIWord {
                currentWord.append(Character(scalar))
            } else {
                flushWord()
                tokens.append(String(scalar))
            }
        }
        flushWord()
        return tokens
    }

    private func makeError(_ message: String) -> NSError {
        NSError(domain: "LiveTranslator.WritingAssistant", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
