// Renders AppIcon.icns: swift scripts/make_icon.swift <output.icns>
import AppKit

func render(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = size * 0.1
    let rect = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [
        NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1),
        NSColor(srgbRed: 0.20, green: 0.22, blue: 0.27, alpha: 1),
    ])!.draw(in: path, angle: 90)

    // Stylised "learning" waveform: decaying error converging onto a sine.
    let wave = NSBezierPath()
    let w = rect.width, h = rect.height
    for i in 0...400 {
        let t = CGFloat(i) / 400
        let x = rect.minX + w * (0.12 + 0.76 * t)
        let y = rect.midY + h * 0.18 * sin(t * .pi * 4) * (0.35 + 0.65 * t)
        i == 0 ? wave.move(to: NSPoint(x: x, y: y)) : wave.line(to: NSPoint(x: x, y: y))
    }
    wave.lineWidth = size * 0.035
    wave.lineCapStyle = .round
    NSColor(srgbRed: 0.20, green: 0.55, blue: 0.93, alpha: 1).setStroke()
    wave.stroke()

    let dots = NSBezierPath()
    for i in 0..<5 {
        let t = CGFloat(i) / 4
        let x = rect.minX + w * (0.18 + 0.64 * t)
        let y = rect.minY + h * (0.22 - 0.07 * t)
        let r = size * 0.018
        dots.appendOval(in: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    NSColor(srgbRed: 0.96, green: 0.45, blue: 0.19, alpha: 1).setFill()
    dots.fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns"
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let data = render(size: px).representation(using: .png, properties: [:])!
        try! data.write(to: iconset.appendingPathComponent(name))
    }
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out]
try! p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote \(out)" : "iconutil failed")
