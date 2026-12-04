import Cocoa

func drawIconIntoCurrentContext(size: CGFloat) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS HIG safe-area squircle (~82% of canvas, centered)
    let inset = size * 0.09
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = rect.width * 0.225
    let squircle = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

    // Soft drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.02),
        blur: size * 0.04,
        color: NSColor.black.withAlphaComponent(0.28).cgColor
    )
    NSColor.black.setFill()
    squircle.fill()
    ctx.restoreGState()

    // Gradient background (Deep Royal Indigo -> Vibrant Azure -> Sky Cyan)
    ctx.saveGState()
    squircle.addClip()
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        NSColor(calibratedRed: 0.09, green: 0.16, blue: 0.45, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.15, green: 0.39, blue: 0.92, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.06, green: 0.68, blue: 0.92, alpha: 1.0).cgColor
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.55, 1.0]
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY),
            options: []
        )
    }

    // Subtle top-left glass sheen
    let sheenRect = CGRect(x: rect.minX - rect.width * 0.1, y: rect.midY, width: rect.width * 1.2, height: rect.height * 0.65)
    let sheenPath = NSBezierPath(ovalIn: sheenRect)
    NSColor.white.withAlphaComponent(0.10).setFill()
    sheenPath.fill()
    ctx.restoreGState()

    // Crisp subtle inner rim
    ctx.saveGState()
    squircle.lineWidth = max(1.0, size * 0.008)
    NSColor.white.withAlphaComponent(0.24).setStroke()
    squircle.stroke()
    ctx.restoreGState()

    // Back-left translucent card ("A")
    let cardW = rect.width * 0.48
    let cardH = rect.height * 0.48
    let cardR = cardW * 0.22

    let backCard = CGRect(
        x: rect.minX + rect.width * 0.13,
        y: rect.minY + rect.height * 0.37,
        width: cardW,
        height: cardH
    )
    let backPath = NSBezierPath(roundedRect: backCard, xRadius: cardR, yRadius: cardR)
    NSColor.white.withAlphaComponent(0.24).setFill()
    backPath.fill()
    backPath.lineWidth = max(1.0, size * 0.01)
    NSColor.white.withAlphaComponent(0.42).setStroke()
    backPath.stroke()

    let aFont = NSFont.systemFont(ofSize: cardW * 0.58, weight: .bold)
    let aStr = "A" as NSString
    let aAttrs: [NSAttributedString.Key: Any] = [
        .font: aFont,
        .foregroundColor: NSColor.white
    ]
    let aSize = aStr.size(withAttributes: aAttrs)
    aStr.draw(
        at: NSPoint(x: backCard.midX - aSize.width / 2, y: backCard.midY - aSize.height / 2 - size * 0.005),
        withAttributes: aAttrs
    )

    // Front-right crisp white card ("译")
    let frontCard = CGRect(
        x: rect.minX + rect.width * 0.39,
        y: rect.minY + rect.height * 0.14,
        width: cardW,
        height: cardH
    )
    let frontPath = NSBezierPath(roundedRect: frontCard, xRadius: cardR, yRadius: cardR)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.018),
        blur: size * 0.035,
        color: NSColor(calibratedRed: 0.04, green: 0.10, blue: 0.30, alpha: 0.38).cgColor
    )
    NSColor.white.setFill()
    frontPath.fill()
    ctx.restoreGState()

    let zhFont = NSFont(name: "PingFangSC-Semibold", size: cardW * 0.54)
        ?? NSFont.systemFont(ofSize: cardW * 0.54, weight: .semibold)
    let zhStr = "译" as NSString
    let zhAttrs: [NSAttributedString.Key: Any] = [
        .font: zhFont,
        .foregroundColor: NSColor(calibratedRed: 0.12, green: 0.30, blue: 0.78, alpha: 1.0)
    ]
    let zhSize = zhStr.size(withAttributes: zhAttrs)
    zhStr.draw(
        at: NSPoint(x: frontCard.midX - zhSize.width / 2, y: frontCard.midY - zhSize.height / 2 + size * 0.006),
        withAttributes: zhAttrs
    )

    // Minimal 3-bar soundwave accent in bottom-left corner (represents live audio/subtitles)
    let waveBaseX = rect.minX + rect.width * 0.165
    let waveCenterY = rect.minY + rect.height * 0.23
    let barW = max(1.5, rect.width * 0.032)
    let barGap = rect.width * 0.055
    let barHeights: [CGFloat] = [rect.height * 0.08, rect.height * 0.145, rect.height * 0.095]
    NSColor.white.withAlphaComponent(0.90).setFill()
    for (i, h) in barHeights.enumerated() {
        let bx = waveBaseX + CGFloat(i) * barGap
        let barRect = CGRect(x: bx, y: waveCenterY - h / 2, width: barW, height: h)
        NSBezierPath(roundedRect: barRect, xRadius: barW / 2, yRadius: barW / 2).fill()
    }
}

func renderPNGData(pixelSize: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    drawIconIntoCurrentContext(size: CGFloat(pixelSize))
    NSGraphicsContext.restoreGraphicsState()

    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: make_icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]

// Standard Apple ICNS PNG chunks (16..1024 + @2x Retina)
let icnsChunks: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
    ("ic11", 32),
    ("ic12", 64),
    ("ic13", 256),
    ("ic14", 512)
]

var body = Data()
for (fourCC, px) in icnsChunks {
    guard let png = renderPNGData(pixelSize: px) else { continue }
    body.append(fourCC.data(using: .ascii)!)
    appendUInt32BE(&body, UInt32(8 + png.count))
    body.append(png)
}

var icns = Data()
icns.append("icns".data(using: .ascii)!)
appendUInt32BE(&icns, UInt32(8 + body.count))
icns.append(body)

try icns.write(to: URL(fileURLWithPath: outputPath))
print("Generated AppIcon.icns (\(icns.count) bytes) at \(outputPath)")
