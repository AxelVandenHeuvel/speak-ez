// Renders the gold speakEZ monogram on a black tile and
// packs it into Resources/AppIcon.icns.
// Run: swift Scripts/make-icon.swift
import AppKit

let canvas: CGFloat = 1024
// Standard macOS icon grid: artwork fills ~82% of the canvas.
let inset: CGFloat = 92
let cornerRadius: CGFloat = 186

// Use a fixed pixel size. NSImage.lockFocus() doubles it on Retina displays,
// which makes iconutil silently skip the 512@2x representation.
guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(canvas), pixelsHigh: Int(canvas),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)
else { fatalError("could not create icon canvas") }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics

let rect = NSRect(x: inset, y: inset, width: canvas - 2 * inset, height: canvas - 2 * inset)
let squircle = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

// Soft drop shadow behind the tile, like system icons have.
NSGraphicsContext.current?.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowOffset = NSSize(width: 0, height: -14)
shadow.shadowBlurRadius = 28
shadow.set()
NSColor.black.setFill()
squircle.fill()
NSGraphicsContext.current?.restoreGraphicsState()

let top = NSColor(srgbRed: 0.155, green: 0.15, blue: 0.14, alpha: 1)
let bottom = NSColor(srgbRed: 0.035, green: 0.035, blue: 0.03, alpha: 1)
NSGradient(starting: bottom, ending: top)!.draw(in: squircle, angle: 90)

let gold = NSGradient(
    starting: NSColor(srgbRed: 0.82, green: 0.64, blue: 0.34, alpha: 1),
    ending: NSColor(srgbRed: 0.98, green: 0.87, blue: 0.63, alpha: 1))!

// Keep the fine border inside the tile so the corners remain concentric.
let margin: CGFloat = 38
let border = NSBezierPath(
    roundedRect: rect.insetBy(dx: margin, dy: margin),
    xRadius: cornerRadius - margin, yRadius: cornerRadius - margin)
border.lineWidth = 9
gold.interpolatedColor(atLocation: 0.4).setStroke()
border.stroke()

// Match the solid letters in the menu bar.
let font = NSFont.systemFont(ofSize: 465, weight: .heavy)
let text = NSAttributedString(string: "EZ", attributes: [.font: font])
let line = CTLineCreateWithAttributedString(text)
let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
let context = graphics.cgContext
context.saveGState()
context.textPosition = CGPoint(x: rect.midX - ink.midX, y: rect.midY - ink.midY)
context.setTextDrawingMode(.clip)
CTLineDraw(line, context)
gold.draw(in: rect.insetBy(dx: 0, dy: (rect.height - ink.height) / 2), angle: 90)
context.restoreGState()

NSGraphicsContext.restoreGraphicsState()

// Write the master PNG, downscale into an iconset, pack as icns.
guard let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("could not render icon")
}

let fileManager = FileManager.default
let iconsetURL = URL(fileURLWithPath: "build/AppIcon.iconset")
try? fileManager.removeItem(at: iconsetURL)
try! fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
let masterURL = iconsetURL.appendingPathComponent("icon_512x512@2x.png")
try! png.write(to: masterURL)

func run(_ command: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: command)
    process.arguments = arguments
    try! process.run()
    process.waitUntilExit()
    precondition(process.terminationStatus == 0, "\(command) failed")
}

for size in [16, 32, 64, 128, 256, 512] {
    let base = iconsetURL.appendingPathComponent("icon_\(size)x\(size).png").path
    run("/usr/bin/sips", ["-z", "\(size)", "\(size)", masterURL.path, "--out", base])
    if size < 512 {
        let retina = iconsetURL.appendingPathComponent("icon_\(size)x\(size)@2x.png").path
        run("/usr/bin/sips", ["-z", "\(size * 2)", "\(size * 2)", masterURL.path, "--out", retina])
    }
}

try? fileManager.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
run("/usr/bin/iconutil", ["-c", "icns", iconsetURL.path, "-o", "Resources/AppIcon.icns"])
try? fileManager.removeItem(at: iconsetURL)
print("wrote Resources/AppIcon.icns")
