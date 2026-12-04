import Carbon
import Cocoa

enum FloatingPanelMode: Int {
    case translate = 0
    case writing = 1
}

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class FloatingTranslatorController: NSObject, NSTextViewDelegate {
    let panel: KeyablePanel
    private let modeSegment = NSSegmentedControl(labels: ["翻译", "纠错润色"], trackingMode: .selectOne, target: nil, action: nil)
    private let langPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let stylePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let diffCheck = NSButton(checkboxWithTitle: "对比", target: nil, action: nil)
    private let runPolishButton = NSButton(title: "润色", target: nil, action: nil)
    private let settingsButton = NSButton()
    private let detectedBadge = NSTextField(labelWithString: "")
    private let statusSpinner = NSProgressIndicator()
    private let pinButton = NSButton()
    private let ocrButton = NSButton()
    private let replaceButton = NSButton()
    private let copyButton = NSButton()
    private let closeButton = NSButton()

    private let sourceScroll = NSScrollView()
    private let sourceTextView = NSTextView()
    private let targetScroll = NSScrollView()
    private let targetTextView = NSTextView()
    private let notesScroll = NSScrollView()
    private let notesTextView = NSTextView()
    private var notesHeightConstraint: NSLayoutConstraint?

    private let footerLabel = NSTextField(labelWithString: "⌥⌘T 划词 · ⌥⌘P 润色 · ⌥⌘S OCR · Esc 关闭")

    var isPinned: Bool = false {
        didSet { updatePinAppearance() }
    }

    var targetLanguage: TargetLanguage = .auto {
        didSet { syncLangPopup() }
    }

    var writingStyle: WritingStyle = .proofread {
        didSet { syncStylePopup() }
    }

    private(set) var mode: FloatingPanelMode = .translate

    var onRequestOCR: (() -> Void)?
    var onTargetLanguageChanged: ((TargetLanguage) -> Void)?
    var onWritingStyleChanged: ((WritingStyle) -> Void)?
    var onRequestReplaceText: ((String) -> Void)?

    private var debounceWorkItem: DispatchWorkItem?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var currentRequestID: Int = 0
    private var lastResultText: String = ""
    private var lastWritingResult: WritingResult?
    private var canReplaceSelection: Bool = false

    override init() {
        let contentRect = NSRect(x: 0, y: 0, width: 520, height: 360)
        self.panel = KeyablePanel(
            contentRect: contentRect,
            styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        setupPanel()
        setupUI()
        setupMonitors()
    }

    deinit {
        if let m = globalClickMonitor { NSEvent.removeMonitor(m) }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m) }
    }

    private func setupPanel() {
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = NSSize(width: 420, height: 280)
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
    }

    private func setupUI() {
        let fx = NSVisualEffectView(frame: panel.contentView!.bounds)
        fx.autoresizingMask = [.width, .height]
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 14
        fx.layer?.masksToBounds = true
        fx.layer?.borderWidth = 0.5
        fx.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        panel.contentView = fx

        // Mode switcher (Translate | Writing Polish)
        modeSegment.controlSize = .small
        modeSegment.segmentStyle = .rounded
        modeSegment.selectedSegment = 0
        modeSegment.target = self
        modeSegment.action = #selector(didChangeMode(_:))

        // Target language dropdown (Translate mode)
        langPopup.controlSize = .small
        langPopup.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        langPopup.target = self
        langPopup.action = #selector(didSelectLanguage(_:))
        for lang in TargetLanguage.allCases {
            langPopup.addItem(withTitle: lang.displayName)
            langPopup.lastItem?.representedObject = lang.rawValue
        }

        // Writing style dropdown (Writing mode)
        stylePopup.controlSize = .small
        stylePopup.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        stylePopup.target = self
        stylePopup.action = #selector(didSelectStyle(_:))
        for style in WritingStyle.allCases {
            stylePopup.addItem(withTitle: style.displayName)
            stylePopup.lastItem?.representedObject = style.rawValue
        }

        diffCheck.controlSize = .small
        diffCheck.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        diffCheck.state = .on
        diffCheck.toolTip = "高亮显示修改差异（红色删除 / 绿色新增）"
        diffCheck.target = self
        diffCheck.action = #selector(didToggleDiff)

        runPolishButton.bezelStyle = .rounded
        runPolishButton.controlSize = .small
        runPolishButton.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        runPolishButton.toolTip = "执行拼写纠正与润色 (⌘↵)"
        runPolishButton.target = self
        runPolishButton.action = #selector(didTapRunPolish)

        detectedBadge.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        detectedBadge.textColor = .secondaryLabelColor
        detectedBadge.lineBreakMode = .byTruncatingTail

        statusSpinner.style = .spinning
        statusSpinner.controlSize = .small
        statusSpinner.isDisplayedWhenStopped = false

        configureIconButton(settingsButton, symbol: "gearshape", tooltip: "AI 润色设置 (DeepSeek / Gemini / OpenAI / Ollama)", action: #selector(didTapSettings))
        configureIconButton(ocrButton, symbol: "viewfinder", tooltip: "Screen OCR (⌥⌘S)", action: #selector(didTapOCR))
        configureIconButton(pinButton, symbol: "pin", tooltip: "Pin Window", action: #selector(didTapPin))
        configureIconButton(closeButton, symbol: "xmark", tooltip: "Close (Esc)", action: #selector(didTapClose))

        replaceButton.title = "替换原文"
        replaceButton.bezelStyle = .rounded
        replaceButton.controlSize = .small
        replaceButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        replaceButton.toolTip = "将结果直接粘贴替换刚才选中的文字"
        replaceButton.target = self
        replaceButton.action = #selector(didTapReplace)
        replaceButton.isHidden = true

        copyButton.title = "Copy"
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        copyButton.target = self
        copyButton.action = #selector(didTapCopy)

        configureTextView(sourceTextView, editable: true, fontSize: 13.5, color: .secondaryLabelColor)
        sourceTextView.delegate = self
        configureScrollView(sourceScroll, documentView: sourceTextView)

        let divider = NSBox()
        divider.boxType = .separator

        configureTextView(targetTextView, editable: false, fontSize: 14.5, color: .labelColor)
        configureScrollView(targetScroll, documentView: targetTextView)

        configureTextView(notesTextView, editable: false, fontSize: 11.5, color: .secondaryLabelColor)
        configureScrollView(notesScroll, documentView: notesTextView)
        notesScroll.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08)
        notesScroll.isHidden = true

        footerLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footerLabel.textColor = .tertiaryLabelColor
        footerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerStack = NSStackView(views: [
            modeSegment,
            langPopup,
            stylePopup,
            diffCheck,
            runPolishButton,
            statusSpinner,
            NSView(),
            settingsButton,
            ocrButton,
            pinButton,
            closeButton
        ])
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = 6

        let footerStack = NSStackView(views: [footerLabel, NSView(), detectedBadge, replaceButton, copyButton])
        footerStack.orientation = .horizontal
        footerStack.alignment = .centerY
        footerStack.spacing = 6

        let mainStack = NSStackView(views: [headerStack, sourceScroll, divider, targetScroll, notesScroll, footerStack])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 8
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        fx.addSubview(mainStack)

        let notesHeight = notesScroll.heightAnchor.constraint(equalToConstant: 0)
        self.notesHeightConstraint = notesHeight

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: fx.topAnchor, constant: 12),
            mainStack.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 14),
            mainStack.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -14),
            mainStack.bottomAnchor.constraint(equalTo: fx.bottomAnchor, constant: -10),

            headerStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            sourceScroll.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            targetScroll.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            notesScroll.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            footerStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),

            sourceScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
            targetScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 105),
            sourceScroll.heightAnchor.constraint(equalTo: targetScroll.heightAnchor, multiplier: 0.65),
            notesHeight
        ])

        updatePinAppearance()
        syncLangPopup()
        syncStylePopup()
        applyModeUI()
    }

    private func configureIconButton(_ button: NSButton, symbol: String, tooltip: String, action: Selector) {
        button.bezelStyle = .texturedRounded
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        button.imagePosition = .imageOnly
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.contentTintColor = .secondaryLabelColor
    }

    private func configureTextView(_ tv: NSTextView, editable: Bool, fontSize: CGFloat, color: NSColor) {
        tv.isEditable = editable
        tv.isSelectable = true
        tv.isRichText = false
        tv.drawsBackground = false
        tv.font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        tv.textColor = color
        tv.insertionPointColor = .controlAccentColor
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
    }

    private func configureScrollView(_ sv: NSScrollView, documentView: NSTextView) {
        sv.documentView = documentView
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.drawsBackground = true
        sv.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.32)
        sv.wantsLayer = true
        sv.layer?.cornerRadius = 8
        sv.layer?.masksToBounds = true
    }

    private func setupMonitors() {
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self, self.panel.isVisible, !self.isPinned else { return }
            let clickLoc = NSEvent.mouseLocation
            if !self.panel.frame.contains(clickLoc) {
                self.hide()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.panel.isVisible else { return event }
            if event.keyCode == 53 { // Escape
                self.hide()
                return nil
            }
            // ⌘ + Enter -> Trigger writing polish / re-translate immediately
            if event.modifierFlags.contains(.command), (event.keyCode == 36 || event.keyCode == 76) {
                self.triggerCurrentModeAction()
                return nil
            }
            return event
        }
    }

    func showNearCursor(
        sourceText: String?,
        focusInput: Bool = false,
        mode: FloatingPanelMode = .translate,
        canReplaceSelection: Bool = false
    ) {
        self.mode = mode
        self.canReplaceSelection = canReplaceSelection
        modeSegment.selectedSegment = mode.rawValue
        applyModeUI()

        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        let size = panel.frame.size
        var originX = mouseLoc.x - size.width * 0.25
        var originY = mouseLoc.y - size.height - 18

        if originY < visibleFrame.minY + 12 {
            originY = mouseLoc.y + 22
        }
        originX = max(visibleFrame.minX + 12, min(originX, visibleFrame.maxX - size.width - 12))
        originY = max(visibleFrame.minY + 12, min(originY, visibleFrame.maxY - size.height - 12))

        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
        panel.orderFrontRegardless()
        if focusInput {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(sourceTextView)
        }

        if let text = sourceText {
            sourceTextView.string = text
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                triggerCurrentModeAction()
            } else {
                clearOutput()
            }
        }
    }

    func showStatusMessage(_ message: String, sourceText: String = "") {
        if !panel.isVisible {
            showNearCursor(sourceText: nil, focusInput: false, mode: mode)
        }
        if !sourceText.isEmpty {
            sourceTextView.string = sourceText
        }
        setPlainTargetText(message, color: .secondaryLabelColor)
        setNotes([])
        statusSpinner.stopAnimation(nil)
    }

    func hide() {
        panel.orderOut(nil)
    }

    private func clearOutput() {
        setPlainTargetText("", color: .labelColor)
        lastResultText = ""
        lastWritingResult = nil
        detectedBadge.stringValue = ""
        setNotes([])
        statusSpinner.stopAnimation(nil)
    }

    private func applyModeUI() {
        let isWriting = (mode == .writing)
        langPopup.isHidden = isWriting
        stylePopup.isHidden = !isWriting
        diffCheck.isHidden = !isWriting
        runPolishButton.isHidden = !isWriting
        settingsButton.isHidden = !isWriting
        replaceButton.isHidden = !canReplaceSelection

        if isWriting {
            footerLabel.stringValue = "⌘↵ 执行润色 · ⌥⌘P 划词润色 · Esc 关闭"
        } else {
            footerLabel.stringValue = "⌥⌘T 划词 · ⌥⌘P 润色 · ⌥⌘S OCR · Esc 关闭"
            setNotes([])
        }
    }

    private func triggerCurrentModeAction() {
        let text = sourceTextView.string
        switch mode {
        case .translate:
            performTranslation(for: text)
        case .writing:
            performWritingPolish(for: text)
        }
    }

    func performTranslation(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearOutput()
            return
        }

        currentRequestID += 1
        let requestID = currentRequestID
        lastWritingResult = nil
        setNotes([])
        statusSpinner.startAnimation(nil)
        setPlainTargetText("Translating...", color: .secondaryLabelColor)

        TranslatorEngine.shared.translate(trimmed, target: targetLanguage) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.currentRequestID == requestID else { return }
                self.statusSpinner.stopAnimation(nil)
                switch result {
                case .success(let res):
                    self.lastResultText = res.translatedText
                    self.setPlainTargetText(res.translatedText, color: .labelColor)
                    let srcTag = TargetLanguage.label(forCode: res.sourceLang)
                    let dstTag = TargetLanguage.label(forCode: res.targetLang)
                    self.detectedBadge.stringValue = "\(srcTag) → \(dstTag)"
                case .failure(let error):
                    self.setPlainTargetText("Translation failed: \(error.localizedDescription)", color: .systemRed)
                    self.detectedBadge.stringValue = ""
                }
            }
        }
    }

    func performWritingPolish(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearOutput()
            return
        }

        currentRequestID += 1
        let requestID = currentRequestID
        statusSpinner.startAnimation(nil)
        setPlainTargetText("正在检查拼写与润色...", color: .secondaryLabelColor)
        setNotes([])

        WritingAssistantService.shared.process(trimmed, style: writingStyle) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.currentRequestID == requestID else { return }
                self.statusSpinner.stopAnimation(nil)
                switch result {
                case .success(let res):
                    self.lastWritingResult = res
                    self.lastResultText = res.correctedText
                    self.detectedBadge.stringValue = res.engineLabel
                    self.renderWritingResult(res)
                    self.setNotes(res.notes)
                case .failure(let error):
                    self.lastWritingResult = nil
                    self.setPlainTargetText("纠错/润色失败：\(error.localizedDescription)", color: .systemRed)
                    self.detectedBadge.stringValue = ""
                    self.setNotes(["请点击右上角 ⚙️ 检查 AI API 地址与 Key，或清除 Key 使用免费拼写纠错。"])
                }
            }
        }
    }

    private func renderWritingResult(_ res: WritingResult) {
        if diffCheck.state == .on && res.originalText != res.correctedText {
            let attr = WritingAssistantService.buildDiffAttributedString(
                original: res.originalText,
                corrected: res.correctedText,
                fontSize: 14.5
            )
            targetTextView.textStorage?.setAttributedString(attr)
        } else {
            setPlainTargetText(res.correctedText, color: .labelColor)
        }
    }

    private func setPlainTargetText(_ text: String, color: NSColor) {
        let attr = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 14.5, weight: .regular),
                .foregroundColor: color
            ]
        )
        targetTextView.textStorage?.setAttributedString(attr)
    }

    private func setNotes(_ notes: [String]) {
        guard mode == .writing, !notes.isEmpty else {
            notesScroll.isHidden = true
            notesHeightConstraint?.constant = 0
            notesTextView.string = ""
            return
        }
        let body = notes.map { "• \($0)" }.joined(separator: "\n")
        notesTextView.string = body
        notesScroll.isHidden = false
        let lines = min(max(notes.count, 1), 4)
        notesHeightConstraint?.constant = CGFloat(18 + lines * 16)
    }

    func textDidChange(_ notification: Notification) {
        debounceWorkItem?.cancel()
        let text = sourceTextView.string
        switch mode {
        case .translate:
            let item = DispatchWorkItem { [weak self] in
                self?.performTranslation(for: text)
            }
            debounceWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: item)
        case .writing:
            // In writing mode, avoid firing paid LLM calls on every keystroke;
            // auto-run after a longer pause only when using free local/LT proofread.
            if !AIConfig.load().isConfigured {
                let item = DispatchWorkItem { [weak self] in
                    self?.performWritingPolish(for: text)
                }
                debounceWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: item)
            }
        }
    }

    private func updatePinAppearance() {
        let symbol = isPinned ? "pin.fill" : "pin"
        pinButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Pin")
        pinButton.contentTintColor = isPinned ? .controlAccentColor : .secondaryLabelColor
    }

    private func syncLangPopup() {
        if let idx = TargetLanguage.allCases.firstIndex(of: targetLanguage) {
            langPopup.selectItem(at: idx)
        }
    }

    private func syncStylePopup() {
        if let idx = WritingStyle.allCases.firstIndex(of: writingStyle) {
            stylePopup.selectItem(at: idx)
        }
    }

    @objc private func didChangeMode(_ sender: NSSegmentedControl) {
        guard let newMode = FloatingPanelMode(rawValue: sender.selectedSegment) else { return }
        mode = newMode
        applyModeUI()
        let text = sourceTextView.string
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerCurrentModeAction()
        } else {
            clearOutput()
        }
    }

    @objc private func didSelectLanguage(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let lang = TargetLanguage(rawValue: raw) else { return }
        targetLanguage = lang
        onTargetLanguageChanged?(lang)
        let text = sourceTextView.string
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            performTranslation(for: text)
        }
    }

    @objc private func didSelectStyle(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let style = WritingStyle(rawValue: raw) else { return }
        writingStyle = style
        onWritingStyleChanged?(style)
        let text = sourceTextView.string
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            performWritingPolish(for: text)
        }
    }

    @objc private func didToggleDiff() {
        if let res = lastWritingResult {
            renderWritingResult(res)
        }
    }

    @objc private func didTapRunPolish() {
        performWritingPolish(for: sourceTextView.string)
    }

    @objc private func didTapSettings() {
        AISettingsWindowController.shared.onConfigSaved = { [weak self] in
            guard let self = self, self.mode == .writing else { return }
            let text = self.sourceTextView.string
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.performWritingPolish(for: text)
            }
        }
        AISettingsWindowController.shared.showWindow()
    }

    @objc private func didTapPin() {
        isPinned.toggle()
    }

    @objc private func didTapClose() {
        hide()
    }

    @objc private func didTapOCR() {
        hide()
        onRequestOCR?()
    }

    @objc private func didTapReplace() {
        let textToReplace = lastResultText.isEmpty ? targetTextView.string : lastResultText
        guard !textToReplace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        hide()
        onRequestReplaceText?(textToReplace)
    }

    @objc private func didTapCopy() {
        let textToCopy = lastResultText.isEmpty ? targetTextView.string : lastResultText
        guard !textToCopy.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textToCopy, forType: .string)
        copyButton.title = "Copied ✓"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.copyButton.title = "Copy"
        }
    }
}
