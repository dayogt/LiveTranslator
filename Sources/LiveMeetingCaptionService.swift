import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit
import Speech

enum AudioInputSource: String, CaseIterable {
    case both = "内录+麦克风 (双向)"
    case systemAudio = "仅系统/视频声音"
    case microphone = "仅麦克风"
}

enum CaptureRecordMode: String, CaseIterable {
    case subtitleOnly = "仅实时字幕"
    case audioOnly = "仅录音 (.m4a)"
    case videoAndAudio = "录视频 (.mp4)"
}

/// Lightweight native AAC (.m4a) recorder using AVAssetWriter (supports system audio, mic, or dual-track).
final class AudioOnlyRecorder {
    private let writer: AVAssetWriter
    private let sysInput: AVAssetWriterInput?
    private let micInput: AVAssetWriterInput?
    private let queue = DispatchQueue(label: "com.local.LiveTranslator.m4aWriter", qos: .utility)
    private var started = false
    private var finished = false
    private var lastSysPTS: CMTime = .invalid
    private var lastMicPTS: CMTime = .invalid
    let outputURL: URL

    init?(outputURL: URL, recordSystem: Bool, recordMic: Bool) {
        self.outputURL = outputURL
        try? FileManager.default.removeItem(at: outputURL)
        guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .m4a) else {
            return nil
        }
        self.writer = writer

        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]

        if recordSystem {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                self.sysInput = input
            } else {
                self.sysInput = nil
            }
        } else {
            self.sysInput = nil
        }

        if recordMic {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                self.micInput = input
            } else {
                self.micInput = nil
            }
        } else {
            self.micInput = nil
        }

        guard self.sysInput != nil || self.micInput != nil else { return nil }
    }

    func append(_ sampleBuffer: CMSampleBuffer, isSystem: Bool) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid && !pts.isIndefinite else { return }

        queue.async { [weak self] in
            guard let self = self, !self.finished else { return }
            let targetInput = isSystem ? self.sysInput : self.micInput
            guard let input = targetInput else { return }

            if !self.started {
                guard self.writer.startWriting() else {
                    NSLog("LiveTranslator: M4A writer startWriting failed: %@", self.writer.error?.localizedDescription ?? "unknown")
                    self.finished = true
                    return
                }
                self.writer.startSession(atSourceTime: pts)
                self.started = true
            }

            if isSystem {
                if self.lastSysPTS.isValid && pts <= self.lastSysPTS { return }
                self.lastSysPTS = pts
            } else {
                if self.lastMicPTS.isValid && pts <= self.lastMicPTS { return }
                self.lastMicPTS = pts
            }

            if self.writer.status == .writing && input.isReadyForMoreMediaData {
                input.append(sampleBuffer)
            }
        }
    }

    func finish(completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self = self else {
                completion(false)
                return
            }
            if self.finished {
                completion(FileManager.default.fileExists(atPath: self.outputURL.path))
                return
            }
            self.finished = true

            guard self.started, self.writer.status == .writing else {
                self.writer.cancelWriting()
                try? FileManager.default.removeItem(at: self.outputURL)
                completion(false)
                return
            }

            self.sysInput?.markAsFinished()
            self.micInput?.markAsFinished()
            self.writer.finishWriting {
                let ok = (self.writer.status == .completed) && FileManager.default.fileExists(atPath: self.outputURL.path)
                if !ok {
                    NSLog("LiveTranslator: M4A finishWriting failed: %@", self.writer.error?.localizedDescription ?? "unknown")
                    try? FileManager.default.removeItem(at: self.outputURL)
                }
                completion(ok)
            }
        }
    }
}

enum SpokenLanguage: String, CaseIterable {
    case enUS = "en-US"
    case koKR = "ko-KR"
    case jaJP = "ja-JP"
    case ruRU = "ru-RU"
    case frFR = "fr-FR"
    case esES = "es-ES"
    case ptBR = "pt-BR"
    case zhCN = "zh-CN"
    case deDE = "de-DE"

    var displayName: String {
        switch self {
        case .enUS: return "English (英)"
        case .koKR: return "한국어 (韩)"
        case .jaJP: return "日本語 (日)"
        case .ruRU: return "Русский (俄)"
        case .frFR: return "Français (法)"
        case .esES: return "Español (西)"
        case .ptBR: return "Português (葡)"
        case .zhCN: return "中文 (中)"
        case .deDE: return "Deutsch (德)"
        }
    }
}

