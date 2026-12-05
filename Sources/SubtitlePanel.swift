import Cocoa

enum SubtitleDisplayMode: String, CaseIterable {
    case bilingual = "双语"
    case targetOnly = "仅译文"
    case originalOnly = "仅原文"
}

final class SubtitleOverlayController: NSObject {
    /// Window 1: Always-visible floating Control Bar — strictly invisible in recordings (sharingType = .none + excluded).
    let controlPanel: KeyablePanel
    /// Window 2: Pure translucent Subtitle Bar — zero buttons; optionally burned into video or kept eye-only.
    let subtitlePanel: KeyablePanel

    private let service = LiveMeetingCaptionService()
    private let regionSelector = RegionSelectorOverlay()
    private var borderWindow: RecordingBorderWindow?

    private let sourcePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let spokenPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let arrowLabel = NSTextField(labelWithString: "→")
    private let targetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let displayModePopup = NSPopUpButton(frame: .zero, pullsDown: false)

    private let scopeButton = NSButton()
    private let recordModePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let burnSubtitleCheckbox = NSButton(checkboxWithTitle: "字幕录进视频", target: nil, action: nil)
    private let toggleButton = NSButton()
    private let folderButton = NSButton()
    private let copyButton = NSButton()
    private let closeButton = NSButton()

    private let statusLabel = NSTextField(labelWithString: "控制条永久悬浮且不被录屏 · 支持多屏框选/单窗口后台录制/双语字幕")
    private let sysMeterLabel = NSTextField(labelWithString: "内录")
    private let sysMeter = NSLevelIndicator()
    private let micMeterLabel = NSTextField(labelWithString: "麦")
    private let micMeter = NSLevelIndicator()

    private let originalLabel = NSTextField(wrappingLabelWithString: "")
    private let translatedLabel = NSTextField(wrappingLabelWithString: "实时双语字幕将显示在这里…")

    private var displayMode: SubtitleDisplayMode = .bilingual
    private var burnSubtitlesIntoVideo: Bool = true
    private var currentRegionRect: CGRect?

