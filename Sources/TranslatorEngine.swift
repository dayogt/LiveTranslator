import Foundation

enum TargetLanguage: String, CaseIterable {
    case auto = "auto"
    case zhCN = "zh-CN"
    case zhTW = "zh-TW"
    case en = "en"
    case ja = "ja"
    case ko = "ko"
    case es = "es"
    case fr = "fr"
    case de = "de"
    case ru = "ru"
    case pt = "pt"
    case it = "it"
    case vi = "vi"
    case th = "th"
    case ar = "ar"
    case nl = "nl"

    var displayName: String {
        switch self {
        case .auto: return "Auto (中文 ↔ EN / 他语→中)"
        case .zhCN: return "简体中文 (Chinese)"
        case .zhTW: return "繁體中文 (Traditional)"
        case .en: return "English"
        case .ja: return "日本語 (Japanese)"
        case .ko: return "한국어 (Korean)"
        case .es: return "Español (Spanish)"
        case .fr: return "Français (French)"
        case .de: return "Deutsch (German)"
        case .ru: return "Русский (Russian)"
        case .pt: return "Português (Portuguese)"
        case .it: return "Italiano (Italian)"
        case .vi: return "Tiếng Việt (Vietnamese)"
        case .th: return "ภาษาไทย (Thai)"
        case .ar: return "العربية (Arabic)"
        case .nl: return "Nederlands (Dutch)"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .zhCN: return "简体中文"
        case .zhTW: return "繁體中文"
        case .en: return "EN"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .es: return "ES"
        case .fr: return "FR"
        case .de: return "DE"
        case .ru: return "RU"
        case .pt: return "PT"
        case .it: return "IT"
        case .vi: return "VI"
        case .th: return "TH"
        case .ar: return "AR"
        case .nl: return "NL"
        }
    }

    static func label(forCode code: String) -> String {
        let lower = code.lowercased()
        switch lower {
        case "zh-cn", "zh", "zh-hans": return "中文"
        case "zh-tw", "zh-hant": return "繁體"
        case "en": return "EN"
        case "ja": return "日本語"
        case "ko": return "한국어"
        case "es": return "ES"
        case "fr": return "FR"
        case "de": return "DE"
        case "ru": return "RU"
        case "pt": return "PT"
        case "it": return "IT"
        case "vi": return "VI"
        case "th": return "TH"
        case "ar": return "AR"
        case "nl": return "NL"
        default: return code.uppercased()
        }
    }
}

struct TranslationResult {
    let sourceText: String
    let translatedText: String
    let sourceLang: String
    let targetLang: String
    let engine: String
}

final class TranslatorEngine {
    static let shared = TranslatorEngine()
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: config)
    }

    /// Detects whether text is primarily Chinese (CJK without Japanese Kana).
    func isMostlyChinese(_ text: String) -> Bool {
        var cjkCount = 0
        var kanaCount = 0
        var letterCount = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) {
                kanaCount += 1
                letterCount += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0xF900...0xFAFF).contains(v) {
                cjkCount += 1
                letterCount += 1
            } else if CharacterSet.letters.contains(scalar) {
                letterCount += 1
            }
        }
        if kanaCount > 0 { return false } // Japanese text
        if letterCount == 0 { return false }
        return Double(cjkCount) / Double(letterCount) >= 0.2
    }

    func resolveLanguages(for text: String, target: TargetLanguage) -> (source: String, target: String) {
        switch target {
        case .auto:
            if isMostlyChinese(text) {
                return ("zh-CN", "en")
            } else {
                return ("auto", "zh-CN")
            }
        default:
            return ("auto", target.rawValue)
        }
    }

    func translate(
        _ rawText: String,
        target: TargetLanguage = .auto,
        completion: @escaping (Result<TranslationResult, Error>) -> Void
    ) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            completion(.success(TranslationResult(
                sourceText: "",
                translatedText: "",
                sourceLang: "auto",
                targetLang: "zh-CN",
                engine: "None"
            )))
            return
        }

        let langs = resolveLanguages(for: text, target: target)

        translateWithGoogle(text: text, source: langs.source, target: langs.target) { [weak self] result in
            switch result {
            case .success(let res):
                completion(.success(res))
            case .failure:
                self?.translateWithMyMemory(text: text, source: langs.source, target: langs.target, completion: completion)
            }
        }
    }

    private func translateWithGoogle(
        text: String,
        source: String,
        target: String,
        completion: @escaping (Result<TranslationResult, Error>) -> Void
    ) {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: source),
            URLQueryItem(name: "tl", value: target),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]

        guard let url = components.url else {
            completion(.failure(NSError(domain: "LiveTranslator", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL"])))
            return
        }

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), let data = data else {
                completion(.failure(NSError(domain: "LiveTranslator", code: -2, userInfo: [NSLocalizedDescriptionKey: "HTTP error from Google Translate"])))
                return
            }

            do {
                guard let json = try JSONSerialization.jsonObject(with: data) as? [Any],
                      let sentences = json.first as? [Any] else {
                    throw NSError(domain: "LiveTranslator", code: -3, userInfo: [NSLocalizedDescriptionKey: "Unexpected response format"])
                }

                var translatedParts: [String] = []
                for item in sentences {
                    if let pair = item as? [Any], let part = pair.first as? String {
                        translatedParts.append(part)
                    }
                }
                let detectedSource = (json.count > 2 ? (json[2] as? String) : nil) ?? source
                let translated = translatedParts.joined()

                completion(.success(TranslationResult(
                    sourceText: text,
                    translatedText: translated,
                    sourceLang: detectedSource,
                    targetLang: target,
                    engine: "Google"
                )))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    private func translateWithMyMemory(
        text: String,
        source: String,
        target: String,
        completion: @escaping (Result<TranslationResult, Error>) -> Void
    ) {
        let src = (source == "auto") ? (isMostlyChinese(text) ? "zh-CN" : "en") : source
        let truncated = String(text.prefix(480))

        var components = URLComponents(string: "https://api.mymemory.translated.net/get")!
        components.queryItems = [
            URLQueryItem(name: "q", value: truncated),
            URLQueryItem(name: "langpair", value: "\(src)|\(target)")
        ]

        guard let url = components.url else {
            completion(.failure(NSError(domain: "LiveTranslator", code: -4, userInfo: [NSLocalizedDescriptionKey: "Invalid fallback URL"])))
            return
        }

        session.dataTask(with: url) { data, _, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let data = data else {
                completion(.failure(NSError(domain: "LiveTranslator", code: -5, userInfo: [NSLocalizedDescriptionKey: "Empty fallback response"])))
                return
            }
            do {
                if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let respData = json["responseData"] as? [String: Any],
                   let translated = respData["translatedText"] as? String {
                    completion(.success(TranslationResult(
                        sourceText: text,
                        translatedText: translated,
                        sourceLang: src,
                        targetLang: target,
                        engine: "MyMemory"
                    )))
                } else {
                    throw NSError(domain: "LiveTranslator", code: -6, userInfo: [NSLocalizedDescriptionKey: "Fallback parse error"])
                }
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }
}
