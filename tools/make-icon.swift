// Draws Veu's app icon: the senyera's four red stripes as a sound wave on gold.
// Run: swift tools/make-icon.swift   (writes Resources/AppIcon.icns)
import AppKit

let barHeights: [CGFloat] = [0.34, 0.60, 0.46, 0.24]  // fraction of the icon body

func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024

    // macOS icon grid: 824 pt body, centred, continuous-corner squircle.
    let body = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let radius = 186 * s
    let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Soft drop shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 28 * s,
                  color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(shape)
    ctx.setFillColor(NSColor(srgbRed: 0.98, green: 0.76, blue: 0.20, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Gold gradient, lighter at the top.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let gold = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [NSColor(srgbRed: 1.00, green: 0.87, blue: 0.36, alpha: 1).cgColor,
                                   NSColor(srgbRed: 0.98, green: 0.70, blue: 0.13, alpha: 1).cgColor] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(gold, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])

    // Gentle light from the top-left.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [NSColor.white.withAlphaComponent(0.35).cgColor,
                                   NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: body.minX + 220 * s, y: body.maxY - 160 * s), startRadius: 0,
                           endCenter: CGPoint(x: body.minX + 220 * s, y: body.maxY - 160 * s), endRadius: 620 * s,
                           options: [])

    // Four red bars, centred, like a waveform.
    let barWidth: CGFloat = 104 * s
    let gap: CGFloat = 62 * s
    let total = CGFloat(barHeights.count) * barWidth + CGFloat(barHeights.count - 1) * gap
    var x = body.midX - total / 2
    let red = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                         colors: [NSColor(srgbRed: 0.90, green: 0.18, blue: 0.13, alpha: 1).cgColor,
                                  NSColor(srgbRed: 0.72, green: 0.07, blue: 0.10, alpha: 1).cgColor] as CFArray,
                         locations: [0, 1])!
    for h in barHeights {
        let height = h * body.height
        let bar = CGRect(x: x, y: body.midY - height / 2, width: barWidth, height: height)
        let path = CGPath(roundedRect: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6 * s), blur: 14 * s,
                      color: NSColor(srgbRed: 0.55, green: 0.25, blue: 0, alpha: 0.35).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(NSColor(srgbRed: 0.80, green: 0.10, blue: 0.11, alpha: 1).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(red, start: CGPoint(x: 0, y: bar.maxY), end: CGPoint(x: 0, y: bar.minY), options: [])
        ctx.restoreGState()
        x += barWidth + gap
    }
    ctx.restoreGState()

    // Thin inner edge so it reads on light and dark backgrounds.
    ctx.addPath(shape)
    ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.08).cgColor)
    ctx.setLineWidth(2 * s)
    ctx.strokePath()

    image.unlockFocus()
    return image
}

func png(_ image: NSImage, pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! png(drawIcon(size: CGFloat(px)), pixels: px).write(to: iconset.appendingPathComponent(name))
    }
}
try! png(drawIcon(size: 1024), pixels: 1024).write(to: root.appendingPathComponent("build/icon-preview.png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try! task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
