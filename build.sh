#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$SCRIPT_DIR/build"
APP_BUNDLE="$BUILD_DIR/LiveTranslator.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

mkdir -p /tmp/swift-module-cache
export CLANG_MODULE_CACHE_PATH=/tmp/swift-module-cache
export TMPDIR=/tmp

echo "Generating AppIcon.icns..."
swift -module-cache-path /tmp/swift-module-cache "$SCRIPT_DIR/make_icon.swift" "$RESOURCES_DIR/AppIcon.icns"

SOURCES=(
  "$SCRIPT_DIR/Sources/TranslatorEngine.swift"
  "$SCRIPT_DIR/Sources/WritingAssistantService.swift"
  "$SCRIPT_DIR/Sources/AISettingsWindow.swift"
  "$SCRIPT_DIR/Sources/OCRService.swift"
  "$SCRIPT_DIR/Sources/HotKeyManager.swift"
  "$SCRIPT_DIR/Sources/FloatingPanel.swift"
  "$SCRIPT_DIR/Sources/RegionSelector.swift"
  "$SCRIPT_DIR/Sources/LiveMeetingCaptionService.swift"
  "$SCRIPT_DIR/Sources/SubtitlePanel.swift"
  "$SCRIPT_DIR/Sources/AppDelegate.swift"
  "$SCRIPT_DIR/Sources/main.swift"
)

FRAMEWORKS=(
  -framework Cocoa
  -framework Carbon
  -framework Vision
  -framework ServiceManagement
  -framework ScreenCaptureKit
  -framework Speech
  -framework AVFoundation
  -framework CoreMedia
)

echo "Compiling LiveTranslator (Intel x86_64)..."
swiftc -swift-version 5 -O -target x86_64-apple-macosx15.0 \
  -module-cache-path /tmp/swift-module-cache \
  "${FRAMEWORKS[@]}" "${SOURCES[@]}" \
  -o "$BUILD_DIR/LiveTranslator-x86_64"

echo "Compiling LiveTranslator (Apple Silicon arm64)..."
swiftc -swift-version 5 -O -target arm64-apple-macosx15.0 \
  -module-cache-path /tmp/swift-module-cache \
  "${FRAMEWORKS[@]}" "${SOURCES[@]}" \
  -o "$BUILD_DIR/LiveTranslator-arm64"

echo "Creating Universal Binary (Intel + M-series)..."
lipo -create \
  "$BUILD_DIR/LiveTranslator-x86_64" \
  "$BUILD_DIR/LiveTranslator-arm64" \
  -output "$MACOS_DIR/LiveTranslator"

rm -f "$BUILD_DIR/LiveTranslator-x86_64" "$BUILD_DIR/LiveTranslator-arm64"

cat > "$CONTENTS/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>LiveTranslator</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.LiveTranslator</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>LiveTranslator</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.6.0</string>
    <key>CFBundleVersion</key>
    <string>8</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>LiveTranslator needs Screen &amp; System Audio Recording access for screen OCR and live video conference audio/video recording.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>LiveTranslator needs Speech Recognition access to transcribe video conference audio into live bilingual subtitles.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>LiveTranslator needs Microphone access when translating or recording your own voice in real time.</string>
</dict>
</plist>
EOF

echo "Code-signing Universal LiveTranslator.app (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Built Universal Binary successfully: $APP_BUNDLE"
file "$MACOS_DIR/LiveTranslator"
du -sh "$APP_BUNDLE"
