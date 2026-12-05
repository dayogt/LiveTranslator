# LiveTranslator for Windows — 开发规划与架构设计

> 目标：与 macOS 版保持同一极简定位——**轻量原生、零 Electron 膨胀、免装虚拟声卡（无需 VB-Cable）、开箱即用 + BYOK AI 润色**，通过 GitHub Actions `windows-latest` 自动构建发布 `.exe` 安装包。

---

## 1. 技术栈选型（为什么选 C# / .NET 8 WPF）

| 维度 | 选型方案 | 核心理由 |
| :--- | :--- | :--- |
| **桌面框架** | **C# / .NET 8 WPF**（Windows 10/11 原生） | 启动快、内存低（~25–40 MB）、无需打包 150 MB Chromium，支持单文件发布与原生系统托盘/透明毛玻璃悬浮窗 |
| **系统音频内录** | **NAudio (`WasapiLoopbackCapture`)** | Windows 原生 WASAPI 回环内录，**100% 免装 VB-Cable 虚拟声卡**，直接捕获任意网页/会议/视频播放声音 |
| **麦克风录音** | **NAudio (`WasapiCapture`)** | 原生捕获麦克风，可与 WASAPI Loopback 同步混音导出 `.wav` / `.m4a` |
| **全局快捷键** | Win32 `RegisterHotKey` (`user32.dll`) | 系统级全局热键，与 macOS 键位一一映射 |
| **划词抓取/替换** | Win32 `SendInput` (`Ctrl+C` / `Ctrl+V`) + 剪贴板快照恢复 | 跨微信、浏览器、Outlook、Word、PDF 阅读器通用，不破坏原有剪贴板内容 |
| **翻译引擎** | `HttpClient` → Google Translate 主引擎 + MyMemory 自动兜底 | 与 macOS 版一致的 16 语种 + 智能中英互译/他语转中文 |
| **写作纠错与润色** | LanguageTool 免费公共 API + BYOK OpenAI 兼容接口（DeepSeek / Gemini / OpenAI / Ollama）+ 词级 Diff 高亮 | 开箱免费纠错，填 Key 解锁 5 种风格深度润色 |
| **屏幕 OCR** | `Windows.Media.Ocr.OcrEngine`（WinRT 原生离线 OCR） | 零第三方模型包，原生支持中/英/日/韩/俄/法/德/西等语言 |
| **实时语音转写 (ASR)** | 双轨接口：`whisper.cpp` / `sherpa-onnx` 本地离线模型 **或** BYOK Whisper/Deepgram API | Windows 原生 `System.Speech` 精度较差，采用可插拔 ASR 引擎保证高准确率 |
| **屏幕/框选录屏** | `Windows.Graphics.Capture` + MediaFoundation（Phase 3） | 原生支持多显示器、单窗口后台捕获与 `WDA_EXCLUDEFROMCAPTURE`（控制条不被录进画面） |
| **CI 自动打包** | GitHub Actions (`windows-latest`) | 在 macOS 上开发代码，Push 后云端自动编译 `win-x64` 单文件 `.exe` 并附带到 Release |

---

## 2. 快捷键映射（对齐 macOS 版）

| 功能 | macOS 快捷键 | Windows 快捷键 |
| :--- | :--- | :--- |
| 全局划词翻译 | `⌥⌘T` | `Ctrl+Alt+T` |
| 写作拼写纠正与 AI 润色 | `⌥⌘P` | `Ctrl+Alt+P` |
| 截图 OCR 翻译 | `⌥⌘S` | `Ctrl+Alt+S` |
| 实时输入翻译窗 | `⌥⌘I` | `Ctrl+Alt+I` |
| 会议实时字幕 / 录音录像 | `⌥⌘L` | `Ctrl+Alt+L` |
| 悬浮窗内执行润色 | `⌘↵` | `Ctrl+Enter` |
| 关闭悬浮窗 | `Esc` | `Esc` |

---

## 3. 分阶段开发路线图

### Phase 1（今晚先写完首版 `v0.1` 工程 + CI）
- [x] 建立 `windows/` 独立 `.NET 8 WPF` 工程与 `GitHub Actions` 自动编译工作流
- [x] **系统托盘驻留 + 全局热键管理器**（`Ctrl+Alt+T`、`Ctrl+Alt+P`、`Ctrl+Alt+I`、`Ctrl+Alt+L`）
- [x] **16 语种翻译引擎**（`TranslatorEngine.cs`：Google Translate + MyMemory 兜底）
- [x] **写作拼写纠正与 AI 润色引擎**（`WritingAssistantService.cs`：LanguageTool 免费纠错 + BYOK DeepSeek/Gemini/OpenAI/Ollama + 词级 LCS Diff）
- [x] **双模式悬浮窗**（`FloatingHudWindow.xaml`：`翻译` | `纠错润色`、红删绿增 Diff 视图、修改说明、一键复制、一键替换原文）
- [x] **BYOK AI 设置窗口**（`AiSettingsWindow.xaml`：服务商预设 + 测试连接 + 本地 JSON 配置保存）
- [x] **WASAPI 免虚拟声卡系统内录 + 仅录音导出 `.wav`**（`AudioCaptureService.cs`：基于 `NAudio`，支持仅系统声音 / 仅麦克风 / 双向录制 + 实时音量条）

### Phase 2（明天继续：实机联调 + 字幕与 OCR）
- [ ] 在 Windows 机器下载 CI 编译产物实机验证热键、划词、WASAPI 内录与录音播放
- [ ] 接入实时语音转写（优先 `sherpa-onnx` 或 OpenAI/Groq Whisper 实时切片）驱动会议双语悬浮字幕条 + `.srt`/`.md` 导出
- [ ] 接入 `Windows.Media.Ocr.OcrEngine` 截图区域 OCR 翻译（`Ctrl+Alt+S`）

### Phase 3（视频录制与商业化打包）
- [ ] 接入 `Windows.Graphics.Capture` + `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)`（实现控制条永久悬浮且不被录屏）
- [ ] 支持全屏 / 多屏框选 / 单窗口后台录制 `.mp4`
- [ ] 制作 Inno Setup / MSIX 安装包与开机自启
