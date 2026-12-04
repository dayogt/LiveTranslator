import Cocoa

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class FloatingTranslatorController: NSObject, NSTextViewDelegate {
    let panel: KeyablePanel
    private let titleLabel = NSTextField(labelWithString: "LiveTranslator")
    private let langPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let detectedBadge = NSTextField(labelWithString: "")
    private let statusSpinner = NSProgressIndicator()
    private let pinButton = NSButton()
    private let ocrButton = NSButton()
    private let copyButton = NSButton()
    private let closeButton = NSButton()

    private let sourceScroll = NSScrollView()
    private let sourceTextView = NSTextView()
    private let targetScroll = NSScrollView()
    private let targetTextView = NSTextView()
    private let footerLabel = NSTextField(labelWithString: "⌥⌘T Selection · ⌥⌘S OCR · ⌥⌘I Input · Esc Close")

    var isPinned: Bool = false {
        didSet { updatePinAppearance() }
    }

    var targetLanguage: TargetLanguage = .auto {
        didSet { syncLangPopup() }
    }

    var onRequestOCR: (() -> Void)?
    var onTargetLanguageChanged: ((TargetLanguage) -> Void)?

    private var debounceWorkItem: DispatchWorkItem?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var currentRequestID: Int = 0
    private var lastTranslatedText: String = ""

    override init() {
        let contentRect = NSRect(x: 0, y: 0, width: 470, height: 330)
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
        panel.minSize = NSSize(width: 360, height: 250)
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

        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .labelColor

        // Target language dropdown right in the HUD
        langPopup.controlSize = .small
        langPopup.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        langPopup.target = self
        langPopup.action = #selector(didSelectLanguage(_:))
        for lang in TargetLanguage.allCases {
            langPopup.addItem(withTitle: lang.displayName)
            langPopup.lastItem?.representedObject = lang.rawValue
        }

        detectedBadge.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        detectedBadge.textColor = .secondaryLabelColor

        statusSpinner.style = .spinning
        statusSpinner.controlSize = .small
        statusSpinner.isDisplayedWhenStopped = false

        configureIconButton(ocrButton, symbol: "viewfinder", tooltip: "Screen OCR (⌥⌘S)", action: #selector(didTapOCR))
        configureIconButton(pinButton, symbol: "pin", tooltip: "Pin Window", action: #selector(didTapPin))
        configureIconButton(closeButton, symbol: "xmark", tooltip: "Close (Esc)", action: #selector(didTapClose))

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

        configureTextView(targetTextView, editable: false, fontSize: 15, color: .labelColor)
        configureScrollView(targetScroll, documentView: targetTextView)

        footerLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footerLabel.textColor = .tertiaryLabelColor

        let headerStack = NSStackView(views: [titleLabel, langPopup, statusSpinner, NSView(), ocrButton, pinButton, closeButton])
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = 6

        let footerStack = NSStackView(views: [footerLabel, NSView(), detectedBadge, copyButton])
        footerStack.orientation = .horizontal
        footerStack.alignment = .centerY
        footerStack.spacing = 8

        let mainStack = NSStackView(views: [headerStack, sourceScroll, divider, targetScroll, footerStack])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 8
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        fx.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: fx.topAnchor, constant: 12),
            mainStack.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 14),
            mainStack.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -14),
            mainStack.bottomAnchor.constraint(equalTo: fx.bottomAnchor, constant: -10),

            headerStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            sourceScroll.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            targetScroll.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            footerStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),

            sourceScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
            targetScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 112),
            sourceScroll.heightAnchor.constraint(equalTo: targetScroll.heightAnchor, multiplier: 0.65)
        ])

        updatePinAppearance()
        syncLangPopup()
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
            return event
        }
    }

    func showNearCursor(sourceText: String?, focusInput: Bool = false) {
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
                performTranslation(for: text)
            } else {
                targetTextView.string = ""
                lastTranslatedText = ""
                detectedBadge.stringValue = ""
            }
        }
    }

    func showStatusMessage(_ message: String, sourceText: String = "") {
        if !panel.isVisible {
            showNearCursor(sourceText: nil, focusInput: false)
        }
        if !sourceText.isEmpty {
            sourceTextView.string = sourceText
        }
        targetTextView.string = message
        statusSpinner.stopAnimation(nil)
    }

    func hide() {
        panel.orderOut(nil)
    }

    func performTranslation(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            targetTextView.string = ""
            lastTranslatedText = ""
            detectedBadge.stringValue = ""
            statusSpinner.stopAnimation(nil)
            return
        }

        currentRequestID += 1
        let requestID = currentRequestID
        statusSpinner.startAnimation(nil)
        targetTextView.string = "Translating..."

        TranslatorEngine.shared.translate(trimmed, target: targetLanguage) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.currentRequestID == requestID else { return }
                self.statusSpinner.stopAnimation(nil)
                switch result {
                case .success(let res):
                    self.lastTranslatedText = res.translatedText
                    self.targetTextView.string = res.translatedText
                    let srcTag = TargetLanguage.label(forCode: res.sourceLang)
                    let dstTag = TargetLanguage.label(forCode: res.targetLang)
                    self.detectedBadge.stringValue = "\(srcTag) → \(dstTag)"
                case .failure(let error):
                    self.targetTextView.string = "Translation failed: \(error.localizedDescription)"
                    self.detectedBadge.stringValue = ""
                }
            }
        }
    }

    func textDidChange(_ notification: Notification) {
        debounceWorkItem?.cancel()
        let text = sourceTextView.string
        let item = DispatchWorkItem { [weak self] in
            self?.performTranslation(for: text)
        }
        debounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: item)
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

    @objc private func didTapCopy() {
        let textToCopy = lastTranslatedText.isEmpty ? targetTextView.string : lastTranslatedText
        guard !textToCopy.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textToCopy, forType: .string)
        copyButton.title = "Copied ✓"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.copyButton.title = "Copy"
        }
    }
}
