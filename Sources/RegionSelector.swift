import Cocoa

/// Borderless window that can become key and is NEVER clamped back to the main screen on multi-monitor setups.
private final class UnconstrainedOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Full-screen translucent overlay for dragging a custom recording rectangle (in Cocoa screen coordinates).
final class RegionSelectorOverlay: NSObject {
    private var windows: [NSWindow] = []
    private var completion: ((CGRect?, NSScreen?) -> Void)?
    private var cursorPushed = false

    func selectRegion(completion: @escaping (CGRect?, NSScreen?) -> Void) {
        closeAll()
        self.completion = completion

        let cursorLoc = NSEvent.mouseLocation
        var keyWindowCandidate: NSWindow?

        for screen in NSScreen.screens {
            let win = UnconstrainedOverlayWindow(
                contentRect: NSRect(origin: .zero, size: screen.frame.size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            win.setFrame(screen.frame, display: true)
            win.level = .screenSaver
            win.isOpaque = false
            win.backgroundColor = .clear
            win.ignoresMouseEvents = false
            win.acceptsMouseMovedEvents = true
            win.sharingType = .none
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let view = RegionSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onComplete = { [weak self] localRect in
                guard let self = self else { return }
                if let rect = localRect, rect.width >= 60, rect.height >= 60 {
                    // Convert view-local rect to global Cocoa screen coordinates
                    let globalRect = CGRect(
                        x: screen.frame.origin.x + rect.origin.x,
                        y: screen.frame.origin.y + rect.origin.y,
                        width: rect.width,
                        height: rect.height
                    )
                    let cb = self.completion
                    self.closeAll()
                    cb?(globalRect, screen)
                } else {
                    let cb = self.completion
                    self.closeAll()
                    cb?(nil, nil)
                }
            }
            view.onCancel = { [weak self] in
                let cb = self?.completion
                self?.closeAll()
                cb?(nil, nil)
            }

            win.contentView = view
            win.orderFrontRegardless()
            if NSMouseInRect(cursorLoc, screen.frame, false) {
                keyWindowCandidate = win
            }
            windows.append(win)
        }
        NSApp.activate(ignoringOtherApps: true)
        (keyWindowCandidate ?? windows.first)?.makeKeyAndOrderFront(nil)
        if !cursorPushed {
            NSCursor.crosshair.push()
            cursorPushed = true
        }
    }

    private func closeAll() {
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        for w in windows {
            w.orderOut(nil)
        }
        windows.removeAll()
        completion = nil
    }
}

private final class RegionSelectionView: NSView {
    var onComplete: ((CGRect?) -> Void)?
    var onCancel: (() -> Void)?

    private var startPoint: NSPoint?
    private var currentPoint: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onCancel?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        startPoint = convert(event.locationInWindow, from: nil)
        currentPoint = startPoint
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)
        let rect = selectionRect()
        onComplete?(rect)
    }

    private func selectionRect() -> CGRect? {
        guard let s = startPoint, let c = currentPoint else { return nil }
        return CGRect(
            x: min(s.x, c.x),
            y: min(s.y, c.y),
            width: abs(c.x - s.x),
            height: abs(c.y - s.y)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()

        // Center hint before dragging
        if startPoint == nil {
            let hint = "拖拽鼠标框选录制区域（按 Esc 取消）" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let size = hint.size(withAttributes: attrs)
            let pillRect = NSRect(
                x: bounds.midX - size.width / 2 - 20,
                y: bounds.midY - size.height / 2 - 12,
                width: size.width + 40,
                height: size.height + 24
            )
            NSColor.black.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 12, yRadius: 12).fill()
            hint.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attrs)
            return
        }

        guard let rect = selectionRect() else { return }

        // Clear cutout inside selection
        NSColor.clear.setFill()
        rect.fill(using: .copy)

        // Bright border
        let border = NSBezierPath(rect: rect)
        border.lineWidth = 2.0
        NSColor.systemRed.setStroke()
        border.stroke()

        // Dimension badge
        let dimText = "\(Int(rect.width)) × \(Int(rect.height))" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let tSize = dimText.size(withAttributes: attrs)
        let badgeRect = NSRect(
            x: rect.minX,
            y: min(bounds.maxY - tSize.height - 12, rect.maxY + 6),
            width: tSize.width + 16,
            height: tSize.height + 8
        )
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6).fill()
        dimText.draw(at: NSPoint(x: badgeRect.minX + 8, y: badgeRect.minY + 4), withAttributes: attrs)
    }
}

/// Click-through dashed red border shown outside the recording region during capture (excluded from MP4).
final class RecordingBorderWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    init(regionRect: CGRect) {
        let padded = regionRect.insetBy(dx: -3, dy: -3)
        super.init(
            contentRect: padded,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.setFrame(padded, display: true)
        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.ignoresMouseEvents = true
        self.hasShadow = false
        self.sharingType = .none
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = BorderDrawView(frame: NSRect(origin: .zero, size: padded.size))
        self.contentView = view
    }
}

private final class BorderDrawView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        path.lineWidth = 2.0
        let pattern: [CGFloat] = [6, 4]
        path.setLineDash(pattern, count: 2, phase: 0)
        NSColor.systemRed.withAlphaComponent(0.85).setStroke()
        path.stroke()
    }
}
