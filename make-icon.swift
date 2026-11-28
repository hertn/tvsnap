// One-off: draws the app icon (rounded square + SF Symbol "tv") into icon.iconset.
import AppKit
let fm = FileManager.default
try? fm.createDirectory(atPath: "icon.iconset", withIntermediateDirectories: true)
for px in [16, 32, 64, 128, 256, 512, 1024] {
  let s = CGFloat(px)
  let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { r in
    let inset = r.insetBy(dx: s * 0.1, dy: s * 0.1)
    NSGradient(colors: [NSColor(red: 0.35, green: 0.3, blue: 0.95, alpha: 1), NSColor(red: 0.15, green: 0.1, blue: 0.45, alpha: 1)])!
      .draw(in: NSBezierPath(roundedRect: inset, xRadius: s * 0.18, yRadius: s * 0.18), angle: -90)
    let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.42, weight: .medium)
    let sym = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
    let tinted = NSImage(size: sym.size, flipped: false) { rr in sym.draw(in: rr); NSColor.white.set(); rr.fill(using: .sourceAtop); return true }
    tinted.draw(in: NSRect(x: (s - sym.size.width) / 2, y: (s - sym.size.height) / 2, width: sym.size.width, height: sym.size.height))
    return true
  }
  let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
  let png = rep.representation(using: .png, properties: [:])!
  let names = [16: ["16x16"], 32: ["32x32", "16x16@2x"], 64: ["32x32@2x"], 128: ["128x128"],
               256: ["256x256", "128x128@2x"], 512: ["512x512", "256x256@2x"], 1024: ["512x512@2x"]]
  for n in names[px]! { try! png.write(to: URL(fileURLWithPath: "icon.iconset/icon_\(n).png")) }
}
