import AppKit

/// ffmpeg here has no text-drawing filter, so text watermarks are rendered to a PNG and overlaid like an image.
public enum WatermarkRenderer {
    public static func render(_ watermark: Watermark) throws -> URL {
        switch watermark.kind {
        case .image:
            guard let url = watermark.imageURL else { throw DVDError.message("Choose a watermark image.") }
            return url
        case .text:
            return try renderText(watermark.text, fontSize: CGFloat(watermark.fontSize), colorHex: watermark.colorHex)
        }
    }

    static func renderText(_ text: String, fontSize: CGFloat, colorHex: String) throws -> URL {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: color(hex: colorHex),
            .strokeColor: NSColor.black.withAlphaComponent(0.55),
            .strokeWidth: -2.5,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let pad = Int(ceil(fontSize * 0.2)) + 2
        let size = string.size()
        let width = Int(ceil(size.width)) + pad * 2
        let height = Int(ceil(size.height)) + pad * 2
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw DVDError.message("Could not draw the watermark text.")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        string.draw(at: NSPoint(x: pad, y: pad))
        NSGraphicsContext.restoreGraphicsState()

        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw DVDError.message("Could not encode the watermark image.")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("watermark-\(UUID().uuidString).png")
        try png.write(to: url)
        return url
    }

    static func color(hex: String) -> NSColor {
        var value: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
        return NSColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
