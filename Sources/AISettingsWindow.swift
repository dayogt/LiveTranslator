import Cocoa

final class AISettingsWindowController: NSObject {
    static let shared = AISettingsWindowController()

    private var window: NSWindow?
    private let providerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let baseURLField = NSTextField()
    private let modelField = NSTextField()
    private let apiKeyField = NSSecureTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let testButton = NSButton(title: "测试连接", target: nil, action: nil)
    private let clearButton = NSButton(title: "清除 Key (仅用免费纠错)", target: nil, action: nil)
    private let saveButton = NSButton(title: "保存", target: nil, action: nil)

    var onConfigSaved: (() -> Void)?

    func showWindow() {
        if window == nil {
            buildWindow()
        }
        loadCurrentConfig()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    private func buildWindow() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "AI 写作润色设置 (BYOK)"
        win.isReleasedWhenClosed = false
        win.level = .floating
        self.window = win

        guard let content = win.contentView else { return }

        let intro = NSTextField(wrappingLabelWithString: "不配置 API Key 时，默认使用免费的 LanguageTool + macOS 离线拼写纠错。配置任意 OpenAI 兼容接口（或本地 Ollama）后，即可解锁商务邮件、地道自然、精简干练等 AI 深度润色。")
        intro.font = NSFont.systemFont(ofSize: 11.5)
        intro.textColor = .secondaryLabelColor

        providerPopup.target = self
        providerPopup.action = #selector(didSelectProvider(_:))
        for preset in AIProviderPreset.allCases {
            providerPopup.addItem(withTitle: preset.displayName)
            providerPopup.lastItem?.representedObject = preset.rawValue
        }

        baseURLField.placeholderString = "https://api.deepseek.com/v1/chat/completions"
        modelField.placeholderString = "deepseek-chat"
        apiKeyField.placeholderString = "sk-... (本地 Ollama 可留空)"

        statusLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLabel.textColor = .secondaryLabelColor

        testButton.bezelStyle = .rounded
        testButton.target = self
        testButton.action = #selector(didTapTest)

        clearButton.bezelStyle = .rounded
        clearButton.target = self
        clearButton.action = #selector(didTapClear)

        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(didTapSave)

        let grid = NSGridView(views: [
            [makeFormLabel("服务商预设:"), providerPopup],
            [makeFormLabel("API 地址:"), baseURLField],
            [makeFormLabel("模型名称:"), modelField],
            [makeFormLabel("API Key:"), apiKeyField]
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill
        grid.translatesAutoresizingMaskIntoConstraints = false

        let buttonRow = NSStackView(views: [clearButton, NSView(), testButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        let mainStack = NSStackView(views: [intro, grid, statusLabel, buttonRow])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 12
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(mainStack)
        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            mainStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            mainStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            mainStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            intro.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            grid.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            buttonRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])
    }

    private func makeFormLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        label.alignment = .right
        return label
    }

    private func loadCurrentConfig() {
        let cfg = AIConfig.load()
        if let idx = AIProviderPreset.allCases.firstIndex(of: cfg.provider) {
            providerPopup.selectItem(at: idx)
        }
        baseURLField.stringValue = cfg.baseURL
        modelField.stringValue = cfg.model
        apiKeyField.stringValue = cfg.apiKey
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = cfg.isConfigured
            ? "当前状态：已启用 AI 深度润色（\(cfg.model)）"
            : "当前状态：免费拼写与语法纠错模式（未配置 API Key）"
    }

    private func currentFormConfig() -> AIConfig {
        let raw = providerPopup.selectedItem?.representedObject as? String ?? AIProviderPreset.deepseek.rawValue
        let provider = AIProviderPreset(rawValue: raw) ?? .deepseek
        return AIConfig(
            provider: provider,
            baseURL: baseURLField.stringValue,
            model: modelField.stringValue,
            apiKey: apiKeyField.stringValue
        )
    }

    @objc private func didSelectProvider(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let preset = AIProviderPreset(rawValue: raw) else { return }
        baseURLField.stringValue = preset.defaultBaseURL
        modelField.stringValue = preset.defaultModel
        if preset == .ollama {
            apiKeyField.placeholderString = "本地 Ollama 无需填写 API Key"
        } else {
            apiKeyField.placeholderString = "sk-..."
        }
    }

    @objc private func didTapTest() {
        let cfg = currentFormConfig()
        guard cfg.isConfigured else {
            statusLabel.textColor = .systemOrange
            statusLabel.stringValue = "请先填写完整的 API 地址、模型名称和 API Key（本地 Ollama 可不填 Key）。"
            return
        }
        testButton.isEnabled = false
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "正在测试连接..."

        WritingAssistantService.shared.testConnection(config: cfg) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.testButton.isEnabled = true
                switch result {
                case .success(let msg):
                    self.statusLabel.textColor = .systemGreen
                    self.statusLabel.stringValue = msg
                case .failure(let err):
                    self.statusLabel.textColor = .systemRed
                    self.statusLabel.stringValue = "连接失败：\(err.localizedDescription)"
                }
            }
        }
    }

    @objc private func didTapClear() {
        apiKeyField.stringValue = ""
        let cfg = currentFormConfig()
        cfg.save()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "已清除 API Key，当前切回免费拼写与语法纠错模式。"
        onConfigSaved?()
    }

    @objc private func didTapSave() {
        let cfg = currentFormConfig()
        cfg.save()
        onConfigSaved?()
        window?.orderOut(nil)
    }
}
