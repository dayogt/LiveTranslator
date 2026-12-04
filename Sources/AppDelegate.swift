import Carbon
import Cocoa
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let hud = FloatingTranslatorController()
    private let subtitles = SubtitleOverlayController()

    private let langDefaultsKey = "LiveTranslator.TargetLanguage"
    private let styleDefaultsKey = "LiveTranslator.WritingStyle"
    private var targetLanguage: TargetLanguage = .auto
    private var writingStyle: WritingStyle = .proofread
    private var clipboardAutoWatch = false
    private var clipboardTimer: Timer?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var ignoreNextClipboardChange = false

    private var autoWatchItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var languageMenuItem: NSMenuItem!
    private var languageItems: [TargetLanguage: NSMenuItem] = [:]
    private var permissionItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        if let saved = UserDefaults.standard.string(forKey: langDefaultsKey),
           let lang = TargetLanguage(rawValue: saved) {
            targetLanguage = lang
        }
        if let savedStyle = UserDefaults.standard.string(forKey: styleDefaultsKey),
           let style = WritingStyle(rawValue: savedStyle) {
            writingStyle = style
        }
        hud.targetLanguage = targetLanguage
        hud.writingStyle = writingStyle

        setupMenuBar()
        setupHotKeys()

        hud.onRequestOCR = { [weak self] in
            self?.triggerScreenOCR()
        }
        hud.onTargetLanguageChanged = { [weak self] newLang in
            self?.setTargetLanguage(newLang)
        }
        hud.onWritingStyleChanged = { [weak self] newStyle in
            self?.writingStyle = newStyle
            UserDefaults.standard.set(newStyle.rawValue, forKey: self?.styleDefaultsKey ?? "LiveTranslator.WritingStyle")
        }
        hud.onRequestReplaceText = { [weak self] replacement in
            self?.replaceSelectedText(with: replacement)
        }

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let icon = NSImage(systemSymbolName: "translate", accessibilityDescription: "LiveTranslator")
                ?? NSImage(systemSymbolName: "character.book.closed.fill", accessibilityDescription: "LiveTranslator")
            icon?.isTemplate = true
            button.image = icon
            button.toolTip = "LiveTranslator (⌥⌘L 实时字幕 · ⌥⌘T 划词 · ⌥⌘P 纠错润色 · ⌥⌘S OCR · ⌥⌘I 输入)"
        }

        let menu = NSMenu()
        menu.delegate = self

        let header = NSMenuItem(title: "LiveTranslator · Multi-Language", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let selItem = NSMenuItem(title: "Translate Selected Text  (⌥⌘T)", action: #selector(triggerSelectionTranslate), keyEquivalent: "")
        selItem.target = self
        menu.addItem(selItem)

        let polishItem = NSMenuItem(title: "写作拼写纠正与润色  (⌥⌘P)", action: #selector(triggerWritingPolish), keyEquivalent: "")
        polishItem.target = self
        menu.addItem(polishItem)

        let aiSettingsItem = NSMenuItem(title: "AI 润色接口设置 (BYOK)...", action: #selector(openAISettings), keyEquivalent: "")
        aiSettingsItem.target = self
        menu.addItem(aiSettingsItem)

        let ocrItem = NSMenuItem(title: "Screen OCR & Translate  (⌥⌘S)", action: #selector(triggerScreenOCR), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)

        let inputItem = NSMenuItem(title: "Live Input Window  (⌥⌘I)", action: #selector(triggerQuickInput), keyEquivalent: "")
        inputItem.target = self
        menu.addItem(inputItem)

        let meetingItem = NSMenuItem(title: "视频会议录制与双语字幕  (⌥⌘L)", action: #selector(triggerMeetingSubtitles), keyEquivalent: "")
        meetingItem.target = self
        menu.addItem(meetingItem)

        let openDirItem = NSMenuItem(title: "打开录像与双语文本目录", action: #selector(openRecordingsFolder), keyEquivalent: "")
        openDirItem.target = self
        menu.addItem(openDirItem)

        menu.addItem(.separator())

        autoWatchItem = NSMenuItem(title: "Auto-Translate on Copy (⌘C)", action: #selector(toggleClipboardAutoWatch), keyEquivalent: "")
        autoWatchItem.target = self
        menu.addItem(autoWatchItem)

        // Submenu for Target Language (16 languages)
        languageMenuItem = NSMenuItem(title: "Target Language: \(targetLanguage.shortLabel)", action: nil, keyEquivalent: "")
        let langSubmenu = NSMenu()
        for lang in TargetLanguage.allCases {
            let item = NSMenuItem(title: lang.displayName, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lang.rawValue
            item.state = (lang == targetLanguage) ? .on : .off
            langSubmenu.addItem(item)
            languageItems[lang] = item
        }
        languageMenuItem.submenu = langSubmenu
        menu.addItem(languageMenuItem)

        menu.addItem(.separator())

        loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)

        permissionItem = NSMenuItem(title: "Permissions: Checking...", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        permissionItem.target = self
        menu.addItem(permissionItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit LiveTranslator", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func setupHotKeys() {
        let mods = UInt32(cmdKey | optionKey)
        HotKeyManager.shared.register(id: 1, keyCode: UInt32(kVK_ANSI_T), modifiers: mods) { [weak self] in
            self?.triggerSelectionTranslate()
        }
        HotKeyManager.shared.register(id: 2, keyCode: UInt32(kVK_ANSI_S), modifiers: mods) { [weak self] in
            self?.triggerScreenOCR()
        }
        HotKeyManager.shared.register(id: 3, keyCode: UInt32(kVK_ANSI_I), modifiers: mods) { [weak self] in
            self?.triggerQuickInput()
        }
        // ⌥⌘L -> Toggle Video Meeting Live Subtitles
        HotKeyManager.shared.register(id: 4, keyCode: UInt32(kVK_ANSI_L), modifiers: mods) { [weak self] in
            self?.triggerMeetingSubtitles()
        }
        // ⌥⌘P -> Writing Proofread & Polish
        HotKeyManager.shared.register(id: 5, keyCode: UInt32(kVK_ANSI_P), modifiers: mods) { [weak self] in
            self?.triggerWritingPolish()
        }
    }

    @objc func triggerWritingPolish() {
        grabSelectionAndShow(mode: .writing)
    }

    @objc private func openAISettings() {
        AISettingsWindowController.shared.showWindow()
    }

    @objc func triggerMeetingSubtitles() {
        subtitles.toggleWindow()
    }

    @objc private func openRecordingsFolder() {
        NSWorkspace.shared.open(LiveMeetingCaptionService.outputDirectory)
    }

    @objc func triggerSelectionTranslate() {
        grabSelectionAndShow(mode: .translate)
    }

    private func grabSelectionAndShow(mode: FloatingPanelMode) {
        let pb = NSPasteboard.general
        let previousText = pb.string(forType: .string)
        let previousCount = pb.changeCount

        if AXIsProcessTrusted() {
            ignoreNextClipboardChange = true
            simulateCmdC()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                guard let self = self else { return }
                let newCount = pb.changeCount
                let copiedText = pb.string(forType: .string)

                if newCount != previousCount, let text = copiedText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if let prev = previousText {
                        self.ignoreNextClipboardChange = true
                        pb.clearContents()
                        pb.setString(prev, forType: .string)
                        self.lastChangeCount = pb.changeCount
                    }
                    self.hud.targetLanguage = self.targetLanguage
                    self.hud.writingStyle = self.writingStyle
                    self.hud.showNearCursor(sourceText: text, focusInput: false, mode: mode, canReplaceSelection: true)
                } else if let fallback = previousText, !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.hud.targetLanguage = self.targetLanguage
                    self.hud.writingStyle = self.writingStyle
                    self.hud.showNearCursor(sourceText: fallback, focusInput: mode == .writing, mode: mode, canReplaceSelection: false)
                } else {
                    self.hud.targetLanguage = self.targetLanguage
                    self.hud.writingStyle = self.writingStyle
                    self.hud.showNearCursor(sourceText: "", focusInput: true, mode: mode, canReplaceSelection: false)
                    let hint = mode == .writing
                        ? "选中任意文字按 ⌥⌘P 自动纠错润色，或直接在上方输入后按 ⌘↵。"
                        : "Select text in any app and press ⌥⌘T, or type above."
                    self.hud.showStatusMessage(hint)
                }
            }
        } else {
            if let clip = previousText, !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                hud.targetLanguage = targetLanguage
                hud.writingStyle = writingStyle
                hud.showNearCursor(sourceText: clip, focusInput: mode == .writing, mode: mode, canReplaceSelection: false)
            } else {
                hud.targetLanguage = targetLanguage
                hud.writingStyle = writingStyle
                hud.showNearCursor(sourceText: "", focusInput: true, mode: mode, canReplaceSelection: false)
                hud.showStatusMessage("Enable Accessibility for LiveTranslator in System Settings to auto-grab selected text (or copy with ⌘C first).")
            }
        }
    }

    private func replaceSelectedText(with text: String) {
        let pb = NSPasteboard.general
        let previousText = pb.string(forType: .string)
        ignoreNextClipboardChange = true
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastChangeCount = pb.changeCount

        guard AXIsProcessTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.simulateCmdV()
            if let prev = previousText {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.ignoreNextClipboardChange = true
                    pb.clearContents()
                    pb.setString(prev, forType: .string)
                    self?.lastChangeCount = pb.changeCount
                }
            }
        }
    }

    private func simulateCmdV() {
        guard let src = CGEventSource(stateID: .combinedSessionState) else { return }
        let keyV = CGKeyCode(kVK_ANSI_V)
        let keyDown = CGEvent(keyboardEventSource: src, virtualKey: keyV, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: src, virtualKey: keyV, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    private func simulateCmdC() {
        guard let src = CGEventSource(stateID: .combinedSessionState) else { return }
        let keyC = CGKeyCode(kVK_ANSI_C)
        let keyDown = CGEvent(keyboardEventSource: src, virtualKey: keyC, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: src, virtualKey: keyC, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    @objc func triggerScreenOCR() {
        OCRService.shared.captureAndRecognize { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let text):
                self.hud.targetLanguage = self.targetLanguage
                self.hud.showNearCursor(sourceText: text, focusInput: false)
            case .failure(let error):
                if error.localizedDescription == "CANCELLED" { return }
                self.hud.targetLanguage = self.targetLanguage
                self.hud.showNearCursor(sourceText: "", focusInput: false)
                self.hud.showStatusMessage("OCR error: \(error.localizedDescription)")
            }
        }
    }

    @objc func triggerQuickInput() {
        hud.targetLanguage = targetLanguage
        hud.showNearCursor(sourceText: nil, focusInput: true)
    }

    @objc private func toggleClipboardAutoWatch() {
        clipboardAutoWatch.toggle()
        autoWatchItem.state = clipboardAutoWatch ? .on : .off
        if clipboardAutoWatch {
            lastChangeCount = NSPasteboard.general.changeCount
            clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
                self?.checkClipboard()
            }
        } else {
            clipboardTimer?.invalidate()
            clipboardTimer = nil
        }
    }

    private func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount
        if ignoreNextClipboardChange {
            ignoreNextClipboardChange = false
            return
        }
        guard let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              text.count <= 2000 else { return }
        hud.targetLanguage = targetLanguage
        hud.showNearCursor(sourceText: text, focusInput: false)
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let newLang = TargetLanguage(rawValue: raw) else { return }
        setTargetLanguage(newLang)
    }

    private func setTargetLanguage(_ newLang: TargetLanguage) {
        targetLanguage = newLang
        UserDefaults.standard.set(newLang.rawValue, forKey: langDefaultsKey)
        hud.targetLanguage = newLang
        languageMenuItem.title = "Target Language: \(newLang.shortLabel)"
        for (lang, item) in languageItems {
            item.state = (lang == newLang) ? .on : .off
        }
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("LiveTranslator: Launch at login toggle failed: %@", error.localizedDescription)
        }
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        let axOK = AXIsProcessTrusted()
        permissionItem.title = axOK
            ? "Accessibility: Granted ✓"
            : "Grant Accessibility Permission..."
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        autoWatchItem.state = clipboardAutoWatch ? .on : .off
        languageMenuItem.title = "Target Language: \(targetLanguage.shortLabel)"
    }
}
