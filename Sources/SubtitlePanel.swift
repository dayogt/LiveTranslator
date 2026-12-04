import Cocoa

enum SubtitleDisplayMode: String, CaseIterable {
    case bilingual = "双语"
    case targetOnly = "仅译文"
    case originalOnly = "仅原文"
}

private final class HoverContainerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

final class SubtitleOverlayController: NSObject {
    let panel: KeyablePanel
    private let service = LiveMeetingCaptionService()
    private let regionSelector = RegionSelectorOverlay()
    private var borderWindow: RecordingBorderWindow?

    private let container = HoverContainerView()
    private var controlsRow = NSStackView()
    private var controlsRow2 = NSStackView()
    private var statusRow = NSStackView()

    private let sourcePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let spokenPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let arrowLabel = NSTextField(labelWithString: "→")
    private let targetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let displayModePopup = NSPopUpButton(frame: .zero, pullsDown: false)

    private let scopeButton = NSButton()
    private let recordCheckbox = NSButton(checkboxWithTitle: "录视频", target: nil, action: nil)
    private let subtitleOnlyCheckbox = NSButton(checkboxWithTitle: "仅显示字幕", target: nil, action: nil)
    private let toggleButton = NSButton()
    private let folderButton = NSButton()
    private let copyButton = NSButton()
    private let closeButton = NSButton()

    private let statusLabel = NSTextField(labelWithString: "原生内录就绪：支持全屏/框选/单窗口后台录制 + 实时双语或单语字幕")
    private let sysMeterLabel = NSTextField(labelWithString: "内录")
    private let sysMeter = NSLevelIndicator()
    private let micMeterLabel = NSTextField(labelWithString: "麦")
    private let micMeter = NSLevelIndicator()

    private let originalLabel = NSTextField(wrappingLabelWithString: "")
    private let translatedLabel = NSTextField(wrappingLabelWithString: "实时双语字幕将显示在这里…")

    private var displayMode: SubtitleDisplayMode = .bilingual
    private var subtitleOnlyMode: Bool = true
    private var isHovering: Bool = true
    private var currentRegionRect: CGRect?

    override init() {
        let width: CGFloat = 860
        let height: CGFloat = 205
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let originX = screenFrame.midX - width / 2
        let originY = screenFrame.minY + 38

        self.panel = KeyablePanel(
            contentRect: NSRect(x: originX, y: originY, width: width, height: height),
            styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        setupPanel()
        setupUI()
        bindService()
    }

    private func setupPanel() {
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = NSSize(width: 560, height: 90)
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
    }

    private func setupUI() {
        container.frame = panel.contentView!.bounds
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        container.layer?.cornerRadius = 14
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.8
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.20).cgColor
        container.onHoverChanged = { [weak self] hovering in
            self?.isHovering = hovering
            self?.applyChromeVisibility()
        }
        panel.contentView = container

        // Row 1: Audio Source + Spoken -> Target + Display Mode
        sourcePopup.controlSize = .small
        sourcePopup.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        for src in AudioInputSource.allCases {
            sourcePopup.addItem(withTitle: src.rawValue)
            sourcePopup.lastItem?.representedObject = src.rawValue
        }
        if let sysIdx = AudioInputSource.allCases.firstIndex(of: .systemAudio) {
            sourcePopup.selectItem(at: sysIdx)
            service.audioSource = .systemAudio
        }
        sourcePopup.target = self
        sourcePopup.action = #selector(didChangeAudioSource(_:))

        spokenPopup.controlSize = .small
        spokenPopup.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        for lang in SpokenLanguage.allCases {
            spokenPopup.addItem(withTitle: lang.displayName)
            spokenPopup.lastItem?.representedObject = lang.rawValue
        }
        spokenPopup.target = self
        spokenPopup.action = #selector(didChangeSpokenLang(_:))

        arrowLabel.textColor = NSColor.white.withAlphaComponent(0.65)
        arrowLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)

        targetPopup.controlSize = .small
        targetPopup.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        for lang in TargetLanguage.allCases {
            targetPopup.addItem(withTitle: lang.shortLabel)
            targetPopup.lastItem?.representedObject = lang.rawValue
        }
        if let zhIdx = TargetLanguage.allCases.firstIndex(of: .zhCN) {
            targetPopup.selectItem(at: zhIdx)
            service.targetLanguage = .zhCN
        }
        targetPopup.target = self
        targetPopup.action = #selector(didChangeTargetLang(_:))

