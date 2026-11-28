// Self-check for adjust.swift: rotation, flip, crop and the save/revert round trip. build.sh runs it.
import Foundation
import CoreImage
import ImageIO

func check(_ ok: Bool, _ what: String) { if !ok { print("adjusttest FAILED: \(what)"); exit(1) } }

/// Colour of the pixel at (x, y), y counted from the top like the crop rect.
func pixel(_ i: CIImage, _ x: Int, _ y: Int) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: 4)
    ciContext.render(i, toBitmap: &b, rowBytes: 4, bounds: CGRect(x: x, y: Int(i.extent.height) - 1 - y, width: 1, height: 1),
                     format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    return b
}

// 4x2 test picture: red left half, blue right half; top-left pixel green.
func solid(_ c: CIColor, _ r: CGRect) -> CIImage { CIImage(color: c).cropped(to: r) }
let src = solid(CIColor(red: 0, green: 1, blue: 0), CGRect(x: 0, y: 1, width: 1, height: 1))
    .composited(over: solid(CIColor(red: 1, green: 0, blue: 0), CGRect(x: 0, y: 0, width: 2, height: 2)))
    .composited(over: solid(CIColor(red: 0, green: 0, blue: 1), CGRect(x: 2, y: 0, width: 2, height: 2)))
let green: [UInt8] = [0, 255, 0, 255], red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]

check(pixel(render(src, Adjust()), 0, 0) == green, "untouched top-left")

var a = Adjust()
a.rotateLeft()
var out = render(src, a)
check(out.extent.size == CGSize(width: 2, height: 4), "rotate size")
check(pixel(out, 0, 3) == green && pixel(out, 0, 0) == blue, "rotate left puts the top-left corner bottom-left")

a = Adjust(); a.flipHorizontal()
check(pixel(render(src, a), 3, 0) == green, "flip")

a = Adjust(); a.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
out = render(src, a)
check(out.extent.size == CGSize(width: 2, height: 2) && pixel(out, 1, 1) == red, "crop left half")

// The crop follows the picture: rotate the left-half crop, it becomes the bottom half, still red.
a.rotateLeft()
out = render(src, a)
check(out.extent.size == CGSize(width: 2, height: 2) && pixel(out, 1, 1) == red, "crop turns with rotation")
for _ in 0..<3 { a.rotateLeft() }
check(a.turns == 0 && abs(a.crop.width - 0.5) < 1e-9 && a.crop.minX == 0, "four turns = start")

// Rotate after a flip turns the way it looks on screen.
a = Adjust(); a.flipHorizontal(); a.rotateLeft()
check(pixel(render(src, a), 0, 0) == green, "rotate left after flip")

a = Adjust(); a.shadows = 1
check(pixel(render(solid(CIColor(red: 0.2, green: 0.2, blue: 0.2), CGRect(x: 0, y: 0, width: 4, height: 4)), a), 0, 0)[0] > 60, "shadows lift")

// Save, edit again from the original, revert.
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("adjusttest-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
Originals.dir = tmp.appendingPathComponent("Originals")
let shot = tmp.appendingPathComponent("TV test.png")
writePNG(src, shot)
let before = try! Data(contentsOf: shot)
a = Adjust(); a.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
try! Originals.save(shot, a)
check(Originals.isEdited(shot) && CIImage(contentsOf: shot)!.extent.width == 2, "save crops")
check(pixel(CIImage(contentsOf: shot)!, 0, 0) == blue, "saved pixels")
a.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
try! Originals.save(shot, a)
check(pixel(CIImage(contentsOf: shot)!, 0, 0) == green, "second edit starts from the original")
check(Originals.settings(shot) == a, "settings kept")
try! Originals.revert(shot)
check(!Originals.isEdited(shot) && (try! Data(contentsOf: shot)) == before, "revert restores the exact file")
check((try! FileManager.default.contentsOfDirectory(atPath: tmp.path)).filter { $0.hasPrefix(".tvsnap") }.isEmpty, "no temp files left")
try? FileManager.default.removeItem(at: tmp)
print("adjusttest ok")

func writePNG(_ i: CIImage, _ url: URL) {
    let cg = ciContext.createCGImage(i, from: i.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cg, nil)
    check(CGImageDestinationFinalize(dest), "write test png")
}
