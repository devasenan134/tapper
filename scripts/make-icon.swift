// Draws Tapper's app icon (top-down palm rest with a tap ripple on each side)
// and writes App/AppIcon.icns.   usage: swift scripts/make-icon.swift
import AppKit

func draw(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    // macOS icon grid: 824×824 body, 100 pt margin, continuous corners.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185).cgPath
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(shape); ctx.setFillColor(NSColor.white.cgColor); ctx.fillPath()
    ctx.restoreGState()

    // Aluminium deck
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let deck = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor(srgbRed: 0.96, green: 0.965, blue: 0.975, alpha: 1).cgColor,
        NSColor(srgbRed: 0.83, green: 0.845, blue: 0.87, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(deck, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Keyboard well (top)
    let kb = CGRect(x: 170, y: 560, width: 684, height: 290)
    ctx.addPath(NSBezierPath(roundedRect: kb, xRadius: 36, yRadius: 36).cgPath)
    ctx.setFillColor(NSColor(srgbRed: 0.16, green: 0.17, blue: 0.19, alpha: 1).cgColor); ctx.fillPath()
    // Key rows
    ctx.setFillColor(NSColor(srgbRed: 0.27, green: 0.28, blue: 0.31, alpha: 1).cgColor)
    for row in 0..<4 {
        let y = kb.minY + 28 + CGFloat(row) * 64
        var x = kb.minX + 28 + CGFloat(row % 2) * 20
        while x + 52 < kb.maxX - 20 {
            ctx.addPath(NSBezierPath(roundedRect: CGRect(x: x, y: y, width: 52, height: 48), xRadius: 9, yRadius: 9).cgPath)
            x += 64
        }
    }
    ctx.fillPath()

    // Trackpad
    let pad = CGRect(x: 352, y: 170, width: 320, height: 330)
    ctx.addPath(NSBezierPath(roundedRect: pad, xRadius: 34, yRadius: 34).cgPath)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.35).cgColor); ctx.fillPath()
    ctx.addPath(NSBezierPath(roundedRect: pad.insetBy(dx: 2, dy: 2), xRadius: 32, yRadius: 32).cgPath)
    ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.12).cgColor); ctx.setLineWidth(4); ctx.strokePath()

    // Taps: a dot with ripples on each palm rest
    let blue = NSColor(srgbRed: 0.04, green: 0.48, blue: 1.0, alpha: 1)
    for (cx, strong) in [(CGFloat(236), false), (CGFloat(788), true)] {
        let c = CGPoint(x: cx, y: 335)
        for (r, a) in [(CGFloat(108), 0.18), (CGFloat(74), 0.38)] {
            ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(blue.withAlphaComponent(strong ? a + 0.12 : a).cgColor); ctx.setLineWidth(14); ctx.strokePath()
        }
        ctx.addEllipse(in: CGRect(x: c.x - 34, y: c.y - 34, width: 68, height: 68))
        ctx.setFillColor(blue.withAlphaComponent(strong ? 1 : 0.75).cgColor); ctx.fillPath()
    }
    ctx.restoreGState()

    // Hairline edge
    ctx.addPath(NSBezierPath(roundedRect: body.insetBy(dx: 1, dy: 1), xRadius: 184, yRadius: 184).cgPath)
    ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.10).cgColor); ctx.setLineWidth(2); ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        try! draw(base * scale).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
try! draw(1024).representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("App/AppIcon-1024.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("App/AppIcon.icns").path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "wrote App/AppIcon.icns" : "iconutil failed")
