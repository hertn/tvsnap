// Draws dmg-background.tiff: the disk image window behind "App  →  Applications" (600x400 pt, 1x + 2x in one tiff).
// Run: swift make-dmg-background.swift && tiffutil -cathidpicheck bg.png bg@2x.png -out dmg-background.tiff && rm bg*.png
// The same tiff is copied into ~/litetv-mac/bundle/. Icons sit at x 160 and 440, y 180 (Finder points, top-left origin).
import AppKit

func draw(scale: CGFloat, to path: String) {
    let w = 600 * scale, h = 400 * scale
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w), pixelsHigh: Int(h), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: scale, y: scale)  // from here on: points, origin bottom-left
    NSGradient(starting: NSColor(white: 0.20, alpha: 1), ending: NSColor(white: 0.12, alpha: 1))!
        .draw(in: NSRect(x: 0, y: 0, width: 600, height: 400), angle: -90)

    // arrow between the two icons (icon centres at y 180 from the top = 220 from the bottom)
    let y: CGFloat = 220, grey = NSColor(white: 0.62, alpha: 1)
    grey.setStroke()
    let shaft = NSBezierPath(); shaft.lineWidth = 5; shaft.lineCapStyle = .round
    shaft.move(to: NSPoint(x: 248, y: y)); shaft.line(to: NSPoint(x: 348, y: y)); shaft.stroke()
    let head = NSBezierPath(); head.lineWidth = 5; head.lineCapStyle = .round; head.lineJoinStyle = .round
    head.move(to: NSPoint(x: 330, y: y + 18)); head.line(to: NSPoint(x: 352, y: y)); head.line(to: NSPoint(x: 330, y: y - 18))
    head.stroke()

    for x: CGFloat in [160, 440] {  // light plates under Finder's (always black) icon names
        NSColor(white: 0.80, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: x - 58, y: 400 - 264 - 11, width: 116, height: 22), xRadius: 11, yRadius: 11).fill()
    }
    let text = "Drag the app to Applications to install it" as NSString
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .medium),
                                                .foregroundColor: NSColor(white: 0.68, alpha: 1)]
    let size = text.size(withAttributes: attrs)
    text.draw(at: NSPoint(x: (600 - size.width) / 2, y: 70), withAttributes: attrs)

    NSGraphicsContext.current = nil
    rep.size = NSSize(width: 600, height: 400)  // 72 dpi at 1x, 144 dpi at 2x
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
draw(scale: 1, to: "bg.png")
draw(scale: 2, to: "bg@2x.png")
