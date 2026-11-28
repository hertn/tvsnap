// Self-check for Raw.png, run by build.sh: builds a 2x1 RGBA frame with an Android 12 header
// and checks the PNG decodes to the same pixels.
import Foundation
import CoreGraphics
import ImageIO

func le(_ v: UInt32) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24)] }
let frame = Data(le(2) + le(1) + le(1) + le(0) + [255, 0, 0, 255, 0, 0, 255, 255])
guard let png = Raw.png(frame),
      let src = CGImageSourceCreateWithData(png as CFData, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fatalError("rawtest: no PNG") }
assert(img.width == 2 && img.height == 1, "rawtest: wrong size")
var px = [UInt8](repeating: 0, count: 8)
let ctx = CGContext(data: &px, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(img, in: CGRect(x: 0, y: 0, width: 2, height: 1))
precondition(px == [255, 0, 0, 255, 0, 0, 255, 255], "rawtest: pixels \(px)")
precondition(Raw.png(Data(le(2) + le(1) + le(1) + le(0))) == nil, "rawtest: short data accepted")
print("rawtest ok")