struct BilingualSegment {
    let startTime: TimeInterval
    let endTime: TimeInterval
    let speaker: String
    let original: String
    let translated: String
}

enum RecordingScope {
    case fullScreen
    case region(rect: CGRect, displayID: CGDirectDisplayID)
    case singleWindow(windowID: CGWindowID, title: String)
}

struct WindowCandidate {
    let windowID: CGWindowID
    let appName: String
    let title: String

    var displayLabel: String {
        let shortTitle = title.count > 28 ? String(title.prefix(28)) + "…" : title
        return shortTitle.isEmpty ? appName : "\(appName) — \(shortTitle)"
    }
}

/// Converts any incoming CMSampleBuffer (48kHz/44.1kHz stereo/mono, non-interleaved/interleaved)
/// into 16kHz Mono Float32 PCM for Apple SFSpeechRecognizer and computes RMS audio level.
final class AudioResampler {
    private var converter: AVAudioConverter?
    private var lastInputFormat: AVAudioFormat?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16000,
        channels: 1,
        interleaved: false
    )!

    func process(_ sampleBuffer: CMSampleBuffer) -> (buffer: AVAudioPCMBuffer, level: Float)? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }
        var asbd = asbdPtr.pointee
        guard let inputFormat = AVAudioFormat(streamDescription: &asbd) else { return nil }

        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0,
              let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(numSamples)) else {
            return nil
        }
        inputBuffer.frameLength = AVAudioFrameCount(numSamples)

        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(numSamples),
            into: inputBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else { return nil }

        if converter == nil || lastInputFormat != inputFormat {
            converter = AVAudioConverter(from: inputFormat, to: targetFormat)
            lastInputFormat = inputFormat
        }
        guard let converter = converter else { return nil }

        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let outFrames = AVAudioFrameCount(max(1, Int(ceil(Double(numSamples) * ratio)) + 16))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else {
            return nil
        }

        var error: NSError?
        var consumed = false
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        let status = converter.convert(to: outBuffer, error: &error, withInputFrom: inputBlock)
        guard status != .error, outBuffer.frameLength > 0 else { return nil }

        // Compute normalized RMS audio level (0.0 ... 1.0)
        var rms: Float = 0
        if let ch = outBuffer.floatChannelData?[0] {
            let count = Int(outBuffer.frameLength)
            var sum: Float = 0
            for i in 0..<count {
                let s = ch[i]
                sum += s * s
            }
            rms = sqrt(sum / Float(max(1, count)))
        }
        let level = min(1.0, rms * 6.0)
        return (outBuffer, level)
    }
}

/// Manages one streaming SFSpeechRecognizer channel (either System Audio or Microphone).
final class SpeechChannel {
    let speakerTag: String
    var localeIdentifier: String
    var onPartial: ((String, Bool) -> Void)?

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var isRunning = false
    private var rotateTimer: Timer?

    init(speakerTag: String, localeIdentifier: String) {
        self.speakerTag = speakerTag
        self.localeIdentifier = localeIdentifier
    }

    func start() -> Bool {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
        guard let recognizer = recognizer, recognizer.isAvailable else { return false }
        isRunning = true
        startTask()

        rotateTimer?.invalidate()
        rotateTimer = Timer.scheduledTimer(withTimeInterval: 45.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isRunning else { return }
            self.onPartial?("", true) // trigger commit
            self.startTask()
        }
        return true
    }

    func stop() {
        isRunning = false
        rotateTimer?.invalidate()
        rotateTimer = nil
        stopTask()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard isRunning else { return }
        request?.append(buffer)
    }

    private func stopTask() {
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
    }

    private func startTask() {
        stopTask()
        guard let recognizer = recognizer else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        self.request = req

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self, self.isRunning else { return }
            if let result = result {
                let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    self.onPartial?(text, result.isFinal)
                }
                if result.isFinal && self.isRunning {
                    self.startTask()
                }
            }
            if let error = error {
                let nsErr = error as NSError
                if self.isRunning && nsErr.code != 216 && nsErr.code != 301 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                        guard let self = self, self.isRunning else { return }
                        self.startTask()
                    }
                }
            }
        }
    }
}

struct PendingSessionData {
    let baseName: String
    let videoURL: URL?
    let audioURL: URL?
    let segments: [BilingualSegment]
}

