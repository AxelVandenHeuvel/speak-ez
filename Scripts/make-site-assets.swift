// Run with swift Scripts/make-site-assets.swift from the repository root.
// Render from the original vectors at each size, independent of screen scale.
import AppKit
import ImageIO
import UniformTypeIdentifiers

let site = URL(fileURLWithPath: "docs/site", isDirectory: true)
let wordmark = try Data(contentsOf: URL(fileURLWithPath: "Assets/speakEZ.svg"))
try wordmark.write(to: site.appendingPathComponent("speakEZ.svg"))
guard let logo = NSImage(data: wordmark),
    let icon = NSImage(contentsOf: site.appendingPathComponent("ez-gold.svg"))
else { fatalError("Cannot load the speakEZ artwork") }

func render(_ width: Int, _ height: Int, opaque: Bool = false, draw: (NSRect) -> Void) -> CGImage {
    let bounds = NSRect(x: 0, y: 0, width: width, height: height)
    let bitmap = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    if opaque {
        NSColor(white: 11 / 255, alpha: 1).setFill()
        bounds.fill()
    }
    draw(bounds)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.makeImage()!
}

func save(_ images: [CGImage], to url: URL, type: UTType = .png) {
    let output = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, images.count, nil)!
    for image in images { CGImageDestinationAddImage(output, image, nil) }
    precondition(CGImageDestinationFinalize(output), "Failed to write \(url.path)")
}

func favicon(_ size: Int) -> CGImage {
    render(size, size, opaque: size == 180) { icon.draw(in: $0) }
}

save([16, 32, 48].map(favicon), to: URL(fileURLWithPath: "docs/favicon.ico"), type: .ico)
save([favicon(48)], to: site.appendingPathComponent("ez-gold.png"))
save([favicon(180)], to: site.appendingPathComponent("ez-touch.png"))

let card = render(1280, 640, opaque: true) { bounds in
    let height = bounds.width * logo.size.height / logo.size.width
    logo.draw(in: NSRect(x: 0, y: 250, width: bounds.width, height: height))
    let caption = NSAttributedString(string: "On-device dictation for Mac", attributes: [
        .font: NSFont(name: "AvenirNext-DemiBold", size: 44)!,
        .foregroundColor: NSColor.white,
    ])
    caption.draw(at: NSPoint(x: round(bounds.midX - caption.size().width / 2), y: 177))
}
save([card], to: site.appendingPathComponent("share.png"))
