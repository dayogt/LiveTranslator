# LiveTranslator for macOS

A lightweight (~2 MB), 100% native Swift **Universal Binary (Intel `x86_64` + Apple Silicon `arm64`)** macOS menu-bar translator and video-meeting recorder — built with zero third-party runtimes and zero virtual audio drivers.

一款极简轻量（仅约 2 MB）、**100% 原生 Swift** 编写的 macOS 全局实时翻译与视频会议双语字幕/录制工具（**Intel 与 M1/M2/M3/M4 芯片原生通用**，免装 BlackHole 虚拟声卡）。

---

## Features / 核心功能

- **Global Selection Translation (`⌥⌘T`) / 全局划词翻译**
  - Grab selected text in any macOS app and show an instant frosted-glass floating translation near the cursor.
- **Writing Proofread & AI Polish (`⌥⌘P`) / 写作拼写纠正与 AI 润色**
  - Select text in any app and press `⌥⌘P` (or switch to `纠错润色` in the floating HUD) for instant spelling & grammar correction with **word-level diff highlighting** (red strikethrough / green additions), change notes, and **one-click Replace Selection (`替换原文`)**.
  - **Free Out-of-the-Box**: Powered by LanguageTool public API with offline macOS `NSSpellChecker` fallback (zero API key required).
  - **BYOK AI Deep Polish**: Configure **DeepSeek, Google Gemini, OpenAI, Local Ollama (free offline)**, or any OpenAI-compatible endpoint in Settings (`⚙️`) to unlock 5 writing styles: *Proofread*, *Business Email*, *Natural & Native*, *Concise*, and *Formal*.
- **Multi-Language Screen OCR (`⌥⌘S`) / 截图 OCR 翻译**
  - Native interactive crosshair capture + Apple Vision OCR (`zh-Hans`, `zh-Hant`, `en-US`, `ja-JP`, `ko-KR`, `ru-RU`, `fr-FR`, `es-ES`, `pt-BR`, `de-DE`, etc.).
- **Live Input Translator (`⌥⌘I`) / 实时输入翻译窗**
  - Type or paste text with live debounced translation and one-click copy.
- **Video Conference & Video Playback Live Subtitles (`⌥⌘L`) / 视频会议与视频播放实时字幕**
  - **100% Native System Audio + Microphone Capture** via `ScreenCaptureKit` (`SCStream` + `captureMicrophone`) + `AVAudioConverter` 16kHz Mono resampling — works natively on both Intel and Apple Silicon Macs with **no BlackHole required**.
  - **Spoken Languages**: English, Korean (한국어), Japanese (日本語), Russian (Русский), French (Français), Spanish (Español), Portuguese (Português), Chinese (中文), German (Deutsch).
  - **16 Target Languages**: Auto (CN ↔ EN / Others → CN), Simplified/Traditional Chinese, English, Japanese, Korean, Spanish, French, German, Russian, Portuguese, Italian, Vietnamese, Thai, Arabic, Dutch.
  - **3 Recording Scopes**:
    1. **Full Screen** (全屏录制)
    2. **Custom Region** (框选区域录制，自动将字幕条居中置于选区底部)
    3. **Single Window Background Recording** (单窗口后台录制，`SCContentFilter(desktopIndependentWindow:)`)
  - **Subtitle Display Modes**: Bilingual (`双语`), Target Only (`仅译文`), Original Only (`仅原文`), plus **Clean Subtitle-Only Hover Mode (`仅显示字幕`)** that auto-hides the toolbar while running.
  - **Native H.264 MP4 + AAC M4A Audio-Only + Bilingual `.srt` & `.md` Export**: Uses `SCRecordingOutput` / `AVAssetWriter` to record `.mp4` or `.m4a` and prompts **Save All / Save Bilingual Text Only / Discard** on stop, exporting to `~/Documents/LiveTranslator/`.

---

## Global Hotkeys / 快捷键

| Hotkey | Function |
| :--- | :--- |
| **`⌥⌘L`** | Toggle Video Meeting / Video Live Subtitles & Recorder |
| **`⌥⌘T`** | Translate Selected Text (any app) |
| **`⌥⌘P`** | Writing Proofread & AI Polish (any app) |
| **`⌥⌘S`** | Interactive Screen Area OCR & Translate |
| **`⌥⌘I`** | Open Live Input Translator Window |
| **`⌘↵`** | Run Writing Polish / Re-translate in Floating HUD |
| **`Esc`** | Close Floating Translation Popup |

---

## Requirements / 运行要求

- **macOS 15.0+** (Sequoia / Tahoe)
- **Intel (`x86_64`)** or **Apple Silicon (`arm64` M1/M2/M3/M4)**
- Xcode Command Line Tools (`swiftc`) to build from source

---

## Build & Install / 编译与安装

```bash
# 1. Build Universal Binary (x86_64 + arm64) + AppIcon.icns
bash build.sh

# 2. Install to /Applications
ditto build/LiveTranslator.app /Applications/LiveTranslator.app

# 3. Launch
open /Applications/LiveTranslator.app
```

---

## macOS Permissions / 首次授权说明

Grant **LiveTranslator** in **System Settings → Privacy & Security**:
1. **Screen & System Audio Recording** — for `⌥⌘S` screen OCR and `⌥⌘L` system audio / video recording
2. **Speech Recognition** — for live multi-language speech transcription
3. **Microphone** — when using `内录+麦克风` or `仅麦克风`
4. **Accessibility** — for `⌥⌘T` auto-copying selected text across apps

---

## Project Structure / 项目结构

```text
.
├── Sources/
│   ├── main.swift                      # App entry point
│   ├── AppDelegate.swift               # Menu bar status item, global hotkeys, Login Item
│   ├── TranslatorEngine.swift          # 16-language engine (Google Translate + MyMemory fallback)
│   ├── WritingAssistantService.swift   # Free LanguageTool + NSSpellChecker + BYOK OpenAI-compatible polish & diff
│   ├── AISettingsWindow.swift          # Native BYOK AI provider settings & connection tester
│   ├── OCRService.swift                # Interactive screencapture + Apple Vision multi-lang OCR
│   ├── HotKeyManager.swift             # Carbon RegisterEventHotKey global shortcut manager
│   ├── FloatingPanel.swift             # Frosted-glass HUD for selection / OCR / live input
│   ├── RegionSelector.swift            # Fullscreen drag-to-select region overlay + border indicator
│   ├── LiveMeetingCaptionService.swift # ScreenCaptureKit dual audio + SCRecordingOutput + SRT/MD export
│   └── SubtitlePanel.swift             # Floating bilingual/monolingual subtitle bar + Save/Discard modal
├── make_icon.swift                     # Pure Swift 1024px HIG AppIcon.icns generator
├── build.sh                            # Universal Binary (x86_64 + arm64) build & ad-hoc sign script
├── LICENSE
└── README.md
```

---

## License

[MIT](LICENSE)