final class LiveMeetingCaptionService: NSObject {
    var onStatusChange: ((String, Bool) -> Void)?
    var onTranscriptUpdate: ((String, String) -> Void)?
    var onAudioLevels: ((Float, Float) -> Void)? // (sysLevel, micLevel)
    var onPendingSaveDecision: ((PendingSessionData) -> Void)?
    var onRecordingSaved: ((URL?, URL?, URL?) -> Void)? // (mediaURL, srtURL, mdURL)
    var onError: ((String) -> Void)?

    private(set) var isRunning = false
    private(set) var isRecordingVideo = false
    var spokenLanguage: SpokenLanguage = .enUS
    var micLanguage: SpokenLanguage = .zhCN
    var targetLanguage: TargetLanguage = .zhCN
    var audioSource: AudioInputSource = .systemAudio
    var recordMode: CaptureRecordMode = .subtitleOnly
    var recordVideoEnabled: Bool {
        get { recordMode == .videoAndAudio }
        set { recordMode = newValue ? .videoAndAudio : .subtitleOnly }
    }
    var recordingScope: RecordingScope = .fullScreen
    var preferredDisplayID: CGDirectDisplayID?
    var excludedWindowNumbers: [CGWindowID] = []

    static func fetchAvailableWindows(completion: @escaping ([WindowCandidate]) -> Void) {
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                let myPID = ProcessInfo.processInfo.processIdentifier
                let list: [WindowCandidate] = content.windows.compactMap { win in
                    guard win.windowLayer == 0,
                          win.frame.width >= 150,
                          win.frame.height >= 120,
                          let app = win.owningApplication,
                          app.processID != myPID else { return nil }
                    let appName = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !appName.isEmpty, appName != "Window Server", appName != "Control Center" else { return nil }
                    let title = (win.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return WindowCandidate(windowID: win.windowID, appName: appName, title: title)
                }
                await MainActor.run { completion(list) }
            } catch {
                await MainActor.run { completion([]) }
            }
        }
    }

    static var outputDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("LiveTranslator", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var scStream: SCStream?
    private var recordingOutput: AnyObject? // SCRecordingOutput on macOS 15+
    private var audioRecorder: AudioOnlyRecorder?
    private var recordingFinishContinuation: CheckedContinuation<Void, Never>?
    private var currentVideoURL: URL?
    private var currentAudioURL: URL?
    private var currentBaseName: String = ""
    private var sessionStartDate: Date = Date()

    private let videoQueue = DispatchQueue(label: "com.local.LiveTranslator.video", qos: .utility)
    private let sysQueue = DispatchQueue(label: "com.local.LiveTranslator.sysAudio", qos: .userInteractive)
    private let micQueue = DispatchQueue(label: "com.local.LiveTranslator.micAudio", qos: .userInteractive)
    private let sysResampler = AudioResampler()
    private let micResampler = AudioResampler()
    private var latestSysLevel: Float = 0
    private var latestMicLevel: Float = 0
    private var levelTimer: Timer?

    private var sysChannel: SpeechChannel?
    private var micChannel: SpeechChannel?

    private var sysSegmentStart: TimeInterval = 0
    private var micSegmentStart: TimeInterval = 0
    private var currentSysOrig = ""
    private var currentSysTrans = ""
    private var currentMicOrig = ""
    private var currentMicTrans = ""
    private var sysTranslateWork: DispatchWorkItem?
    private var micTranslateWork: DispatchWorkItem?

    private var segments: [BilingualSegment] = []

    func start() {
        guard !isRunning else { return }
        requestSpeechAuthorization { [weak self] granted in
            guard let self = self else { return }
            if !granted {
                self.onError?("请在 系统设置 → 隐私与安全性 → 语音识别 中允许 LiveTranslator。")
                return
            }
            if self.audioSource == .both || self.audioSource == .microphone {
                AVCaptureDevice.requestAccess(for: .audio) { micGranted in
                    DispatchQueue.main.async {
                        if !micGranted {
                            self.onError?("请在 系统设置 → 隐私与安全性 → 麦克风 中允许 LiveTranslator。")
                            return
                        }
                        self.beginSession()
                    }
                }
            } else {
                self.beginSession()
            }
        }
    }

    func stop(discardImmediately: Bool = false) {
        guard isRunning else { return }
        isRunning = false

        levelTimer?.invalidate()
        levelTimer = nil
        sysTranslateWork?.cancel()
        micTranslateWork?.cancel()

        // Commit any in-progress sentences
        commitSegment(speaker: "对方/系统", orig: currentSysOrig, trans: currentSysTrans, start: sysSegmentStart)
        commitSegment(speaker: "我方/麦克风", orig: currentMicOrig, trans: currentMicTrans, start: micSegmentStart)
        currentSysOrig = ""
        currentSysTrans = ""
        currentMicOrig = ""
        currentMicTrans = ""

        sysChannel?.stop()
        sysChannel = nil
        micChannel?.stop()
        micChannel = nil

        let videoURL = currentVideoURL
        let audioURL = currentAudioURL
        let activeAudioRecorder = audioRecorder
        let baseName = currentBaseName
        let savedSegments = segments
        currentVideoURL = nil
        currentAudioURL = nil
        audioRecorder = nil

        let finishBlock: () -> Void = {
            self.isRecordingVideo = false
            self.onAudioLevels?(0, 0)
            self.onStatusChange?("已停止", false)

            let hasVideo = (videoURL != nil && FileManager.default.fileExists(atPath: videoURL!.path))
            let hasAudio = (audioURL != nil && FileManager.default.fileExists(atPath: audioURL!.path))
            let hasText = !savedSegments.isEmpty
            let pending = PendingSessionData(
                baseName: baseName,
                videoURL: hasVideo ? videoURL : nil,
                audioURL: hasAudio ? audioURL : nil,
                segments: savedSegments
            )

            if discardImmediately {
                self.finalizePending(pending, saveMedia: false, saveText: false)
            } else if hasVideo || hasAudio || hasText {
                self.onPendingSaveDecision?(pending)
            }
        }

        if let stream = scStream {
            scStream = nil
            let hadRecording = (self.recordingOutput != nil)
            Task {
                if hadRecording {
                    // Wait cleanly for SCRecordingOutput to finish flushing MP4 when stopCapture() runs
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask {
                            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                                DispatchQueue.main.async {
                                    self.recordingFinishContinuation = cont
                                }
                                Task {
                                    // Do NOT call removeRecordingOutput before stopCapture; stopCapture finalizes the file cleanly!
                                    try? await stream.stopCapture()
                                }
                            }
                        }
                        group.addTask {
                            // Safety timeout (4s) in case delegate never fires
                            try? await Task.sleep(nanoseconds: 4_000_000_000)
                        }
                        await group.next()
                        group.cancelAll()
                    }
                    await MainActor.run {
                        self.recordingFinishContinuation?.resume()
                        self.recordingFinishContinuation = nil
                    }
                } else {
                    try? await stream.stopCapture()
                }
                self.recordingOutput = nil
                if let rec = activeAudioRecorder {
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        rec.finish { _ in cont.resume() }
                    }
                }
                await MainActor.run {
                    finishBlock()
                }
            }
        } else if let rec = activeAudioRecorder {
            rec.finish { _ in
                DispatchQueue.main.async { finishBlock() }
            }
        } else {
            finishBlock()
        }
    }

    func finalizePending(_ pending: PendingSessionData, saveMedia: Bool, saveText: Bool) {
        var finalMedia: URL? = nil
        if let mp4 = pending.videoURL {
            if saveMedia {
                finalMedia = mp4
            } else {
                try? FileManager.default.removeItem(at: mp4)
            }
        }
        if let m4a = pending.audioURL {
            if saveMedia {
                finalMedia = m4a
            } else {
                try? FileManager.default.removeItem(at: m4a)
            }
        }

        var finalSRT: URL? = nil
        var finalMD: URL? = nil
        if saveText && !pending.segments.isEmpty {
            let exported = exportBilingualFiles(baseName: pending.baseName, segments: pending.segments)
            finalSRT = exported.0
            finalMD = exported.1
        }

        DispatchQueue.main.async {
            if finalMedia == nil && finalSRT == nil && finalMD == nil {
                self.onStatusChange?("已停止（未保存，已清理临时文件）", false)
            } else {
                self.onRecordingSaved?(finalMedia, finalSRT, finalMD)
            }
        }
    }

    func fullTranscriptText() -> String {
        var lines = segments.map { "[\(formatClock($0.startTime))] [\($0.speaker)]\n\($0.original)\n\($0.translated)" }
        if !currentSysOrig.isEmpty {
            lines.append("[对方/系统]\n\(currentSysOrig)\n\(currentSysTrans)")
        }
        if !currentMicOrig.isEmpty {
            lines.append("[我方/麦克风]\n\(currentMicOrig)\n\(currentMicTrans)")
        }
        return lines.joined(separator: "\n\n")
    }

    private func requestSpeechAuthorization(completion: @escaping (Bool) -> Void) {
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            completion(true)
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { newStatus in
                DispatchQueue.main.async { completion(newStatus == .authorized) }
            }
        default:
            completion(false)
        }
    }

    private func beginSession() {
        isRunning = true
        segments.removeAll()
        currentSysOrig = ""
        currentSysTrans = ""
        currentMicOrig = ""
        currentMicTrans = ""
        sessionStartDate = Date()
        sysSegmentStart = 0
        micSegmentStart = 0

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        currentBaseName = "Meeting_\(df.string(from: sessionStartDate))"
        currentVideoURL = nil
        currentAudioURL = nil
        audioRecorder = nil

        // Setup Speech channels
        if audioSource == .both || audioSource == .systemAudio {
            let ch = SpeechChannel(speakerTag: "对方/系统", localeIdentifier: spokenLanguage.rawValue)
            ch.onPartial = { [weak self] text, isFinal in
                self?.handleChannelText(isSystem: true, text: text, isFinal: isFinal)
            }
            if !ch.start() {
                onError?("系统声音语音识别不可用 (\(spokenLanguage.displayName))，请检查网络或系统听写设置。")
                isRunning = false
                return
            }
            sysChannel = ch
        }

        if audioSource == .both || audioSource == .microphone {
            let micLocale = (audioSource == .microphone) ? spokenLanguage.rawValue : micLanguage.rawValue
            let ch = SpeechChannel(speakerTag: "我方/麦克风", localeIdentifier: micLocale)
            ch.onPartial = { [weak self] text, isFinal in
                self?.handleChannelText(isSystem: false, text: text, isFinal: isFinal)
            }
            if ch.start() {
                micChannel = ch
            }
        }

        // Start VU meter refresh timer
        levelTimer?.invalidate()
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let self = self, self.isRunning else { return }
            self.onAudioLevels?(self.latestSysLevel, self.latestMicLevel)
            self.latestSysLevel *= 0.72
            self.latestMicLevel *= 0.72
        }

        startScreenCaptureKit()
    }

    private func startScreenCaptureKit() {
        DispatchQueue.main.async {
            let msg: String
            switch self.recordMode {
            case .videoAndAudio: msg = "正在启动原生录屏+内外双声捕获…"
            case .audioOnly: msg = "正在启动原生纯录音(.m4a)+双语字幕…"
            case .subtitleOnly: msg = "正在启动原生音频捕获…"
            }
            self.onStatusChange?(msg, true)
        }

        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let defaultDisplay = content.displays.first else {
                    await MainActor.run {
                        self.onError?("未找到可用显示器。")
                        self.stop()
                    }
                    return
                }

                let config = SCStreamConfiguration()
                config.capturesAudio = (self.audioSource == .both || self.audioSource == .systemAudio)
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 48000
                config.channelCount = 2

                if #available(macOS 15.0, *) {
                    config.captureMicrophone = (self.audioSource == .both || self.audioSource == .microphone)
                }

                let excludedSCWindows = content.windows.filter { self.excludedWindowNumbers.contains($0.windowID) }
                let filter: SCContentFilter
                var scopeDesc = "全屏"

                switch self.recordingScope {
                case .singleWindow(let winID, let title) where self.recordVideoEnabled:
                    guard let targetWin = content.windows.first(where: { $0.windowID == winID }) else {
                        await MainActor.run {
                            self.onError?("目标窗口已关闭或不可用，请重新选择窗口。")
                            self.stop()
                        }
                        return
                    }
                    // Desktop-independent window capture: records cleanly even when covered in background!
                    filter = SCContentFilter(desktopIndependentWindow: targetWin)
                    let scale = NSScreen.main?.backingScaleFactor ?? 2.0
                    let rawW = max(320, Int(targetWin.frame.width * scale))
                    let rawH = max(240, Int(targetWin.frame.height * scale))
                    config.width = (rawW / 2) * 2
                    config.height = (rawH / 2) * 2
                    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                    config.showsCursor = true
                    scopeDesc = "单窗口(\(title.prefix(16)))"

                case .region(let cocoaRect, let displayID) where self.recordVideoEnabled:
                    let display = content.displays.first(where: { $0.displayID == displayID }) ?? defaultDisplay
                    let targetScreen = NSScreen.screens.first(where: {
                        (($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value) == display.displayID
                    }) ?? NSScreen.main
                    let screenFrame = targetScreen?.frame ?? CGRect(x: 0, y: 0, width: CGFloat(display.width), height: CGFloat(display.height))
                    let scale = targetScreen?.backingScaleFactor ?? 2.0

                    // Convert Cocoa bottom-left rect to display top-left logical points
                    let relX = max(0, cocoaRect.origin.x - screenFrame.origin.x)
                    let relYFromTop = max(0, screenFrame.maxY - cocoaRect.maxY)
                    let clampedW = max(60, min(cocoaRect.width, CGFloat(display.width) - relX))
                    let clampedH = max(60, min(cocoaRect.height, CGFloat(display.height) - relYFromTop))

                    filter = SCContentFilter(display: display, excludingWindows: excludedSCWindows)
                    let rawW = max(160, Int(clampedW * scale))
                    let rawH = max(160, Int(clampedH * scale))
                    // 16-pixel alignment for rock-solid H.264 hardware encoder compatibility
                    let alignedW = max(160, (rawW / 16) * 16)
                    let alignedH = max(160, (rawH / 16) * 16)
                    let srcRect = CGRect(x: relX, y: relYFromTop, width: clampedW, height: clampedH)
                    config.sourceRect = srcRect
                    config.width = alignedW
                    config.height = alignedH
                    config.scalesToFit = true
                    config.preservesAspectRatio = true
                    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                    config.showsCursor = true
                    NSLog(
                        "LiveTranslator: Region capture displayID=%u displaySize=%dx%d screenFrame=%@ cocoaRect=%@ sourceRect=%@ output=%dx%d scale=%.1f",
                        display.displayID, display.width, display.height,
                        NSStringFromRect(screenFrame), NSStringFromRect(cocoaRect),
                        NSStringFromRect(srcRect), alignedW, alignedH, scale
                    )
                    scopeDesc = "区域(\(Int(clampedW))×\(Int(clampedH)))"

                default:
                    let targetDisplay = (self.preferredDisplayID.flatMap { pid in
                        content.displays.first(where: { $0.displayID == pid })
                    }) ?? defaultDisplay
                    filter = SCContentFilter(display: targetDisplay, excludingWindows: excludedSCWindows)
                    if self.recordVideoEnabled {
                        let targetScreen = NSScreen.screens.first(where: {
                            (($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value) == targetDisplay.displayID
                        })
                        let scale = targetScreen?.backingScaleFactor ?? 1.0
                        let evenW = (Int(CGFloat(targetDisplay.width) * scale) / 2) * 2
                        let evenH = (Int(CGFloat(targetDisplay.height) * scale) / 2) * 2
                        config.width = evenW
                        config.height = evenH
                        config.scalesToFit = true
                        config.preservesAspectRatio = true
                        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                        config.showsCursor = true
                    } else {
                        config.width = 2
                        config.height = 2
                        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                    }
                    scopeDesc = "全屏"
                }

                let stream = SCStream(filter: filter, configuration: config, delegate: self)

                // Always attach a lightweight .screen output to prevent ScreenCaptureKit dropped-frame errors
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.videoQueue)

                if config.capturesAudio {
                    try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.sysQueue)
                }
                if #available(macOS 15.0, *), config.captureMicrophone {
                    try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: self.micQueue)
                }

                // Attach native SCRecordingOutput (H.264 MP4) OR native AudioOnlyRecorder (AAC M4A)
                if #available(macOS 15.0, *), self.recordMode == .videoAndAudio {
                    let mp4URL = Self.outputDirectory.appendingPathComponent("\(self.currentBaseName).mp4")
                    let recConfig = SCRecordingOutputConfiguration()
                    recConfig.outputURL = mp4URL
                    recConfig.videoCodecType = .h264
                    recConfig.outputFileType = .mp4

                    let recOut = SCRecordingOutput(configuration: recConfig, delegate: self)
                    try stream.addRecordingOutput(recOut)
                    self.recordingOutput = recOut
                    self.currentVideoURL = mp4URL
                    self.isRecordingVideo = true
                } else if self.recordMode == .audioOnly {
                    let m4aURL = Self.outputDirectory.appendingPathComponent("\(self.currentBaseName).m4a")
                    let recSys = (self.audioSource == .both || self.audioSource == .systemAudio)
                    let recMic = (self.audioSource == .both || self.audioSource == .microphone)
                    if let recorder = AudioOnlyRecorder(outputURL: m4aURL, recordSystem: recSys, recordMic: recMic) {
                        self.audioRecorder = recorder
                        self.currentAudioURL = m4aURL
                    }
                }

                try await stream.startCapture()
                self.scStream = stream

                let modeText: String
                switch self.recordMode {
                case .videoAndAudio:
                    modeText = "● REC [\(scopeDesc)]（\(self.audioSource.rawValue) + 双语字幕）"
                case .audioOnly:
                    modeText = "● REC [仅录音 .m4a]（\(self.audioSource.rawValue) + 双语字幕）"
                case .subtitleOnly:
                    modeText = "● 实时字幕中（\(self.audioSource.rawValue)）"
                }
                await MainActor.run {
                    self.onStatusChange?(modeText, true)
                }
            } catch {
                await MainActor.run {
                    self.onError?("启动内录失败：\(error.localizedDescription)\n请检查 系统设置 → 隐私与安全性 → 录屏与系统录音 中已勾选 LiveTranslator。")
                    self.stop()
                }
            }
        }
    }

    private func handleChannelText(isSystem: Bool, text: String, isFinal: Bool) {
        let nowRel = Date().timeIntervalSince(sessionStartDate)

        if text.isEmpty && isFinal {
            if isSystem {
                commitSegment(speaker: "对方/系统", orig: currentSysOrig, trans: currentSysTrans, start: sysSegmentStart)
                currentSysOrig = ""
                currentSysTrans = ""
                sysSegmentStart = nowRel
            } else {
                commitSegment(speaker: "我方/麦克风", orig: currentMicOrig, trans: currentMicTrans, start: micSegmentStart)
                currentMicOrig = ""
                currentMicTrans = ""
                micSegmentStart = nowRel
            }
            return
        }

        let displayOrig = text.count > 220 ? "…" + String(text.suffix(220)) : text
        let speakerPrefix = (audioSource == .both) ? (isSystem ? "[对方] " : "[我方] ") : ""

        if isSystem {
            if currentSysOrig.isEmpty { sysSegmentStart = nowRel }
            currentSysOrig = displayOrig
            let prev = currentSysTrans
            DispatchQueue.main.async {
                self.onTranscriptUpdate?(speakerPrefix + displayOrig, prev)
            }

            sysTranslateWork?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                TranslatorEngine.shared.translate(displayOrig, target: self.targetLanguage) { [weak self] res in
                    guard let self = self else { return }
                    if case .success(let tr) = res {
                        self.currentSysTrans = tr.translatedText
                        DispatchQueue.main.async {
                            self.onTranscriptUpdate?(speakerPrefix + self.currentSysOrig, tr.translatedText)
                        }
                        if isFinal {
                            self.commitSegment(speaker: "对方/系统", orig: displayOrig, trans: tr.translatedText, start: self.sysSegmentStart)
                            self.currentSysOrig = ""
                            self.currentSysTrans = ""
                            self.sysSegmentStart = Date().timeIntervalSince(self.sessionStartDate)
                        }
                    }
                }
            }
            sysTranslateWork = item
            DispatchQueue.main.asyncAfter(deadline: .now() + (isFinal ? 0.05 : 0.85), execute: item)
        } else {
            if currentMicOrig.isEmpty { micSegmentStart = nowRel }
            currentMicOrig = displayOrig
            let prev = currentMicTrans
            DispatchQueue.main.async {
                self.onTranscriptUpdate?(speakerPrefix + displayOrig, prev)
            }

            micTranslateWork?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                // For mic in "both" mode, auto-translate (CN->EN or foreign->CN) or use targetLanguage
                let targetForMic: TargetLanguage = (self.audioSource == .both) ? .auto : self.targetLanguage
                TranslatorEngine.shared.translate(displayOrig, target: targetForMic) { [weak self] res in
                    guard let self = self else { return }
                    if case .success(let tr) = res {
                        self.currentMicTrans = tr.translatedText
                        DispatchQueue.main.async {
                            self.onTranscriptUpdate?(speakerPrefix + self.currentMicOrig, tr.translatedText)
                        }
                        if isFinal {
                            self.commitSegment(speaker: "我方/麦克风", orig: displayOrig, trans: tr.translatedText, start: self.micSegmentStart)
                            self.currentMicOrig = ""
                            self.currentMicTrans = ""
                            self.micSegmentStart = Date().timeIntervalSince(self.sessionStartDate)
                        }
                    }
                }
            }
            micTranslateWork = item
            DispatchQueue.main.asyncAfter(deadline: .now() + (isFinal ? 0.05 : 0.85), execute: item)
        }
    }

    private func commitSegment(speaker: String, orig: String, trans: String, start: TimeInterval) {
        let cleanOrig = orig.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOrig.isEmpty else { return }
        let end = max(start + 1.0, Date().timeIntervalSince(sessionStartDate))
        segments.append(BilingualSegment(
            startTime: start,
            endTime: end,
            speaker: speaker,
            original: cleanOrig,
            translated: trans.trimmingCharacters(in: .whitespacesAndNewlines)
        ))
    }

    // MARK: - Export Bilingual .srt + .md

    private func exportBilingualFiles(baseName: String, segments: [BilingualSegment]) -> (URL?, URL?) {
        guard !segments.isEmpty else { return (nil, nil) }
        let dir = Self.outputDirectory

        // 1. Bilingual SRT subtitle file
        var srtLines: [String] = []
        for (idx, seg) in segments.enumerated() {
            srtLines.append("\(idx + 1)")
            srtLines.append("\(formatSRTTime(seg.startTime)) --> \(formatSRTTime(seg.endTime))")
            srtLines.append("[\(seg.speaker)] \(seg.original)")
            if !seg.translated.isEmpty {
                srtLines.append(seg.translated)
            }
            srtLines.append("")
        }
        let srtURL = dir.appendingPathComponent("\(baseName).srt")
        try? srtLines.joined(separator: "\n").write(to: srtURL, atomically: true, encoding: .utf8)

        // 2. Bilingual Markdown transcript
        var mdLines: [String] = [
            "# 双语会议/视频记录 (\(baseName))",
            "",
            "- **音频源**：\(audioSource.rawValue)",
            "- **对方/视频语言**：\(spokenLanguage.displayName)",
            "- **目标字幕语言**：\(targetLanguage.displayName)",
            "",
            "---",
            ""
        ]
        for seg in segments {
            mdLines.append("### [\(formatClock(seg.startTime))] \(seg.speaker)")
            mdLines.append("- **原文**：\(seg.original)")
            if !seg.translated.isEmpty {
                mdLines.append("- **译文**：\(seg.translated)")
            }
            mdLines.append("")
        }
        let mdURL = dir.appendingPathComponent("\(baseName)_双语文本.md")
        try? mdLines.joined(separator: "\n").write(to: mdURL, atomically: true, encoding: .utf8)

        return (srtURL, mdURL)
    }

    private func formatSRTTime(_ seconds: TimeInterval) -> String {
        let totalMs = max(0, Int(seconds * 1000))
        let h = totalMs / 3_600_000
        let m = (totalMs % 3_600_000) / 60_000
        let s = (totalMs % 60_000) / 1000
        let ms = totalMs % 1000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }

    private func formatClock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%02d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

