// Photos-style editor (Adjust and Crop tabs) and the Info sidebar. The edit data and pipeline are in adjust.swift.
import SwiftUI
import AppKit
import CoreImage
import ImageIO

// MARK: - Info sidebar

struct InfoPanel: View {
    let url: URL?
    @EnvironmentObject var store: Store
    @State private var rows: [(String, String)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Info").font(.title3.weight(.semibold))
            if let url = url {
                ForEach(rows, id: \.0) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.0).font(.caption).foregroundColor(.secondary)
                        Text(row.1).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                if Originals.isEdited(url) {
                    Button("Revert to Original") { store.revert(url) }
                }
            } else {
                Text("Select one screenshot to see its info.").foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(18)
        .frame(width: 280, alignment: .leading)
        .frame(maxHeight: .infinity)
        .background(Color.panel)
        .task(id: "\(url?.path ?? "")#\(store.rev)") { rows = url.map(Self.info) ?? [] }
    }

    nonisolated static func info(_ url: URL) -> [(String, String)] {
        // File names look like "TV 2026-11-28 at 18.03.59 - Bedroom.png".
        let parts = label(url).components(separatedBy: " - ")
        var rows: [(String, String)] = []
        let date = Store.stamp.date(from: parts[0])
            ?? (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate)
        if parts.count > 1 { rows.append(("TV", parts.dropFirst().joined(separator: " - "))) }
        if let date = date { rows.append(("Taken", date.formatted(date: .complete, time: .standard))) }
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
            rows.append(("Size", "\(w) × \(h) pixels"))
            let depth = (p[kCGImagePropertyDepth] as? Int).map { " · \($0)-bit" } ?? ""
            rows.append(("Format", "PNG · \(p[kCGImagePropertyColorModel] as? String ?? "RGB")\(depth)"))
        }
        if let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            rows.append(("File size", ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)))
        }
        if Originals.isEdited(url) { rows.append(("Edited", "Yes. The original is kept, so you can revert.")) }
        rows.append(("File", url.lastPathComponent))
        rows.append(("Folder", url.deletingLastPathComponent().path))
        return rows
    }
}

// MARK: - Editor

struct Aspect: Hashable {
    let name: String
    let ratio: Double?  // width / height in pixels; nil = freeform
}

struct EditorView: View {
    let url: URL
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var a = Adjust()
    @State private var src: CIImage?
    @State private var preview: NSImage?
    @State private var tab = 0  // 0 Adjust, 1 Crop
    @State private var aspect = Aspect(name: "Freeform", ratio: nil)
    @State private var showOriginal = false

    /// The picture after turns and flip, before the crop: what the crop rect is measured against.
    var oriented: CGSize { src.map { render($0, Adjust(turns: a.turns, flip: a.flip)).extent.size } ?? .zero }

