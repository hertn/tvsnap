// Photo edits as data, plus the Core Image pipeline that applies them and the non-destructive save.
// The first save of a shot copies the untouched original to Application Support/TVSnap/Originals with the
// settings beside it, so every later edit starts again from the original and Revert puts it back (like Photos).
// adjusttest.swift checks the pipeline; build.sh runs it.
import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct Adjust: Codable, Equatable {
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)  // 0...1 of the rotated/flipped image, origin top-left
    var turns = 0       // quarter turns to the left
    var flip = false    // mirror left-right, after the turns
    // Sliders, all -1...1 with 0 = unchanged.
    var exposure = 0.0, brightness = 0.0, contrast = 0.0, highlights = 0.0, shadows = 0.0
    var saturation = 0.0, warmth = 0.0
    var curve = Adjust.flat  // RGB curve: output level at inputs 0, 0.25, 0.5, 0.75, 1
    static let flat = [0, 0.25, 0.5, 0.75, 1.0]

    /// Rotate a quarter turn left as seen on screen; the crop turns with the picture.
    mutating func rotateLeft() {
        turns = (turns + (flip ? 3 : 1)) % 4
        crop = CGRect(x: crop.minY, y: 1 - crop.maxX, width: crop.height, height: crop.width)
    }

    mutating func flipHorizontal() {
        flip.toggle()
        crop.origin.x = 1 - crop.maxX
    }
}

/// Applies `a` to `src`. `cropping: false` shows the whole picture (for the crop tool's view).
func render(_ src: CIImage, _ a: Adjust, cropping: Bool = true) -> CIImage {
    func origin0(_ i: CIImage) -> CIImage { i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY)) }
    var img = origin0(src)
    if a.turns != 0 { img = origin0(img.transformed(by: CGAffineTransform(rotationAngle: .pi / 2 * Double(a.turns)))) }
    if a.flip { img = origin0(img.transformed(by: CGAffineTransform(scaleX: -1, y: 1))) }
    if cropping && a.crop != Adjust().crop {
        let w = img.extent.width, h = img.extent.height
        let r = CGRect(x: w * a.crop.minX, y: h * (1 - a.crop.maxY), width: w * a.crop.width, height: h * a.crop.height).integral
        img = origin0(img.cropped(to: r.intersection(img.extent)))
    }
    let extent = img.extent
    func apply(_ name: String, _ params: [String: Any]) {
        guard let f = CIFilter(name: name) else { return }
        f.setValue(img, forKey: kCIInputImageKey)
        for (k, v) in params { f.setValue(v, forKey: k) }
        if let out = f.outputImage { img = out }
    }
    if a.exposure != 0 { apply("CIExposureAdjust", ["inputEV": a.exposure * 2]) }
    if a.highlights < 0 || a.shadows != 0 {
        // Pulling shadows down is much stronger than lifting them, so it gets a smaller range.
        apply("CIHighlightShadowAdjust", ["inputHighlightAmount": 1 + min(a.highlights, 0),
                                          "inputShadowAmount": a.shadows > 0 ? a.shadows : a.shadows * 0.4])
    }
    if a.highlights > 0 { apply("CIToneCurve", toneCurve([0, 0.25, 0.5 + 0.05 * a.highlights, 0.75 + 0.12 * a.highlights, 1])) }
    if a.brightness != 0 || a.contrast != 0 || a.saturation != 0 {
        apply("CIColorControls", ["inputBrightness": a.brightness * 0.25, "inputContrast": 1 + a.contrast * 0.5, "inputSaturation": 1 + a.saturation])
    }
    if a.warmth != 0 {
        apply("CITemperatureAndTint", ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: 6500 - a.warmth * 2000, y: 0)])
    }
    if a.curve != Adjust.flat { apply("CIToneCurve", toneCurve(a.curve)) }
    return img.cropped(to: extent)
}

private func toneCurve(_ ys: [Double]) -> [String: Any] {
    var p: [String: Any] = [:]
    for (i, y) in ys.enumerated() { p["inputPoint\(i)"] = CIVector(x: Double(i) / 4, y: y) }
    return p
}

let ciContext = CIContext()

enum Originals {
    static var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TVSnap/Originals", isDirectory: true)
    // shortcut: keyed by file name only, so a renamed shot loses its original; names hold a timestamp and TV name, so they don't collide.
    static func original(_ shot: URL) -> URL { dir.appendingPathComponent(shot.lastPathComponent) }
    static func settingsFile(_ shot: URL) -> URL { dir.appendingPathComponent(shot.lastPathComponent + ".json") }
    static func isEdited(_ shot: URL) -> Bool { FileManager.default.fileExists(atPath: original(shot).path) }
    static func settings(_ shot: URL) -> Adjust {
        (try? JSONDecoder().decode(Adjust.self, from: Data(contentsOf: settingsFile(shot)))) ?? Adjust()
    }
    /// The picture edits start from: the kept original if there is one, else the shot itself.
    static func source(_ shot: URL) -> URL { isEdited(shot) ? original(shot) : shot }

    /// Temp file beside the shot, so the final swap stays on one volume. Hidden, so the gallery ignores it.
    private static func temp(_ shot: URL) -> URL { shot.deletingLastPathComponent().appendingPathComponent(".tvsnap-\(UUID().uuidString).png") }

    /// Writes `shot` as original + `a`. The original is copied away before the shot is first overwritten.
    static func save(_ shot: URL, _ a: Adjust) throws {
        if a == Adjust() { return try revert(shot) }
        let fm = FileManager.default
        if !isEdited(shot) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: shot, to: original(shot))
        }
        guard let src = CIImage(contentsOf: original(shot)) else { throw CocoaError(.fileReadCorruptFile) }
        let out = render(src, a)
        guard let cg = ciContext.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let tmp = temp(shot)
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { try? fm.removeItem(at: tmp); throw CocoaError(.fileWriteUnknown) }
        try JSONEncoder().encode(a).write(to: settingsFile(shot))
        _ = try fm.replaceItemAt(shot, withItemAt: tmp)
    }

    /// Puts the untouched original back and forgets the edit.
    static func revert(_ shot: URL) throws {
        guard isEdited(shot) else { return }
        let fm = FileManager.default
        let tmp = temp(shot)
        try fm.copyItem(at: original(shot), to: tmp)
        _ = try fm.replaceItemAt(shot, withItemAt: tmp)
        try fm.removeItem(at: original(shot))
        try? fm.removeItem(at: settingsFile(shot))
    }
}
