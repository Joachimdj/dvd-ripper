// Draws the app icon: swift Tools/make_icon.swift OUT.iconset
import AppKit

func drawIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Rounded square, macOS icon proportions.
    let inset = s * 0.055
    let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: s * 0.225, cornerHeight: s * 0.225, transform: nil)
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let background = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                colors: [CGColor(red: 0.13, green: 0.16, blue: 0.30, alpha: 1), CGColor(red: 0.05, green: 0.06, blue: 0.13, alpha: 1)] as CFArray,
                                locations: [0, 1])!
    ctx.drawLinearGradient(background, start: CGPoint(x: s / 2, y: s - inset), end: CGPoint(x: s / 2, y: inset), options: [])

    // Disc: thin wedges with a silver-to-rainbow sheen.
    let center = CGPoint(x: s / 2, y: s / 2)
    let outer = s * 0.37, hole = s * 0.055, hub = s * 0.14
    let wedges = 180
    for i in 0..<wedges {
        let a0 = CGFloat(i) / CGFloat(wedges) * 2 * .pi
        let a1 = CGFloat(i + 1) / CGFloat(wedges) * 2 * .pi + 0.01
        let hue = (CGFloat(i) / CGFloat(wedges) * 2).truncatingRemainder(dividingBy: 1)
        let shine = 0.55 + 0.35 * abs(sin(a0 * 2))
        ctx.setFillColor(NSColor(hue: hue, saturation: 0.28, brightness: shine, alpha: 1).cgColor)
        ctx.move(to: center)
        ctx.addArc(center: center, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
        ctx.closePath()
        ctx.fillPath()
    }
    ctx.setFillColor(CGColor(red: 0.10, green: 0.11, blue: 0.20, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: center.x - hub, y: center.y - hub, width: hub * 2, height: hub * 2))
    ctx.setFillColor(CGColor(red: 0.85, green: 0.87, blue: 0.95, alpha: 1))
    ctx.setLineWidth(s * 0.008)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.35))
    ctx.strokeEllipse(in: CGRect(x: center.x - hub, y: center.y - hub, width: hub * 2, height: hub * 2))
    ctx.setFillColor(CGColor(red: 0.05, green: 0.06, blue: 0.13, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: center.x - hole, y: center.y - hole, width: hole * 2, height: hole * 2))

    // Arrow leaving the disc: "rip out".
    let arrow = CGMutablePath()
    let ax = s * 0.60, ay = s * 0.20
    arrow.move(to: CGPoint(x: ax, y: ay + s * 0.075))
    arrow.addLine(to: CGPoint(x: ax + s * 0.20, y: ay + s * 0.075))
    arrow.addLine(to: CGPoint(x: ax + s * 0.20, y: ay + s * 0.12))
    arrow.addLine(to: CGPoint(x: ax + s * 0.30, y: ay + s * 0.04))
    arrow.addLine(to: CGPoint(x: ax + s * 0.20, y: ay - s * 0.04))
    arrow.addLine(to: CGPoint(x: ax + s * 0.20, y: ay + s * 0.005))
    arrow.addLine(to: CGPoint(x: ax, y: ay + s * 0.005))
    arrow.closeSubpath()
    ctx.setFillColor(CGColor(red: 0.30, green: 0.80, blue: 0.55, alpha: 1))
    ctx.addPath(arrow)
    ctx.fillPath()
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, size) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                     ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try drawIcon(size: size).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
