import Cocoa
import Vision

final class OCRService {
    static let shared = OCRService()

    /// Launches interactive macOS crosshair screen capture and runs Apple Vision OCR (EN + ZH).
    func captureAndRecognize(completion: @escaping (Result<String, Error>) -> Void) {
        let tempPath = NSTemporaryDirectory() + "livetranslator_ocr_\(UUID().uuidString).png"

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            // -i: interactive selection, -x: no shutter sound
            process.arguments = ["-i", "-x", tempPath]

            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
                return
            }

            defer {
                try? FileManager.default.removeItem(atPath: tempPath)
            }

            // If user pressed Esc to cancel capture, file won't exist
            guard FileManager.default.fileExists(atPath: tempPath),
                  let image = NSImage(contentsOfFile: tempPath),
                  let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(
                        domain: "LiveTranslator.OCR",
                        code: 0,
                        userInfo: [NSLocalizedDescriptionKey: "CANCELLED"]
                    )))
                }
                return
            }

            self.recognizeText(in: cgImage, completion: completion)
        }
    }

    func recognizeText(in cgImage: CGImage, completion: @escaping (Result<String, Error>) -> Void) {
        let request = VNRecognizeTextRequest { request, error in
            if let error = error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }

            guard let observations = request.results as? [VNRecognizedTextObservation], !observations.isEmpty else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(
                        domain: "LiveTranslator.OCR",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "No text detected in selected area."]
                    )))
                }
                return
            }

            // Sort top-to-bottom (Vision Y origin is bottom-left, so descending Y), then left-to-right
            let sorted = observations.sorted { a, b in
                let yDiff = a.boundingBox.midY - b.boundingBox.midY
                if abs(yDiff) > 0.025 {
                    return a.boundingBox.midY > b.boundingBox.midY
                }
                return a.boundingBox.minX < b.boundingBox.minX
            }

            let lines = sorted.compactMap { $0.topCandidates(1).first?.string }
            let joined = lines.joined(separator: "\n")

            DispatchQueue.main.async {
                completion(.success(joined))
            }
        }

        request.recognitionLevel = .accurate
        let preferred = [
            "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR",
            "es-ES", "fr-FR", "de-DE", "ru-RU", "pt-BR",
            "it-IT", "vi-VT", "th-TH", "ar-SA", "nl-NL"
        ]
        if let supported = try? request.supportedRecognitionLanguages() {
            let filtered = preferred.filter { supported.contains($0) }
            request.recognitionLanguages = filtered.isEmpty ? ["zh-Hans", "zh-Hant", "en-US"] : filtered
        } else {
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        }
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
        }
    }
}
