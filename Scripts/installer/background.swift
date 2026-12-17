// Render the same wordmark as the site, with space for two real Finder icons.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let size = NSSize(width: 640, height: 396)
let gold = NSColor(srgbRed: 227 / 255, green: 197 / 255, blue: 77 / 255, alpha: 1)
guard let logo = NSImage(contentsOfFile: "Assets/speakEZ.svg") else {
    fatalError("Cannot read Assets/speakEZ.svg")
}

func caption(_ text: String, at y: CGFloat, size fontSize: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let line = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: fontSize, weight: weight), .foregroundColor: color,
    ])
    line.draw(at: NSPoint(x: round((size.width - line.size().width) / 2), y: y))
}

for scale in 1...2 {
    let image = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
        pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    image.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    NSColor(srgbRed: 11 / 255, green: 11 / 255, blue: 11 / 255, alpha: 1).setFill()
    NSRect(origin: .zero, size: size).fill()
    let height = size.width * logo.size.height / logo.size.width
    logo.draw(in: NSRect(x: 0, y: size.height - height, width: size.width, height: height))
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 279, y: 192))
    arrow.line(to: NSPoint(x: 356, y: 192))
    arrow.move(to: NSPoint(x: 336, y: 213))
    arrow.line(to: NSPoint(x: 357, y: 192))
    arrow.line(to: NSPoint(x: 336, y: 171))
    arrow.lineWidth = 7
    gold.setStroke()
    arrow.stroke()
    caption("Drag speakEZ to Applications", at: 48, size: 21, weight: .semibold, color: .white)
    caption("Then open speakEZ from there to finish setup.", at: 23, size: 14, weight: .regular,
            color: NSColor(white: 0.76, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try image.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}