        displayModePopup.controlSize = .small
        displayModePopup.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        for mode in SubtitleDisplayMode.allCases {
            displayModePopup.addItem(withTitle: "显示: \(mode.rawValue)")
            displayModePopup.lastItem?.representedObject = mode.rawValue
        }
        displayModePopup.target = self
        displayModePopup.action = #selector(didChangeDisplayMode(_:))

        closeButton.bezelStyle = .texturedRounded
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeButton.contentTintColor = NSColor.white.withAlphaComponent(0.75)
        closeButton.target = self
        closeButton.action = #selector(didTapClose)

        // Row 2: Recording Scope + Record Video + Subtitle Only + Start/Stop + Folder + Copy
        scopeButton.title = "范围: 全屏 ▾"
        scopeButton.bezelStyle = .rounded
        scopeButton.controlSize = .small
        scopeButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        scopeButton.target = self
        scopeButton.action = #selector(didTapScopeButton(_:))

        recordCheckbox.controlSize = .small
        recordCheckbox.state = .off
        recordCheckbox.attributedTitle = NSAttributedString(
            string: "录视频(.mp4)",
            attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11, weight: .medium)]
        )
        recordCheckbox.target = self
        recordCheckbox.action = #selector(didToggleRecordVideo)
        service.recordVideoEnabled = false

        subtitleOnlyCheckbox.controlSize = .small
        subtitleOnlyCheckbox.state = .on
        subtitleOnlyCheckbox.attributedTitle = NSAttributedString(
            string: "仅显示字幕",
            attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11, weight: .medium)]
        )
        subtitleOnlyCheckbox.toolTip = "开启后鼠标移开自动隐藏工具栏，仅留纯净字幕"
        subtitleOnlyCheckbox.target = self
        subtitleOnlyCheckbox.action = #selector(didToggleSubtitleOnly)

        toggleButton.title = "▶ 开始实时字幕"
        toggleButton.bezelStyle = .rounded
        toggleButton.controlSize = .small
        toggleButton.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        toggleButton.target = self
        toggleButton.action = #selector(didTapToggle)

        folderButton.title = "📂 目录"
        folderButton.bezelStyle = .rounded
        folderButton.controlSize = .small
        folderButton.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        folderButton.toolTip = "打开 ~/Movies/LiveTranslator"
        folderButton.target = self
        folderButton.action = #selector(didTapOpenFolder)

        copyButton.title = "复制"
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        copyButton.target = self
        copyButton.action = #selector(didTapCopy)

        // Row 3: Status + Live Audio VU Meters
        statusLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        statusLabel.textColor = NSColor.systemGreen.withAlphaComponent(0.92)

        configureMeter(sysMeter)
        configureMeter(micMeter)
        sysMeterLabel.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        sysMeterLabel.textColor = NSColor.white.withAlphaComponent(0.65)
        micMeterLabel.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        micMeterLabel.textColor = NSColor.white.withAlphaComponent(0.65)

        // Subtitle Lines
        originalLabel.font = NSFont.systemFont(ofSize: 14.5, weight: .regular)
        originalLabel.textColor = NSColor.white.withAlphaComponent(0.78)
        originalLabel.maximumNumberOfLines = 2
        originalLabel.lineBreakMode = .byTruncatingHead
        originalLabel.isSelectable = true

        translatedLabel.font = NSFont.systemFont(ofSize: 21, weight: .semibold)
        translatedLabel.textColor = NSColor(calibratedRed: 1.0, green: 0.96, blue: 0.78, alpha: 1.0)
        translatedLabel.maximumNumberOfLines = 3
        translatedLabel.lineBreakMode = .byTruncatingHead
        translatedLabel.isSelectable = true

        controlsRow = NSStackView(views: [
            sourcePopup, spokenPopup, arrowLabel, targetPopup, displayModePopup, NSView(), closeButton
        ])
        controlsRow.orientation = .horizontal
        controlsRow.alignment = .centerY
        controlsRow.spacing = 6

        controlsRow2 = NSStackView(views: [
            scopeButton, recordCheckbox, subtitleOnlyCheckbox, NSView(), toggleButton, folderButton, copyButton
        ])
        controlsRow2.orientation = .horizontal
        controlsRow2.alignment = .centerY
        controlsRow2.spacing = 6

        statusRow = NSStackView(views: [
            statusLabel, NSView(),
            sysMeterLabel, sysMeter,
            micMeterLabel, micMeter
        ])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6

        let mainStack = NSStackView(views: [controlsRow, controlsRow2, statusRow, originalLabel, translatedLabel])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 6
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            mainStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            mainStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            mainStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),

            controlsRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            controlsRow2.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            statusRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            originalLabel.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            translatedLabel.widthAnchor.constraint(equalTo: mainStack.widthAnchor),

            sysMeter.widthAnchor.constraint(equalToConstant: 56),
            sysMeter.heightAnchor.constraint(equalToConstant: 10),
            micMeter.widthAnchor.constraint(equalToConstant: 56),
            micMeter.heightAnchor.constraint(equalToConstant: 10)
        ])

        applyDisplayMode()
    }

    private func configureMeter(_ meter: NSLevelIndicator) {
        meter.levelIndicatorStyle = .continuousCapacity
        meter.minValue = 0
        meter.maxValue = 1.0
        meter.warningValue = 0.75
        meter.criticalValue = 0.92
        meter.doubleValue = 0
    }

    private func bindService() {
        service.onStatusChange = { [weak self] text, running in
            guard let self = self else { return }
            self.statusLabel.stringValue = text
            self.statusLabel.textColor = running
                ? (self.service.recordVideoEnabled ? .systemRed : .systemGreen)
                : NSColor.white.withAlphaComponent(0.65)
            self.toggleButton.title = running ? "⏹ 停止" : (self.service.recordVideoEnabled ? "● 开始录制/翻译" : "▶ 开始实时字幕")
            self.recordCheckbox.isEnabled = !running
            self.scopeButton.isEnabled = !running
            if !running {
                self.hideBorderWindow()
            }
            self.applyChromeVisibility()
        }

        service.onPendingSaveDecision = { [weak self] pending in
            self?.promptSaveDecision(for: pending)
        }

        service.onTranscriptUpdate = { [weak self] orig, trans in
            guard let self = self else { return }
            self.originalLabel.stringValue = orig
            if !trans.isEmpty {
                self.translatedLabel.stringValue = trans
            }
        }

        service.onAudioLevels = { [weak self] sys, mic in
            self?.sysMeter.doubleValue = Double(sys)
            self?.micMeter.doubleValue = Double(mic)
        }

        service.onRecordingSaved = { [weak self] mp4URL, srtURL, mdURL in
            guard let self = self else { return }
            self.hideBorderWindow()
            var saved: [String] = []
            if let mp4 = mp4URL { saved.append(mp4.lastPathComponent) }
            if let srt = srtURL { saved.append(srt.lastPathComponent) }
            if let md = mdURL { saved.append(md.lastPathComponent) }
            if !saved.isEmpty {
                self.statusLabel.stringValue = "✓ 已保存到 ~/Movies/LiveTranslator/：" + saved.joined(separator: " + ")
                self.statusLabel.textColor = .systemGreen
            }
        }

        service.onError = { [weak self] err in
            guard let self = self else { return }
            self.hideBorderWindow()
            self.statusLabel.stringValue = "⚠️ \(err)"
            self.statusLabel.textColor = .systemOrange
            self.toggleButton.title = self.service.recordVideoEnabled ? "● 开始录制/翻译" : "▶ 开始实时字幕"
            self.recordCheckbox.isEnabled = true
            self.scopeButton.isEnabled = true
        }
    }

    func toggleWindow() {
        if panel.isVisible {
            service.stop()
            hideBorderWindow()
            panel.orderOut(nil)
        } else {
            show()
        }
    }

    func show() {
        panel.orderFrontRegardless()
    }

    // MARK: - Display Mode & Clean Subtitle-Only Hover Mode

    private func applyDisplayMode() {
        switch displayMode {
        case .bilingual:
            originalLabel.isHidden = false
            translatedLabel.isHidden = false
            originalLabel.font = NSFont.systemFont(ofSize: 14.5, weight: .regular)
            originalLabel.textColor = NSColor.white.withAlphaComponent(0.78)
        case .targetOnly:
            originalLabel.isHidden = true
            translatedLabel.isHidden = false
        case .originalOnly:
            originalLabel.isHidden = false
            translatedLabel.isHidden = true
            originalLabel.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
            originalLabel.textColor = NSColor(calibratedRed: 1.0, green: 0.96, blue: 0.78, alpha: 1.0)
        }
    }

    private func applyChromeVisibility() {
        // Only auto-hide toolbar while actively running so the user NEVER loses the Start/Control UI when idle!
        let hideControls = service.isRunning && subtitleOnlyMode && !isHovering
        controlsRow.isHidden = hideControls
        controlsRow2.isHidden = hideControls
        statusRow.isHidden = hideControls
        container.layer?.backgroundColor = NSColor.black.withAlphaComponent(hideControls ? 0.56 : 0.80).cgColor
        container.layer?.borderColor = NSColor.white.withAlphaComponent(hideControls ? 0.08 : 0.22).cgColor
    }

    // MARK: - Recording Scope Picker (Full Screen / Custom Region / Single Window Background)

    @objc private func didTapScopeButton(_ sender: NSButton) {
        let menu = NSMenu()

        let fullItem = NSMenuItem(title: "全屏录制", action: #selector(selectFullScreenScope), keyEquivalent: "")
        fullItem.target = self
        menu.addItem(fullItem)

        let regionItem = NSMenuItem(title: "框选区域录制…（拖拽画框）", action: #selector(selectRegionScope), keyEquivalent: "")
        regionItem.target = self
        menu.addItem(regionItem)

        menu.addItem(.separator())

        let winHeader = NSMenuItem(title: "单窗口后台录制（遮挡也能录）：", action: nil, keyEquivalent: "")
        winHeader.isEnabled = false
        menu.addItem(winHeader)

        let loadingItem = NSMenuItem(title: "正在刷新窗口列表…", action: nil, keyEquivalent: "")
        loadingItem.isEnabled = false
        menu.addItem(loadingItem)

        LiveMeetingCaptionService.fetchAvailableWindows { [weak self] windows in
            guard let self = self else { return }
            menu.removeItem(loadingItem)
            if windows.isEmpty {
                let empty = NSMenuItem(title: "（未检测到可用窗口）", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                menu.addItem(empty)
            } else {
                for win in windows.prefix(20) {
                    let item = NSMenuItem(title: win.displayLabel, action: #selector(self.selectSingleWindowScope(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = win
                    menu.addItem(item)
                }
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        }
    }

    @objc private func selectFullScreenScope() {
        currentRegionRect = nil
        service.recordingScope = .fullScreen
        scopeButton.title = "范围: 全屏 ▾"
        statusLabel.stringValue = "已切换为全屏录制"
    }

    @objc private func selectRegionScope() {
        panel.orderOut(nil)
        regionSelector.selectRegion { [weak self] rect, screen in
            guard let self = self else { return }
            self.isHovering = true
            self.applyChromeVisibility()
            NSApp.activate(ignoringOtherApps: true)
            self.panel.makeKeyAndOrderFront(nil)

            guard let rect = rect, let screen = screen else { return }
            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? CGMainDisplayID()
            self.currentRegionRect = rect
            self.service.recordingScope = .region(rect: rect, displayID: displayID)
            self.scopeButton.title = "范围: \(Int(rect.width))×\(Int(rect.height)) ▾"
            self.statusLabel.stringValue = "已框选区域 \(Int(rect.width))×\(Int(rect.height))，点击右侧开始录制/翻译"

            // Center subtitle bar near the bottom of the selected region, clamped safely inside visible screen
            let vf = screen.visibleFrame
            let barW = min(vf.width - 24, max(self.panel.minSize.width, min(860, rect.width - 16)))
            let barH = max(185, self.panel.frame.height)
            let rawX = rect.midX - barW / 2
            let rawY = rect.minY + 12
            let barX = max(vf.minX + 12, min(rawX, vf.maxX - barW - 12))
            let barY = max(vf.minY + 12, min(rawY, vf.maxY - barH - 12))
            self.panel.setFrame(NSRect(x: barX, y: barY, width: barW, height: barH), display: true, animate: true)
        }
    }

    @objc private func selectSingleWindowScope(_ sender: NSMenuItem) {
        guard let win = sender.representedObject as? WindowCandidate else { return }
        currentRegionRect = nil
        service.recordingScope = .singleWindow(windowID: win.windowID, title: win.displayLabel)
        let short = win.appName.count > 10 ? String(win.appName.prefix(10)) + "…" : win.appName
        scopeButton.title = "窗口: \(short) ▾"
        statusLabel.stringValue = "已选单窗口后台录制：\(win.displayLabel)（即使切到别的软件也会持续录此窗口）"
    }

    private func showBorderWindowIfNeeded() {
        hideBorderWindow()
        guard service.recordVideoEnabled, let rect = currentRegionRect else {
            service.excludedWindowNumbers = []
            return
        }
        let bw = RecordingBorderWindow(regionRect: rect)
        bw.orderFrontRegardless()
        borderWindow = bw
        service.excludedWindowNumbers = [CGWindowID(bw.windowNumber)]
    }

    private func hideBorderWindow() {
        borderWindow?.orderOut(nil)
        borderWindow = nil
        service.excludedWindowNumbers = []
    }

    // MARK: - Actions

    @objc private func didChangeDisplayMode(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let mode = SubtitleDisplayMode(rawValue: raw) else { return }
        displayMode = mode
        applyDisplayMode()
    }

    @objc private func didToggleSubtitleOnly() {
        subtitleOnlyMode = (subtitleOnlyCheckbox.state == .on)
        applyChromeVisibility()
    }

    @objc private func didToggleRecordVideo() {
        service.recordVideoEnabled = (recordCheckbox.state == .on)
        if !service.isRunning {
            toggleButton.title = service.recordVideoEnabled ? "● 开始录制/翻译" : "▶ 开始实时字幕"
        }
    }

    @objc private func didTapToggle() {
        if service.isRunning {
            service.stop()
        } else {
            originalLabel.stringValue = ""
            translatedLabel.stringValue = "正在监听声音…"
            showBorderWindowIfNeeded()
            service.start()
        }
    }

    @objc private func didChangeAudioSource(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let src = AudioInputSource(rawValue: raw) else { return }
        let wasRunning = service.isRunning
        if wasRunning { service.stop() }
        service.audioSource = src
        if wasRunning {
            showBorderWindowIfNeeded()
            service.start()
        }
    }

    @objc private func didChangeSpokenLang(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let lang = SpokenLanguage(rawValue: raw) else { return }
        let wasRunning = service.isRunning
        if wasRunning { service.stop() }
        service.spokenLanguage = lang
        if wasRunning {
            showBorderWindowIfNeeded()
            service.start()
        }
    }

    @objc private func didChangeTargetLang(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let lang = TargetLanguage(rawValue: raw) else { return }
        service.targetLanguage = lang
    }

    @objc private func didTapOpenFolder() {
        NSWorkspace.shared.open(LiveMeetingCaptionService.outputDirectory)
    }

    @objc private func didTapCopy() {
        let text = service.fullTranscriptText()
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copyButton.title = "已复制✓"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.copyButton.title = "复制"
        }
    }

    private func promptSaveDecision(for pending: PendingSessionData) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "录制/字幕已停止，是否保存？"

        var parts: [String] = []
        if let mp4 = pending.videoURL {
            let sizeMB: String
            if let attrs = try? FileManager.default.attributesOfItem(atPath: mp4.path),
               let bytes = attrs[.size] as? Int64 {
                sizeMB = String(format: "%.1f MB", Double(bytes) / 1_048_576.0)
            } else {
                sizeMB = "MP4"
            }
            parts.append("• 视频录像：\(mp4.lastPathComponent)（\(sizeMB)）")
        }
        if !pending.segments.isEmpty {
            parts.append("• 双语字幕与文本：共 \(pending.segments.count) 条（.srt + .md）")
        }
        parts.append("\n保存位置：~/Movies/LiveTranslator/")
        alert.informativeText = parts.joined(separator: "\n")

        let hasVideo = (pending.videoURL != nil)
        let hasText = !pending.segments.isEmpty

        if hasVideo && hasText {
            alert.addButton(withTitle: "全部保存（视频+双语文本）")
            alert.addButton(withTitle: "仅保存双语文本（删视频）")
            alert.addButton(withTitle: "不保存（丢弃）")
        } else {
            alert.addButton(withTitle: "保存")
            alert.addButton(withTitle: "不保存（丢弃）")
        }

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()

        if hasVideo && hasText {
            switch response {
            case .alertFirstButtonReturn:
                service.finalizePending(pending, saveVideo: true, saveText: true)
            case .alertSecondButtonReturn:
                service.finalizePending(pending, saveVideo: false, saveText: true)
            default:
                service.finalizePending(pending, saveVideo: false, saveText: false)
            }
        } else {
            if response == .alertFirstButtonReturn {
                service.finalizePending(pending, saveVideo: hasVideo, saveText: hasText)
            } else {
                service.finalizePending(pending, saveVideo: false, saveText: false)
            }
        }
    }

    @objc private func didTapClose() {
        service.stop()
        hideBorderWindow()
        panel.orderOut(nil)
    }
}