    override init() {
        let activeScreen = Self.screenAtCursor() ?? NSScreen.main
        let vf = activeScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let ctrlW: CGFloat = 840
        let ctrlH: CGFloat = 102
        let ctrlRect = NSRect(
            x: vf.midX - ctrlW / 2,
            y: vf.maxY - ctrlH - 18,
            width: ctrlW,
            height: ctrlH
        )
        self.controlPanel = KeyablePanel(
            contentRect: ctrlRect,
            styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        let subW: CGFloat = 780
        let subH: CGFloat = 96
        let subRect = NSRect(
            x: vf.midX - subW / 2,
            y: vf.minY + 42,
            width: subW,
            height: subH
        )
        self.subtitlePanel = KeyablePanel(
            contentRect: subRect,
            styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )

        super.init()
        setupPanels()
        setupControlUI()
        setupSubtitleUI()
        bindService()
    }

    private static func screenAtCursor() -> NSScreen? {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) })
    }

    private static func displayID(for screen: NSScreen?) -> CGDirectDisplayID {
        if let screen = screen,
           let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return CGDirectDisplayID(num.uint32Value)
        }
        return CGMainDisplayID()
    }

    private func setupPanels() {
        // Control Bar: always visible on screen, NEVER captured in screen recording!
        controlPanel.titleVisibility = .hidden
        controlPanel.titlebarAppearsTransparent = true
        controlPanel.isMovableByWindowBackground = true
        controlPanel.level = .floating
        controlPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        controlPanel.isOpaque = false
        controlPanel.backgroundColor = .clear
        controlPanel.hasShadow = true
        controlPanel.sharingType = .none
        controlPanel.standardWindowButton(.closeButton)?.isHidden = true
        controlPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        controlPanel.standardWindowButton(.zoomButton)?.isHidden = true

        // Pure Subtitle Bar: clean floating text only (always dark translucent for high-contrast subtitles)
        subtitlePanel.appearance = NSAppearance(named: .darkAqua)
        subtitlePanel.titleVisibility = .hidden
        subtitlePanel.titlebarAppearsTransparent = true
        subtitlePanel.isMovableByWindowBackground = true
        subtitlePanel.level = .floating
        subtitlePanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        subtitlePanel.isOpaque = false
        subtitlePanel.backgroundColor = .clear
        subtitlePanel.hasShadow = true
        subtitlePanel.minSize = NSSize(width: 360, height: 64)
        subtitlePanel.sharingType = burnSubtitlesIntoVideo ? .readOnly : .none
        subtitlePanel.standardWindowButton(.closeButton)?.isHidden = true
        subtitlePanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        subtitlePanel.standardWindowButton(.zoomButton)?.isHidden = true
    }

    private func setupControlUI() {
        // Adaptive native frosted glass: crisp light appearance in Light Mode, dark in Dark Mode
        let container = NSVisualEffectView(frame: controlPanel.contentView!.bounds)
        container.autoresizingMask = [.width, .height]
        container.material = .popover
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.8
        container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        controlPanel.contentView = container

        // Row 1: Audio Source + Spoken -> Target + Display Mode + Close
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

        arrowLabel.textColor = .secondaryLabelColor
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
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(didTapClose)

        // Row 2: Scope + Record Video + Burn Subtitles + Start/Stop + Folder + Copy
        scopeButton.title = "范围: 全屏 ▾"
        scopeButton.bezelStyle = .rounded
        scopeButton.controlSize = .small
        scopeButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        scopeButton.target = self
        scopeButton.action = #selector(didTapScopeButton(_:))

        recordModePopup.controlSize = .small
        recordModePopup.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        for mode in CaptureRecordMode.allCases {
            recordModePopup.addItem(withTitle: mode.rawValue)
            recordModePopup.lastItem?.representedObject = mode.rawValue
        }
        recordModePopup.selectItem(at: 0)
        recordModePopup.target = self
        recordModePopup.action = #selector(didChangeRecordMode(_:))
        service.recordMode = .subtitleOnly

        burnSubtitleCheckbox.controlSize = .small
        burnSubtitleCheckbox.state = .on
        burnSubtitleCheckbox.title = "字幕录进视频"
        burnSubtitleCheckbox.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        burnSubtitleCheckbox.toolTip = "勾选=纯净字幕条录进MP4；取消=仅屏幕可见，MP4无字幕（仅存外挂.srt）"
        burnSubtitleCheckbox.target = self
        burnSubtitleCheckbox.action = #selector(didToggleBurnSubtitle)
        burnSubtitlesIntoVideo = true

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
        folderButton.toolTip = "打开 ~/Documents/LiveTranslator"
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
        statusLabel.textColor = .secondaryLabelColor

        configureMeter(sysMeter)
        configureMeter(micMeter)
        sysMeterLabel.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        sysMeterLabel.textColor = .secondaryLabelColor
        micMeterLabel.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        micMeterLabel.textColor = .secondaryLabelColor

        let row1 = NSStackView(views: [
            sourcePopup, spokenPopup, arrowLabel, targetPopup, displayModePopup, NSView(), closeButton
        ])
        row1.orientation = .horizontal
        row1.alignment = .centerY
        row1.spacing = 6

        let row2 = NSStackView(views: [
            recordModePopup, scopeButton, burnSubtitleCheckbox, NSView(), toggleButton, folderButton, copyButton
        ])
        row2.orientation = .horizontal
        row2.alignment = .centerY
        row2.spacing = 6

        let row3 = NSStackView(views: [
            statusLabel, NSView(),
            sysMeterLabel, sysMeter,
            micMeterLabel, micMeter
        ])
        row3.orientation = .horizontal
        row3.alignment = .centerY
        row3.spacing = 6

        let stack = NSStackView(views: [row1, row2, row3])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),

            row1.widthAnchor.constraint(equalTo: stack.widthAnchor),
            row2.widthAnchor.constraint(equalTo: stack.widthAnchor),
            row3.widthAnchor.constraint(equalTo: stack.widthAnchor),

            sysMeter.widthAnchor.constraint(equalToConstant: 56),
            sysMeter.heightAnchor.constraint(equalToConstant: 10),
            micMeter.widthAnchor.constraint(equalToConstant: 56),
            micMeter.heightAnchor.constraint(equalToConstant: 10)
        ])
    }

    private func setupSubtitleUI() {
        let container = NSView(frame: subtitlePanel.contentView!.bounds)
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.6
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        subtitlePanel.contentView = container

        originalLabel.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        originalLabel.textColor = NSColor.white.withAlphaComponent(0.82)
        originalLabel.maximumNumberOfLines = 2
        originalLabel.lineBreakMode = .byTruncatingHead
        originalLabel.isSelectable = true

        translatedLabel.font = NSFont.systemFont(ofSize: 21, weight: .semibold)
        translatedLabel.textColor = NSColor(calibratedRed: 1.0, green: 0.96, blue: 0.78, alpha: 1.0)
        translatedLabel.maximumNumberOfLines = 3
        translatedLabel.lineBreakMode = .byTruncatingHead
        translatedLabel.isSelectable = true

        let stack = NSStackView(views: [originalLabel, translatedLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
            originalLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            translatedLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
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
            let isRec = (self.service.recordMode != .subtitleOnly)
            self.statusLabel.textColor = running
                ? (isRec ? .systemRed : .systemGreen)
                : .secondaryLabelColor
            if running {
                self.toggleButton.title = "⏹ 停止"
            } else {
                self.selectRecordMode(self.service.recordMode)
            }
            self.recordModePopup.isEnabled = !running
            if running {
                self.scopeButton.isEnabled = false
                self.burnSubtitleCheckbox.isEnabled = false
            }
            if !running {
                self.hideBorderWindow()
            }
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
                self.statusLabel.stringValue = "✓ 已保存到 ~/Documents/LiveTranslator/：" + saved.joined(separator: " + ")
                self.statusLabel.textColor = .systemGreen
            }
        }

        service.onError = { [weak self] err in
            guard let self = self else { return }
            self.hideBorderWindow()
            self.statusLabel.stringValue = "⚠️ \(err)"
            self.statusLabel.textColor = .systemOrange
            self.recordModePopup.isEnabled = true
            self.selectRecordMode(self.service.recordMode)
        }
    }

    func toggleWindow() {
        if controlPanel.isVisible {
            service.stop()
            hideBorderWindow()
            controlPanel.orderOut(nil)
            subtitlePanel.orderOut(nil)
        } else {
            show()
        }
    }

    func show() {
        // Place both panels cleanly on the screen where the mouse currently is (supports external displays!)
        if let screen = Self.screenAtCursor() {
            let vf = screen.visibleFrame
            let ctrlSize = controlPanel.frame.size
            let subSize = subtitlePanel.frame.size
            controlPanel.setFrameOrigin(NSPoint(
                x: vf.midX - ctrlSize.width / 2,
                y: vf.maxY - ctrlSize.height - 18
            ))
            if currentRegionRect == nil {
                subtitlePanel.setFrameOrigin(NSPoint(
                    x: vf.midX - subSize.width / 2,
                    y: vf.minY + 42
                ))
            }
        }
        controlPanel.orderFrontRegardless()
        subtitlePanel.orderFrontRegardless()
    }

    // MARK: - Display Mode & Recording Exclusions

    private func applyDisplayMode() {
        switch displayMode {
        case .bilingual:
            originalLabel.isHidden = false
            translatedLabel.isHidden = false
            originalLabel.font = NSFont.systemFont(ofSize: 15, weight: .regular)
            originalLabel.textColor = NSColor.white.withAlphaComponent(0.82)
        case .targetOnly:
            originalLabel.isHidden = true
            translatedLabel.isHidden = false
        case .originalOnly:
            originalLabel.isHidden = false
            translatedLabel.isHidden = true
            originalLabel.font = NSFont.systemFont(ofSize: 21, weight: .semibold)
            originalLabel.textColor = NSColor(calibratedRed: 1.0, green: 0.96, blue: 0.78, alpha: 1.0)
        }
    }

    private func syncExcludedWindows() {
        var excluded: [CGWindowID] = [CGWindowID(controlPanel.windowNumber)]
        if let bw = borderWindow {
            excluded.append(CGWindowID(bw.windowNumber))
        }
        if !burnSubtitlesIntoVideo {
            excluded.append(CGWindowID(subtitlePanel.windowNumber))
        }
        service.excludedWindowNumbers = excluded
        service.preferredDisplayID = Self.displayID(for: controlPanel.screen ?? NSScreen.main)
    }

    // MARK: - Recording Scope Picker (Full Screen / Custom Region / Single Window Background)

    @objc private func didTapScopeButton(_ sender: NSButton) {
        let menu = NSMenu()

        let fullItem = NSMenuItem(title: "全屏录制（当前控制条所在屏幕）", action: #selector(selectFullScreenScope), keyEquivalent: "")
        fullItem.target = self
        menu.addItem(fullItem)

        let regionItem = NSMenuItem(title: "框选区域录制…（支持外接屏拖拽画框）", action: #selector(selectRegionScope), keyEquivalent: "")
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
        hideBorderWindow()
        service.recordingScope = .fullScreen
        scopeButton.title = "范围: 全屏 ▾"
        statusLabel.stringValue = "已切换为全屏录制（自动跟随控制条所在屏幕）"
    }

    @objc private func selectRegionScope() {
        // Temporarily hide subtitle bar while dragging; keep control bar ready to pop right back on the chosen screen
        subtitlePanel.orderOut(nil)
        controlPanel.orderOut(nil)

        regionSelector.selectRegion { [weak self] rect, screen in
            guard let self = self else { return }

            if let rect = rect, let screen = screen {
                let dispID = Self.displayID(for: screen)
                self.currentRegionRect = rect
                self.service.recordingScope = .region(rect: rect, displayID: dispID)
                self.service.preferredDisplayID = dispID

                // Auto-enable MP4 recording when user explicitly drags a capture region
                self.selectRecordMode(.videoAndAudio)

                self.scopeButton.title = "范围: \(Int(rect.width))×\(Int(rect.height)) ▾"
                self.statusLabel.stringValue = "已框选区域 \(Int(rect.width))×\(Int(rect.height))（已自动切换录视频），点「开始录制/翻译」即可"

                // Place Control Bar cleanly at the top-center of the EXACT screen where the user dragged!
                let vf = screen.visibleFrame
                let ctrlSize = self.controlPanel.frame.size
                let ctrlX = max(vf.minX + 12, min(vf.midX - ctrlSize.width / 2, vf.maxX - ctrlSize.width - 12))
                let ctrlY = vf.maxY - ctrlSize.height - 14
                self.controlPanel.setFrameOrigin(NSPoint(x: ctrlX, y: ctrlY))

                // Place Pure Subtitle Bar cleanly inside the bottom of the dragged region
                let subW = min(max(360, rect.width - 20), rect.width)
                let subH = self.subtitlePanel.frame.height
                let subX = rect.midX - subW / 2
                let subY = max(vf.minY + 8, rect.minY + 10)
                self.subtitlePanel.setFrame(NSRect(x: subX, y: subY, width: subW, height: subH), display: true, animate: false)

                // Show preview red dashed border around the selected region
                self.showBorderWindowIfNeeded(forcePreview: true)
            } else {
                self.statusLabel.stringValue = "已取消框选（或选区小于 60×60），仍保持当前范围"
            }

            // Always bring BOTH windows back to front immediately on the active screen!
            NSApp.activate(ignoringOtherApps: true)
            self.subtitlePanel.orderFrontRegardless()
            self.controlPanel.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func selectSingleWindowScope(_ sender: NSMenuItem) {
        guard let win = sender.representedObject as? WindowCandidate else { return }
        currentRegionRect = nil
        hideBorderWindow()
        service.recordingScope = .singleWindow(windowID: win.windowID, title: win.displayLabel)
        selectRecordMode(.videoAndAudio)
        let short = win.appName.count > 10 ? String(win.appName.prefix(10)) + "…" : win.appName
        scopeButton.title = "窗口: \(short) ▾"
        statusLabel.stringValue = "已选单窗口后台录制：\(win.displayLabel)"
    }

    private func showBorderWindowIfNeeded(forcePreview: Bool = false) {
        hideBorderWindow()
        guard (forcePreview || service.recordVideoEnabled), let rect = currentRegionRect else {
            syncExcludedWindows()
            return
        }
        let bw = RecordingBorderWindow(regionRect: rect)
        bw.sharingType = .none
        bw.orderFrontRegardless()
        borderWindow = bw
        syncExcludedWindows()
    }

    private func hideBorderWindow() {
        borderWindow?.orderOut(nil)
        borderWindow = nil
        syncExcludedWindows()
    }

    // MARK: - Actions

    @objc private func didChangeDisplayMode(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let mode = SubtitleDisplayMode(rawValue: raw) else { return }
        displayMode = mode
        applyDisplayMode()
    }

    @objc private func didToggleBurnSubtitle() {
        burnSubtitlesIntoVideo = (burnSubtitleCheckbox.state == .on)
        subtitlePanel.sharingType = burnSubtitlesIntoVideo ? .readOnly : .none
        syncExcludedWindows()
    }

    private func selectRecordMode(_ mode: CaptureRecordMode) {
        service.recordMode = mode
        if let idx = CaptureRecordMode.allCases.firstIndex(of: mode) {
            recordModePopup.selectItem(at: idx)
        }
        let isVideo = (mode == .videoAndAudio)
        scopeButton.isEnabled = isVideo
        burnSubtitleCheckbox.isEnabled = isVideo
        if !service.isRunning {
            switch mode {
            case .subtitleOnly: toggleButton.title = "▶ 开始实时字幕"
            case .audioOnly: toggleButton.title = "● 开始录音/翻译"
            case .videoAndAudio: toggleButton.title = "● 开始录制/翻译"
            }
        }
    }

    @objc private func didChangeRecordMode(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let mode = CaptureRecordMode(rawValue: raw) else { return }
        selectRecordMode(mode)
        if mode == .audioOnly {
            hideBorderWindow()
            statusLabel.stringValue = "已切换为「仅录音 (.m4a)」：不录画面、超低占用，同时生成实时双语字幕"
        }
    }

    @objc private func didTapToggle() {
        if service.isRunning {
            service.stop()
        } else {
            originalLabel.stringValue = ""
            translatedLabel.stringValue = "正在监听声音…"
            showBorderWindowIfNeeded()
            syncExcludedWindows()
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
            syncExcludedWindows()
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
            syncExcludedWindows()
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
        if let m4a = pending.audioURL {
            let sizeMB: String
            if let attrs = try? FileManager.default.attributesOfItem(atPath: m4a.path),
               let bytes = attrs[.size] as? Int64 {
                sizeMB = String(format: "%.2f MB", Double(bytes) / 1_048_576.0)
            } else {
                sizeMB = "M4A"
            }
            parts.append("• 纯录音文件：\(m4a.lastPathComponent)（\(sizeMB)）")
        }
        if !pending.segments.isEmpty {
            parts.append("• 双语字幕与文本：共 \(pending.segments.count) 条（.srt + .md）")
        }
        parts.append("\n保存位置：~/Documents/LiveTranslator/")
        alert.informativeText = parts.joined(separator: "\n")

        let hasMedia = (pending.videoURL != nil || pending.audioURL != nil)
        let mediaWord = (pending.audioURL != nil && pending.videoURL == nil) ? "录音" : "视频"
        let hasText = !pending.segments.isEmpty

        if hasMedia && hasText {
            alert.addButton(withTitle: "全部保存（\(mediaWord)+双语文本）")
            alert.addButton(withTitle: "仅保存双语文本（删\(mediaWord)）")
            alert.addButton(withTitle: "不保存（丢弃）")
        } else {
            alert.addButton(withTitle: "保存")
            alert.addButton(withTitle: "不保存（丢弃）")
        }

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()

        if hasMedia && hasText {
            switch response {
            case .alertFirstButtonReturn:
                service.finalizePending(pending, saveMedia: true, saveText: true)
            case .alertSecondButtonReturn:
                service.finalizePending(pending, saveMedia: false, saveText: true)
            default:
                service.finalizePending(pending, saveMedia: false, saveText: false)
            }
        } else {
            if response == .alertFirstButtonReturn {
                service.finalizePending(pending, saveMedia: hasMedia, saveText: hasText)
            } else {
                service.finalizePending(pending, saveMedia: false, saveText: false)
            }
        }
    }

    @objc private func didTapClose() {
        service.stop()
        hideBorderWindow()
        controlPanel.orderOut(nil)
        subtitlePanel.orderOut(nil)
    }
}
