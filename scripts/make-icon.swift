// Draws Tapper's app icon ("Glass Ripple": frosted glass rings around one bright
// tap, on a violet-to-pink gradient) and writes App/AppIcon.icns.
// usage: swift scripts/make-icon.swift
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
func white(_ a: CGFloat) -> CGColor { rgb(0xFFFFFF, a) }
func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { $0.0 } as CFArray, locations: stops.map { $0.1 })!
}
func circle(_ c: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2) }

func draw(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    // Work in a 1024 canvas with y pointing down (the same coordinates as the
    // design mock-up). Shadow offsets are in device space, so they are scaled
    // by hand and a negative height still means "down".
    ctx.scaleBy(x: s, y: s)
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)
    func shadow(dy: CGFloat, blur: CGFloat, alpha: CGFloat) {
        ctx.setShadow(offset: CGSize(width: 0, height: -dy * s), blur: blur * s, color: rgb(0x000000, alpha))
    }

    // macOS icon grid: 824×824 body, 100 pt margin.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    let center = CGPoint(x: 512, y: 512)

    // Body and its drop shadow
    ctx.saveGState()
    shadow(dy: 14, blur: 32, alpha: 0.3)
    ctx.addPath(shape); ctx.setFillColor(rgb(0x5E5CE6)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    // Violet to pink, top-left to bottom-right
    ctx.drawLinearGradient(gradient([(rgb(0x5E5CE6), 0), (rgb(0x9B4DF0), 0.55), (rgb(0xE9468F), 1)]),
                           start: CGPoint(x: 100, y: 100), end: CGPoint(x: 924, y: 924), options: [])
    // Soft light from above
    ctx.drawRadialGradient(gradient([(white(0.28), 0), (white(0), 1)]),
                           startCenter: CGPoint(x: 512, y: 100), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 100), endRadius: 742, options: [])

    // Glass rings: translucent fill, a rim lit from the top, a soft shadow
    for (r, fill, rim) in [(CGFloat(310), CGFloat(0.10), CGFloat(6)), (215, 0.14, 7), (125, 0.20, 8)] {
        let ring = circle(center, r)
        ctx.saveGState()
        shadow(dy: 12, blur: 32, alpha: 0.2)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addEllipse(in: ring); ctx.setFillColor(white(fill)); ctx.fillPath()
        ctx.saveGState()
        ctx.addEllipse(in: ring); ctx.setLineWidth(rim); ctx.replacePathWithStrokedPath(); ctx.clip()
        ctx.drawLinearGradient(gradient([(white(0.95), 0), (white(0.2), 0.5), (white(0.45), 1)]),
                               start: CGPoint(x: 512, y: ring.minY - rim), end: CGPoint(x: 512, y: ring.maxY + rim), options: [])
        ctx.restoreGState()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // Glow under the tap
    ctx.drawRadialGradient(gradient([(white(0.45), 0), (white(0.3), 0.4), (white(0), 1)]),
                           startCenter: center, startRadius: 0, endCenter: center, endRadius: 160, options: [])

    // The tap: a pearl-white dot with a highlight
    let dotR: CGFloat = 62
    ctx.saveGState()
    shadow(dy: 12, blur: 32, alpha: 0.2)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.addEllipse(in: circle(center, dotR)); ctx.clip()
    let focus = CGPoint(x: 512 - dotR + 0.45 * dotR * 2, y: 512 - dotR + 0.3 * dotR * 2)
    ctx.drawRadialGradient(gradient([(rgb(0xFFFFFF), 0), (rgb(0xE6ECFF), 1)]),
                           startCenter: focus, startRadius: 0, endCenter: focus, endRadius: dotR * 1.6,
                           options: [.drawsAfterEndLocation])
    ctx.endTransparencyLayer()
    ctx.restoreGState()
    ctx.addEllipse(in: CGRect(x: 512 - 31, y: 512 - 30 - 14, width: 62, height: 28))
    ctx.setFillColor(white(0.9)); ctx.fillPath()

    // Faint inner edge, like light catching the rim of the tile
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 4, dy: 4), cornerWidth: 181, cornerHeight: 181, transform: nil))
    ctx.setStrokeColor(white(0.18)); ctx.setLineWidth(6); ctx.strokePath()
    ctx.restoreGState()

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
