import AppKit
import QuartzCore

@MainActor
protocol CanvasViewDelegate: AnyObject {
    func canvasDidRequestOpen(_ canvas: CanvasView)
    func canvas(_ canvas: CanvasView, didReceive urls: [URL])
    func canvasSelectionDidChange(_ canvas: CanvasView)
    func canvasRequestsCrop(_ canvas: CanvasView)
}

/// The whole editing surface: drop zone, the twisted image, and the crop selection.
final class CanvasView: NSView {
    enum Mode { case empty, editing, cropped }

    private struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2)
        static let top = Edges(rawValue: 4), bottom = Edges(rawValue: 8)
    }

    private enum Drag {
        case none
        case pending(anchor: CGPoint, viewStart: CGPoint)
        case new(anchor: CGPoint)
        case move(start: CGPoint, original: CGRect)
        case resize(edges: Edges, original: CGRect)
    }

    weak var delegate: CanvasViewDelegate?
    private(set) var mode: Mode = .empty
    /// The crop selection in canvas pixels (origin top-left).
    private(set) var selection: CGRect = .zero

    private var canvasSize: CGSize = .zero
    private var sourceSize: CGSize = .zero
    private var angle: CGFloat = 0
    private var isRendered = false
    private var pendingRendered: CGImage?
    private var twistEnds: CFTimeInterval = 0
    private var drag: Drag = .none

    private let root = CALayer()
    private let imageLayer = CALayer()
    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private let gridLayer = CAShapeLayer()
    private let dropLayer = CAShapeLayer()
    private let dropZone = DropZoneView()

    static let backdrop = NSColor(white: 0.09, alpha: 1)
    private static let dimColor = NSColor(white: 0, alpha: 0.55).cgColor
    private static let ease = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.24, 1)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Self.backdrop.cgColor
        layer?.addSublayer(root)

        imageLayer.allowsEdgeAntialiasing = true
        imageLayer.minificationFilter = .trilinear
        imageLayer.contentsGravity = .resize
        imageLayer.shadowColor = .black
        imageLayer.shadowOpacity = 0.5
        imageLayer.shadowRadius = 24
        imageLayer.shadowOffset = CGSize(width: 0, height: 8)

        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = Self.dimColor

        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor(white: 1, alpha: 0.9).cgColor
        borderLayer.lineWidth = 1

        handlesLayer.fillColor = NSColor.white.cgColor
        handlesLayer.shadowColor = .black
        handlesLayer.shadowOpacity = 0.4
        handlesLayer.shadowRadius = 2
        handlesLayer.shadowOffset = .zero

        gridLayer.fillColor = nil
        gridLayer.strokeColor = NSColor(white: 1, alpha: 0.45).cgColor
        gridLayer.lineWidth = 0.5
        gridLayer.opacity = 0

        dropLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
        dropLayer.strokeColor = NSColor.controlAccentColor.cgColor
        dropLayer.lineWidth = 3
        dropLayer.opacity = 0

        for l in [imageLayer, dimLayer, borderLayer, handlesLayer, gridLayer, dropLayer] { root.addSublayer(l) }
        setOverlayOpacity(0)

        dropZone.onClick = { [weak self] in
            guard let self else { return }
            self.delegate?.canvasDidRequestOpen(self)
        }
        addSubview(dropZone)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Presenting

    /// Shows the upright image, then twists it into place while the full-quality render happens in the background.
    func present(preview: CGImage?, sourceSize: CGSize, canvasSize: CGSize, clockwiseRadians: CGFloat, selection: CGRect) {
        mode = .editing
        self.sourceSize = sourceSize
        self.canvasSize = canvasSize
        self.angle = clockwiseRadians
        self.selection = selection
        isRendered = false
        pendingRendered = nil
        drag = .none

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            dropZone.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            if self?.mode != .empty { self?.dropZone.isHidden = true }
        }

        root.removeAllAnimations()
        for l in root.sublayers ?? [] { l.removeAllAnimations() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = preview
        imageLayer.opacity = 1
        dimLayer.fillColor = Self.dimColor
        layoutScene(animated: false)
        CATransaction.commit()

        let now = CACurrentMediaTime()
        let spin = CASpringAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = angle
        spin.mass = 1
        spin.stiffness = 140
        spin.damping = 17
        spin.duration = spin.settlingDuration
        spin.beginTime = now + 0.12
        spin.fillMode = .backwards
        imageLayer.add(spin, forKey: "twist")

        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0
        appear.toValue = 1
        appear.duration = 0.25
        imageLayer.add(appear, forKey: "appear")

        let settle = CASpringAnimation(keyPath: "transform.scale")
        settle.fromValue = 0.94
        settle.toValue = 1
        settle.stiffness = 140
        settle.damping = 17
        settle.duration = settle.settlingDuration
        imageLayer.add(settle, forKey: "settle")

        twistEnds = now + 0.12 + spin.settlingDuration * 0.6
        for l in [dimLayer, borderLayer, handlesLayer] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.beginTime = now + 0.45
            fade.duration = 0.35
            fade.fillMode = .backwards
            l.add(fade, forKey: "fade")
        }
        setOverlayOpacity(1)
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
        delegate?.canvasSelectionDidChange(self)
    }

    /// Swaps the on-screen preview for the full-quality render once the twist has settled.
    func showRendered(_ image: CGImage?) {
        let wait = twistEnds - CACurrentMediaTime()
        if wait > 0 {
            pendingRendered = image
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, let image = self.pendingRendered else { return }
                self.pendingRendered = nil
                self.showRendered(image)
            }
            return
        }
        imageLayer.removeAnimation(forKey: "twist")
        isRendered = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        layoutScene(animated: false)
        CATransaction.commit()
    }

    func showEmpty() {
        mode = .empty
        setOverlayOpacity(0)
        imageLayer.contents = nil
        dropZone.isHidden = false
        dropZone.alphaValue = 1
    }

    func setCropped(_ cropped: Bool) {
        guard mode != .empty, (mode == .cropped) != cropped else { return }
        mode = cropped ? .cropped : .editing
        drag = .none
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.5)
        CATransaction.setAnimationTimingFunction(Self.ease)
        dimLayer.fillColor = cropped ? Self.backdrop.cgColor : Self.dimColor
        for l in [borderLayer, handlesLayer] { l.opacity = cropped ? 0 : 1 }
        gridLayer.opacity = 0
        layoutScene(animated: true)
        CATransaction.commit()
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - Layout

    private var fit: (scale: CGFloat, origin: CGPoint) {
        let top = safeAreaInsets.top + 24
        let avail = NSRect(x: 36, y: top, width: bounds.width - 72, height: bounds.height - top - 36)
        let focus = mode == .cropped ? selection : CGRect(origin: .zero, size: canvasSize)
        guard focus.width > 0, focus.height > 0, avail.width > 0, avail.height > 0 else { return (1, .zero) }
        let scale = min(avail.width / focus.width, avail.height / focus.height, mode == .cropped ? 8 : 4)
        return (scale, CGPoint(x: avail.midX - focus.midX * scale, y: avail.midY - focus.midY * scale))
    }

    private func toView(_ r: CGRect) -> CGRect {
        let f = fit
        return CGRect(x: f.origin.x + r.minX * f.scale, y: f.origin.y + r.minY * f.scale,
                      width: r.width * f.scale, height: r.height * f.scale)
    }

    private func toCanvas(_ p: CGPoint) -> CGPoint {
        let f = fit
        return CGPoint(x: (p.x - f.origin.x) / f.scale, y: (p.y - f.origin.y) / f.scale)
    }

    override func layout() {
        super.layout()
        let top = safeAreaInsets.top + 8
        dropZone.frame = NSRect(x: 24, y: top, width: max(0, bounds.width - 48), height: max(0, bounds.height - top - 24))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = bounds
        root.isGeometryFlipped = !(layer?.contentsAreFlipped() ?? false)
        if mode != .empty { layoutScene(animated: false) }
        dropLayer.path = CGPath(roundedRect: bounds.insetBy(dx: 5, dy: 5), cornerWidth: 14, cornerHeight: 14, transform: nil)
        CATransaction.commit()
    }

    private func layoutScene(animated: Bool) {
        let f = fit
        let size = isRendered ? canvasSize : sourceSize
        imageLayer.bounds = CGRect(x: 0, y: 0, width: size.width * f.scale, height: size.height * f.scale)
        imageLayer.position = CGPoint(x: f.origin.x + canvasSize.width / 2 * f.scale,
                                      y: f.origin.y + canvasSize.height / 2 * f.scale)
        imageLayer.transform = isRendered ? CATransform3DIdentity : CATransform3DMakeRotation(angle, 0, 0, 1)
        imageLayer.shadowPath = CGPath(rect: imageLayer.bounds, transform: nil)
        imageLayer.shadowOpacity = isRendered ? 0 : 0.5
        updateOverlay(animated: animated)
    }

    private func updateOverlay(animated: Bool) {
        let r = toView(selection)
        let dim = CGMutablePath()
        dim.addRect(bounds.insetBy(dx: -2000, dy: -2000))
        dim.addRect(r)
        set(dimLayer, path: dim, animated: animated)
        set(borderLayer, path: CGPath(rect: r.insetBy(dx: -0.5, dy: -0.5), transform: nil), animated: animated)
        set(handlesLayer, path: handlesPath(r), animated: animated)
        let grid = CGMutablePath()
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
            grid.move(to: CGPoint(x: x, y: r.minY)); grid.addLine(to: CGPoint(x: x, y: r.maxY))
            grid.move(to: CGPoint(x: r.minX, y: y)); grid.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        set(gridLayer, path: grid, animated: animated)
    }

    private func handlesPath(_ r: CGRect) -> CGPath {
        let p = CGMutablePath()
        let t: CGFloat = 3, len = min(20, r.width / 2, r.height / 2) + t
        let o = r.insetBy(dx: -t, dy: -t)
        for (x, sx) in [(o.minX, 1.0), (o.maxX, -1.0)] {
            for (y, sy) in [(o.minY, 1.0), (o.maxY, -1.0)] {
                p.addRect(CGRect(x: x, y: y, width: len * sx, height: t).standardized)
                p.addRect(CGRect(x: x, y: y, width: t, height: len * sy).standardized)
            }
        }
        if r.width > 90 {
            p.addRect(CGRect(x: r.midX - 10, y: o.minY, width: 20, height: t))
            p.addRect(CGRect(x: r.midX - 10, y: r.maxY, width: 20, height: t))
        }
        if r.height > 90 {
            p.addRect(CGRect(x: o.minX, y: r.midY - 10, width: t, height: 20))
            p.addRect(CGRect(x: r.maxX, y: r.midY - 10, width: t, height: 20))
        }
        return p
    }

    private func set(_ layer: CAShapeLayer, path: CGPath, animated: Bool) {
        if animated {
            let a = CABasicAnimation(keyPath: "path")
            a.fromValue = layer.presentation()?.path ?? layer.path
            a.toValue = path
            a.duration = CATransaction.animationDuration()
            a.timingFunction = Self.ease
            layer.add(a, forKey: "path")
        }
        layer.path = path
    }

    private func setOverlayOpacity(_ value: Float) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [dimLayer, borderLayer, handlesLayer] { l.opacity = value }
        CATransaction.commit()
    }

    private func showGrid(_ visible: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(visible ? 0.12 : 0.3)
        gridLayer.opacity = visible ? 1 : 0
        CATransaction.commit()
    }

    // MARK: - Selecting

    private func edges(at p: CGPoint) -> Edges? {
        let r = toView(selection)
        let reach: CGFloat = 12
        guard r.insetBy(dx: -reach, dy: -reach).contains(p) else { return nil }
        var e: Edges = []
        if abs(p.x - r.minX) <= reach { e.insert(.left) } else if abs(p.x - r.maxX) <= reach { e.insert(.right) }
        if abs(p.y - r.minY) <= reach { e.insert(.top) } else if abs(p.y - r.maxY) <= reach { e.insert(.bottom) }
        return e
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), canvasSize.width).rounded(), y: min(max(p.y, 0), canvasSize.height).rounded())
    }

    override func mouseDown(with event: NSEvent) {
        guard mode == .editing else { return }
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, toView(selection).contains(p) {
            delegate?.canvasRequestsCrop(self)
            return
        }
        if let e = edges(at: p) {
            drag = e.isEmpty ? .move(start: toCanvas(p), original: selection) : .resize(edges: e, original: selection)
            if e.isEmpty { NSCursor.closedHand.set() }
            showGrid(true)
        } else {
            drag = .pending(anchor: clamped(toCanvas(p)), viewStart: p)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let v = convert(event.locationInWindow, from: nil)
        let p = toCanvas(v)
        var next = selection
        switch drag {
        case .none:
            return
        case .pending(let anchor, let start):
            guard hypot(v.x - start.x, v.y - start.y) > 3 else { return }
            drag = .new(anchor: anchor)
            showGrid(true)
            mouseDragged(with: event)
            return
        case .new(let anchor):
            let q = clamped(p)
            next = CGRect(x: min(anchor.x, q.x), y: min(anchor.y, q.y), width: abs(q.x - anchor.x), height: abs(q.y - anchor.y))
        case .move(let start, let original):
            let dx = (p.x - start.x).rounded(), dy = (p.y - start.y).rounded()
            next.origin.x = min(max(original.minX + dx, 0), canvasSize.width - original.width)
            next.origin.y = min(max(original.minY + dy, 0), canvasSize.height - original.height)
        case .resize(let e, let o):
            let q = clamped(p)
            var x0 = o.minX, x1 = o.maxX, y0 = o.minY, y1 = o.maxY
            if e.contains(.left) { x0 = q.x }
            if e.contains(.right) { x1 = q.x }
            if e.contains(.top) { y0 = q.y }
            if e.contains(.bottom) { y1 = q.y }
            next = CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
        }
        guard next.width >= 1, next.height >= 1 else { return }
        selection = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateOverlay(animated: false)
        CATransaction.commit()
        delegate?.canvasSelectionDidChange(self)
    }

    override func mouseUp(with event: NSEvent) {
        drag = .none
        showGrid(false)
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, mode == .cropped { setCropped(false); return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if mode == .cropped { setCropped(false) }
    }

    // MARK: - Cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) { updateCursor(at: convert(event.locationInWindow, from: nil)) }
    override func cursorUpdate(with event: NSEvent) { updateCursor(at: convert(event.locationInWindow, from: nil)) }

    private func updateCursor(at p: CGPoint) {
        guard mode == .editing, p.y > safeAreaInsets.top else { NSCursor.arrow.set(); return }
        guard let e = edges(at: p) else { NSCursor.crosshair.set(); return }
        let position: NSCursor.FrameResizePosition
        switch e {
        case [.top, .left]: position = .topLeft
        case [.top, .right]: position = .topRight
        case [.bottom, .left]: position = .bottomLeft
        case [.bottom, .right]: position = .bottomRight
        case .left: position = .left
        case .right: position = .right
        case .top: position = .top
        case .bottom: position = .bottom
        default: NSCursor.openHand.set(); return
        }
        NSCursor.frameResize(position: position, directions: .all).set()
    }

    // MARK: - Drop

    private func imageURLs(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true,
                                                                 .urlReadingContentsConformToTypes: ["public.image"]]) as? [URL]
        return urls ?? []
    }

    private func setDropHighlight(_ on: Bool) {
        if mode == .empty {
            dropZone.isHighlighted = on
        } else {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.15)
            dropLayer.opacity = on ? 1 : 0
            CATransaction.commit()
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !imageURLs(sender).isEmpty else { return [] }
        setDropHighlight(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        imageURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { setDropHighlight(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = imageURLs(sender)
        setDropHighlight(false)
        guard !urls.isEmpty else { return false }
        delegate?.canvas(self, didReceive: urls)
        return true
    }
}
