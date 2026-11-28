// Converts Android `screencap` raw output (header + 32-bit pixels) to PNG on the Mac,
// which is much faster than letting the TV encode the PNG itself.
import Foundation
import CoreGraphics
import ImageIO

enum Raw {
    static func png(_ d: Data) -> Data? {
        guard d.count > 16 else { return nil }
        func u32(_ i: Int) -> Int {
            let s = d.startIndex + i
            return Int(d[s]) | Int(d[s + 1]) << 8 | Int(d[s + 2]) << 16 | Int(d[s + 3]) << 24
        }
        let w = u32(0), h = u32(4), format = u32(8)
        guard w > 0, h > 0, w * h * 4 <= d.count else { return nil }
        let header = d.count - w * h * 4  // 12 bytes on old Android, 16 since Android 12 (adds colour space)
        guard header == 12 || header == 16 else { return nil }
        let info: CGBitmapInfo
        switch format {
        case 1, 2: info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)  // RGBA_8888 / RGBX_8888
        case 5: info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)  // BGRA_8888
        default: return nil
        }
        guard let provider = CGDataProvider(data: d.subdata(in: d.startIndex + header ..< d.endIndex) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