extension LiveMeetingCaptionService: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard isRunning, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        switch type {
        case .audio:
            audioRecorder?.append(sampleBuffer, isSystem: true)
            if let result = sysResampler.process(sampleBuffer) {
                latestSysLevel = max(latestSysLevel, result.level)
                sysChannel?.append(result.buffer)
            }
        case .microphone:
            audioRecorder?.append(sampleBuffer, isSystem: false)
            if let result = micResampler.process(sampleBuffer) {
                latestMicLevel = max(latestMicLevel, result.level)
                micChannel?.append(result.buffer)
            }
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            if self.isRunning {
                self.onError?("内录流中断：\(error.localizedDescription)")
                self.stop()
            }
        }
    }
}

@available(macOS 15.0, *)
extension LiveMeetingCaptionService: SCRecordingOutputDelegate {
    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        NSLog("LiveTranslator: SCRecordingOutput started.")
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        NSLog("LiveTranslator: SCRecordingOutput failed: %@", error.localizedDescription)
        DispatchQueue.main.async {
            if let cont = self.recordingFinishContinuation {
                self.recordingFinishContinuation = nil
                cont.resume()
            }
            if self.isRunning {
                self.onError?("视频录制写入失败：\(error.localizedDescription)")
            }
        }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        NSLog("LiveTranslator: SCRecordingOutput finished cleanly.")
        DispatchQueue.main.async {
            if let cont = self.recordingFinishContinuation {
                self.recordingFinishContinuation = nil
                cont.resume()
            }
        }
    }
}