    var aspects: [Aspect] {
        let o = oriented
        return [Aspect(name: "Freeform", ratio: nil), Aspect(name: "Original", ratio: o.height > 0 ? o.width / o.height : nil),
                Aspect(name: "Square", ratio: 1),
                Aspect(name: "16:9", ratio: 16 / 9), Aspect(name: "9:16", ratio: 9 / 16),
                Aspect(name: "4:3", ratio: 4 / 3), Aspect(name: "3:4", ratio: 3 / 4),
                Aspect(name: "3:2", ratio: 3 / 2), Aspect(name: "2:3", ratio: 2 / 3)]
    }

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    Color.backdrop
                    if let preview = preview {
                        let fit = fitRect(preview.size, in: geo.size)
                        Image(nsImage: preview).resizable().frame(width: fit.width, height: fit.height).position(x: fit.midX, y: fit.midY)
                        if tab == 1 && !showOriginal {
                            CropOverlay(crop: $a.crop, frame: fit, ratio: aspect.ratio.map { $0 * oriented.height / oriented.width })
                        }
                    }
                }
            }
            .padding(tab == 1 ? 24 : 0)
            .background(Color.backdrop)
            sidebar
        }
        .onAppear(perform: load)
        .onChange(of: a) { _ in refresh() }
        .onChange(of: tab) { _ in refresh() }
        .onChange(of: showOriginal) { _ in refresh() }
    }

    var sidebar: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) { Text("Adjust").tag(0); Text("Crop").tag(1) }
                .pickerStyle(.segmented).labelsHidden().padding(14)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == 0 { adjustControls } else { cropControls }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
            }
            Divider()
            VStack(spacing: 10) {
                Text("Hold to Show Original")
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(showOriginal ? 0.25 : 0.1)))
                    .onLongPressGesture(minimumDuration: 0, maximumDistance: 50, pressing: { showOriginal = $0 }, perform: {})
                    .accessibilityAddTraits(.isButton)
                    .help("Press and hold to compare with the original")
                if Originals.isEdited(url) {
                    Button("Revert to Original") { store.revert(url); close() }.frame(maxWidth: .infinity)
                }
                HStack {
                    Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Done") { store.saveEdit(url, a); close() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
        }
        .frame(width: 270)
        .background(Color.panel)
    }

    @ViewBuilder var adjustControls: some View {
        Group {
        section("Light")
        SliderRow(title: "Exposure", value: $a.exposure)
        SliderRow(title: "Brightness", value: $a.brightness)
        SliderRow(title: "Contrast", value: $a.contrast)
        SliderRow(title: "Highlights", value: $a.highlights)
        SliderRow(title: "Shadows", value: $a.shadows)
        }
        section("Color")
        SliderRow(title: "Saturation", value: $a.saturation)
        SliderRow(title: "Warmth", value: $a.warmth)
        HStack {
            section("Curves")
            Spacer()
            if a.curve != Adjust.flat { Button("Reset") { a.curve = Adjust.flat }.buttonStyle(.borderless) }
        }
        CurveEditor(points: $a.curve).frame(height: 200)
    }

    @ViewBuilder var cropControls: some View {
        HStack {
            Button { a.rotateLeft(); aspect = flipped(aspect) } label: { Label("Rotate", systemImage: "rotate.left") }
                .help("Rotate 90° left")
            Button { a.flipHorizontal() } label: { Label("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                .help("Flip horizontally")
        }
        section("Aspect Ratio")
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(aspects, id: \.name) { asp in
                Button { choose(asp) } label: {
                    Text(asp.name).frame(maxWidth: .infinity).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(asp.name == aspect.name ? Color.accentColor : Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
            }
        }
        if a.crop != Adjust().crop || a.turns != 0 || a.flip {
            Button("Reset Crop") { a.crop = Adjust().crop; a.turns = 0; a.flip = false; aspect = aspects[0] }
        }
    }

    func section(_ t: String) -> some View { Text(t).font(.headline).padding(.top, 4) }

    /// After a quarter turn a 3:2 crop is 2:3 on screen.
    func flipped(_ asp: Aspect) -> Aspect {
        guard let r = asp.ratio, asp.name != "Square" else { return asp }
        let inverse = aspects.first { $0.ratio.map { abs($0 - 1 / r) < 1e-6 } ?? false }
        return inverse ?? Aspect(name: asp.name, ratio: 1 / r)
    }

    /// Largest crop of the chosen ratio, centred where the current crop is.
    func choose(_ asp: Aspect) {
        aspect = asp
        guard let r = asp.ratio, oriented.width > 0 else { return }
        let k = r * oriented.height / oriented.width  // ratio in 0...1 crop units
        var w = 1.0, h = 1 / k
        if h > 1 { h = 1; w = k }
        let cx = a.crop.midX, cy = a.crop.midY
        a.crop = CGRect(x: min(max(cx - w / 2, 0), 1 - w), y: min(max(cy - h / 2, 0), 1 - h), width: w, height: h)
    }

    func load() {
        a = Originals.settings(url)
        // Preview from a screen-sized copy so sliders stay smooth; Done renders the full picture.
        let s = Originals.source(url)
        if let cgSrc = CGImageSourceCreateWithURL(s as CFURL, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(cgSrc, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) {
            src = CIImage(cgImage: cg)
        }
        refresh()
    }

    func refresh() {
        guard let src = src else { return }
        let out = showOriginal ? src : render(src, a, cropping: tab == 0)
        preview = ciContext.createCGImage(out, from: out.extent).map { NSImage(cgImage: $0, size: out.extent.size) }
    }
}

func fitRect(_ size: CGSize, in box: CGSize) -> CGRect {
    guard size.width > 0, size.height > 0 else { return .zero }
    let s = min(box.width / size.width, box.height / size.height)
    let w = size.width * s, h = size.height * s
    return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(value == 0 ? "0" : String(format: "%+.2f", value)).monospacedDigit().foregroundColor(.secondary)
            }
            .font(.callout)
            ResetSlider(title: title, value: $value)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { value = 0 }
        .help("Double-click to reset")
    }
}

/// NSSlider that jumps back to 0 on double-click. SwiftUI's Slider swallows the clicks, so a tap gesture never sees them.
struct ResetSlider: NSViewRepresentable {
    let title: String
    @Binding var value: Double

    func makeNSView(context: Context) -> NSSlider {
        let s = DoubleClickSlider(value: value, minValue: -1, maxValue: 1, target: context.coordinator, action: #selector(Coordinator.moved(_:)))
        s.controlSize = .small
        s.isContinuous = true
        s.setAccessibilityLabel(title)
        return s
    }
    func updateNSView(_ s: NSSlider, context: Context) {
        context.coordinator.value = $value
        if s.doubleValue != value { s.doubleValue = value }
    }
    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    final class Coordinator: NSObject {
        var value: Binding<Double>
        init(value: Binding<Double>) { self.value = value }
        @objc func moved(_ s: NSSlider) { value.wrappedValue = s.doubleValue }
    }
}

final class DoubleClickSlider: NSSlider {
    override func mouseDown(with e: NSEvent) {
        super.mouseDown(with: e)  // tracks until mouse-up; resetting after it, so the release can't move the knob again
        if e.clickCount == 2 { doubleValue = 0; sendAction(action, to: target) }
    }
}

/// Crop box over the picture: drag inside to move it, drag a corner to resize. `ratio` is width/height in 0...1 units.
struct CropOverlay: View {
    @Binding var crop: CGRect
    let frame: CGRect
    let ratio: Double?
    @State private var start: CGRect?

    var box: CGRect {
        CGRect(x: frame.minX + crop.minX * frame.width, y: frame.minY + crop.minY * frame.height,
               width: crop.width * frame.width, height: crop.height * frame.height)
    }

    var body: some View {
        ZStack {
            // Dim everything outside the crop.
            Path { p in p.addRect(frame); p.addRect(box) }
                .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
            Path { p in
                for i in 1...2 {
                    let x = box.minX + box.width * Double(i) / 3, y = box.minY + box.height * Double(i) / 3
                    p.move(to: CGPoint(x: x, y: box.minY)); p.addLine(to: CGPoint(x: x, y: box.maxY))
                    p.move(to: CGPoint(x: box.minX, y: y)); p.addLine(to: CGPoint(x: box.maxX, y: y))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 0.5)
            .allowsHitTesting(false)
            Rectangle().fill(Color.white.opacity(0.001))
                .overlay(Rectangle().strokeBorder(Color.white, lineWidth: 1.5))
                .frame(width: box.width, height: box.height).position(x: box.midX, y: box.midY)
                .gesture(DragGesture().onChanged { g in
                    let s = start ?? crop; start = s
                    crop.origin = CGPoint(x: min(max(s.minX + g.translation.width / frame.width, 0), 1 - s.width),
                                          y: min(max(s.minY + g.translation.height / frame.height, 0), 1 - s.height))
                }.onEnded { _ in start = nil })
            ForEach(0..<4) { corner in
                let right = corner % 2 == 1, bottom = corner >= 2
                RoundedRectangle(cornerRadius: 2).fill(Color.white)
                    .frame(width: 16, height: 16)
                    .position(x: right ? box.maxX : box.minX, y: bottom ? box.maxY : box.minY)
                    .gesture(DragGesture().onChanged { g in
                        let s = start ?? crop; start = s
                        crop = resized(s, right: right, bottom: bottom, by: CGSize(width: g.translation.width / frame.width, height: g.translation.height / frame.height))
                    }.onEnded { _ in start = nil })
            }
        }
    }

    /// Moves one corner; the opposite corner stays put. Keeps the ratio when one is set.
    func resized(_ s: CGRect, right: Bool, bottom: Bool, by d: CGSize) -> CGRect {
        let minSide = 0.05
        let fx = right ? s.minX : s.maxX, fy = bottom ? s.minY : s.maxY  // fixed corner
        let roomX = right ? 1 - fx : fx, roomY = bottom ? 1 - fy : fy
        var w = min(max((right ? s.maxX + d.width : s.minX + d.width) - fx, -roomX), roomX)
        var h = min(max((bottom ? s.maxY + d.height : s.minY + d.height) - fy, -roomY), roomY)
        w = min(max(right ? w : -w, minSide), roomX)
        h = min(max(bottom ? h : -h, minSide), roomY)
        if let k = ratio {
            if w / h > k { w = h * k } else { h = w / k }
        }
        return CGRect(x: right ? fx : fx - w, y: bottom ? fy : fy - h, width: w, height: h)
    }
}

/// RGB curve with five points at fixed inputs (shadows to highlights); drag a point up or down.
struct CurveEditor: View {
    @Binding var points: [Double]
    @State private var dragging: Int?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let pt = { (i: Int) in CGPoint(x: w * Double(i) / 4, y: h * (1 - points[i])) }
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.4))
                Path { p in
                    for i in 1...3 {
                        p.move(to: CGPoint(x: w * Double(i) / 4, y: 0)); p.addLine(to: CGPoint(x: w * Double(i) / 4, y: h))
                        p.move(to: CGPoint(x: 0, y: h * Double(i) / 4)); p.addLine(to: CGPoint(x: w, y: h * Double(i) / 4))
                    }
                    p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w, y: 0))
                }
                .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
                Path { p in
                    // Catmull-Rom through the points, close to Core Image's own spline.
                    let ps = (0..<5).map(pt)
                    p.move(to: ps[0])
                    for i in 0..<4 {
                        let p0 = ps[max(i - 1, 0)], p1 = ps[i], p2 = ps[i + 1], p3 = ps[min(i + 2, 4)]
                        p.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                                   control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
                    }
                }
                .stroke(Color.white, lineWidth: 1.5)
                ForEach(0..<5) { i in
                    Circle().fill(dragging == i ? Color.accentColor : Color.white).frame(width: 10, height: 10).position(pt(i))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let i = dragging ?? min(max(Int((g.startLocation.x / w * 4).rounded()), 0), 4)
                dragging = i
                points[i] = min(max(1 - g.location.y / h, 0), 1)
            }.onEnded { _ in dragging = nil })
            .onTapGesture(count: 2) { points = Adjust.flat }
        }
        .help("Drag a point up to brighten that range, down to darken it. Double-click to reset.")
        .accessibilityLabel("Curve")
    }
}

extension Color {
    /// Grey behind a picture (big view, editor): dark like Photos, but light enough that black picture edges show.
    static let backdrop = Color(white: 0.2)
    /// Window, filmstrip, Info sidebar and editor sidebar: one shade so the panels meet without seams.
    static let panel = Color(white: 0.14)
}
