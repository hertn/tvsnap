// Zoomable picture for the big view, like Photos: pinch to zoom, two-finger double-tap zooms to actual pixels
// (at least 2x) under the pointer and back, two-finger scroll or click-drag pans. Built on NSScrollView magnification.
import SwiftUI
import AppKit

struct ZoomImage: NSViewRepresentable {
    let image: NSImage?
    let key: String  // a new key (another shot) resets the zoom
    var doubleClick: () -> Void
    var showInFinder: () -> Void

    func makeNSView(context: Context) -> ZoomScroll { ZoomScroll(frame: .zero) }
    func updateNSView(_ v: ZoomScroll, context: Context) {
        v.doubleClick = doubleClick
        v.showInFinder = showInFinder
        v.show(image, key)
    }
}

final class ZoomScroll: NSScrollView {
    let imageView = PanImageView()
    var doubleClick: () -> Void = {}
    var showInFinder: () -> Void = {}
    private var key = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = CenteringClipView()
        contentView.drawsBackground = false
        documentView = imageView
        imageView.imageScaling = .scaleAxesIndependently  // the frame already has the picture's aspect
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = 8
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        drawsBackground = false
        let menu = NSMenu()
        menu.addItem(withTitle: "Show in Finder", action: #selector(finder), keyEquivalent: "").target = self
        imageView.menu = menu
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func finder() { showInFinder() }

    func show(_ image: NSImage?, _ key: String) {
        if key != self.key { self.key = key; magnification = 1 }
        if imageView.image !== image { imageView.image = image; fit() }
    }

    override func layout() {
        super.layout()
        fit()
    }

    /// Document size = the picture fitted to the view at 1x; magnification zooms from there.
    private func fit() {
        guard let img = imageView.image, img.size.width > 0, img.size.height > 0 else { return }
        let s = min(bounds.width / img.size.width, bounds.height / img.size.height)
        let size = NSSize(width: (img.size.width * s).rounded(), height: (img.size.height * s).rounded())
        if imageView.frame.size != size {
            imageView.setFrameSize(size)
            contentView.setBoundsOrigin(contentView.constrainBoundsRect(contentView.bounds).origin)
        }
    }

    override func smartMagnify(with event: NSEvent) {
        if magnification > 1.01 {
            NSAnimationContext.runAnimationGroup { _ in animator().magnification = 1 }
            return
        }
        let at = imageView.convert(event.locationInWindow, from: nil)
        let pixels = Double(imageView.image?.representations.first?.pixelsWide ?? 0)
        let actual = pixels / (imageView.frame.width * (window?.backingScaleFactor ?? 1))
        NSAnimationContext.runAnimationGroup { _ in animator().setMagnification(min(max(actual, 2), maxMagnification), centeredAt: at) }
    }
}

final class PanImageView: NSImageView {
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let s = enclosingScrollView as? ZoomScroll { s.doubleClick() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = enclosingScrollView, s.magnification > 1 else { return }
        let clip = s.contentView
        var r = clip.bounds
        r.origin.x -= event.deltaX / s.magnification
        r.origin.y += event.deltaY / s.magnification
        clip.setBoundsOrigin(clip.constrainBoundsRect(r).origin)
        s.reflectScrolledClipView(clip)
    }
}

/// Keeps the picture centred while it is smaller than the view.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return r }
        if r.width > doc.frame.width { r.origin.x = (doc.frame.width - r.width) / 2 }
        if r.height > doc.frame.height { r.origin.y = (doc.frame.height - r.height) / 2 }
        return r
    }
}
