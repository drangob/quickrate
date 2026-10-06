import AppKit

/// Pinch zooms through NSScrollView's built-in magnification. A mouse wheel, or ⌘ plus a trackpad scroll,
/// zooms around the pointer; a plain trackpad scroll pans.
final class ZoomScrollView: NSScrollView {
    var onZoomChanged: (() -> Void)?
    private(set) var fitMagnification: CGFloat = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        contentView = CenteringClipView()
        backgroundColor = .black
        drawsBackground = true
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        allowsMagnification = true
        maxMagnification = 4
        NotificationCenter.default.addObserver(
            self, selector: #selector(liveMagnifyDidEnd), name: NSScrollView.didEndLiveMagnifyNotification, object: self
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isFitted: Bool {
        magnification <= fitMagnification * 1.001
    }

    /// Magnification at which one image pixel covers one screen pixel; the document view is sized in image pixels.
    var actualSizeMagnification: CGFloat {
        1 / (window?.backingScaleFactor ?? 2)
    }

    func updateFit(refit: Bool) {
        guard let document = documentView, document.bounds.width > 0, document.bounds.height > 0 else { return }
        let available = contentSize
        fitMagnification = min(available.width / document.bounds.width, available.height / document.bounds.height)
        minMagnification = fitMagnification
        if refit || magnification < fitMagnification {
            magnification = fitMagnification
        }
        onZoomChanged?()
    }

    func fit() {
        magnification = fitMagnification
        onZoomChanged?()
    }

    func zoom(to target: CGFloat, around documentPoint: NSPoint? = nil) {
        let clamped = min(max(target, minMagnification), maxMagnification)
        let visible = contentView.bounds
        setMagnification(clamped, centeredAt: documentPoint ?? NSPoint(x: visible.midX, y: visible.midY))
        onZoomChanged?()
    }

    func toggleZoom(at windowPoint: NSPoint) {
        guard let document = documentView else { return }
        let target = isFitted ? max(actualSizeMagnification, fitMagnification * 2) : fitMagnification
        zoom(to: target, around: document.convert(windowPoint, from: nil))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let wasFitted = isFitted
        super.setFrameSize(newSize)
        updateFit(refit: wasFitted)
    }

    override func scrollWheel(with event: NSEvent) {
        let isMouseWheel = !event.hasPreciseScrollingDeltas
        guard isMouseWheel || event.modifierFlags.contains(.command), let document = documentView else {
            super.scrollWheel(with: event)
            return
        }
        let deviceDelta = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        let steps = isMouseWheel ? min(max(deviceDelta, -5), 5) : deviceDelta / 20
        guard steps != 0 else { return }
        zoom(to: magnification * pow(1.15, steps), around: document.convert(event.locationInWindow, from: nil))
    }

    @objc private func liveMagnifyDidEnd(_ notification: Notification) {
        onZoomChanged?()
    }
}

/// Keeps the image centred when it's smaller than the window, instead of pinned to the bottom-left corner.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}

/// Draws the image as layer contents so the GPU does the scaling at every zoom level. The frame is always the
/// photo's full pixel size, whichever resolution image is currently set.
final class ImageCanvasView: NSView {
    var image: CGImage? {
        didSet { needsDisplay = true }
    }

    var onDoubleClick: ((NSEvent) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        layer.contents = image
        layer.contentsGravity = .resize
        layer.minificationFilter = .trilinear
        layer.magnificationFilter = .linear
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?(event) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        var origin = clip.bounds.origin
        origin.x -= event.deltaX / scrollView.magnification
        origin.y += event.deltaY / scrollView.magnification
        let constrained = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        clip.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(clip)
    }
}
