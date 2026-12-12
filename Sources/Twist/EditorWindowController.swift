import AppKit
import TwistCore
import UniformTypeIdentifiers

private extension NSToolbarItem.Identifier {
    static let saveAs = Self("saveAs")
    static let overwrite = Self("overwrite")
}

/// One window per image: open → twist → select → save.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation,
    CanvasViewDelegate {
    /// The fixed twist: 10° counter-clockwise, so the image leans to the left.
    nonisolated static let degrees = 10.0

    var onOpenRequest: (() -> Void)?
    var onDrop: (([URL]) -> Void)?
    var onClose: (() -> Void)?

    private(set) var url: URL?
    var isEmpty: Bool { source == nil }

    private let canvas = CanvasView()
    private var source: SourceImage?
    private var rotated: RotatedImage?
    private var generation = 0
    private var pendingSave: Bool?
    private var isSaving = false

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 440),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Twist"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = CanvasView.backdrop
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 460, height: 360)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        super.init(window: window)

        window.delegate = self
        let toolbar = NSToolbar(identifier: "Editor")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        canvas.delegate = self
        window.contentView = canvas
        updateChrome()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Loading

    func load(_ url: URL) {
        let source: SourceImage
        do { source = try SourceImage(url: url) } catch {
            showWindow(nil)
            present(error)
            return
        }
        generation += 1
        let generation = generation
        self.source = source
        self.url = url
        rotated = nil
        pendingSave = nil

        let geometry = Rotator.geometry(width: source.width, height: source.height, degrees: Self.degrees)
        let canvasSize = CGSize(width: geometry.canvasWidth, height: geometry.canvasHeight)
        let pixels = previewPixelSize(for: canvasSize)

        window?.title = url.lastPathComponent
        window?.representedURL = url
        updateChrome()
        resizeWindow(toFit: canvasSize)
        showWindow(nil)
        canvas.present(preview: source.makeThumbnail(maxPixelSize: pixels),
                       sourceSize: CGSize(width: source.width, height: source.height), canvasSize: canvasSize,
                       clockwiseRadians: geometry.radians, selection: geometry.largestInscribedRect)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Rotator.rotate(source, degrees: Self.degrees) }
            let preview = try? result.get().makePreview(maxPixelSize: pixels)
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                switch result {
                case .success(let image):
                    self.rotated = image
                    self.canvas.showRendered(preview)
                    if let overwrite = self.pendingSave {
                        self.pendingSave = nil
                        self.save(overwrite: overwrite)
                    }
                case .failure(let error):
                    self.reset()
                    self.present(error)
                }
            }
        }
    }

    private func reset() {
        source = nil
        rotated = nil
        url = nil
        window?.title = "Twist"
        window?.representedURL = nil
        window?.subtitle = ""
        canvas.showEmpty()
        updateChrome()
    }

    private func previewPixelSize(for size: CGSize) -> Int {
        let screen = window?.screen ?? NSScreen.main
        let points = max(screen?.frame.width ?? 1600, screen?.frame.height ?? 1000)
        return min(Int(points * (screen?.backingScaleFactor ?? 2)), Int(max(size.width, size.height)))
    }

    private func resizeWindow(toFit size: CGSize) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let chrome = window.frame.height - window.contentLayoutRect.height
        let margin: CGFloat = 72
        let scale = min((visible.width * 0.84 - margin) / size.width,
                        (visible.height * 0.86 - margin - chrome) / size.height, 1)
        let width = max(size.width * scale + margin, window.minSize.width)
        let height = max(size.height * scale + margin + chrome, window.minSize.height)
        let center = window.isVisible ? CGPoint(x: window.frame.midX, y: window.frame.midY)
                                      : CGPoint(x: visible.midX, y: visible.midY)
        var frame = NSRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - height)
        if window.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.3
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.24, 1)
                window.animator().setFrame(frame, display: true)
            }
        } else {
            window.setFrame(frame, display: false)
        }
    }

    // MARK: - Actions

    @objc func overwrite(_ sender: Any?) { save(overwrite: true) }
    @objc func saveAs(_ sender: Any?) { save(overwrite: false) }
    @objc func crop(_ sender: Any?) { canvas.setCropped(true) }
    @objc func undoCrop(_ sender: Any?) { canvas.setCropped(false) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(overwrite(_:)), #selector(saveAs(_:)): return source != nil && !isSaving
        case #selector(crop(_:)): return canvas.mode == .editing && !isSaving
        case #selector(undoCrop(_:)): return canvas.mode == .cropped && !isSaving
        default: return true
        }
    }

    private func save(overwrite: Bool) {
        guard let source, let url, let window, !isSaving, window.attachedSheet == nil else { return }
        guard let rotated else {
            pendingSave = overwrite
            return
        }
        let crop = canvas.selection

        if overwrite, Exporter.canWrite(source.type) {
            write { try Exporter.overwrite(rotated, crop: crop, source: source) }
            return
        }

        let type = Exporter.canWrite(source.type) ? source.type : UTType.png
        let ext = type == source.type ? url.pathExtension : (type.preferredFilenameExtension ?? "png")
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(url.deletingPathExtension().lastPathComponent)-twisted.\(ext)"
        panel.directoryURL = url.deletingLastPathComponent()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            self?.write { try Exporter.write(rotated, crop: crop, source: source, type: type, to: destination) }
        }
    }

    private func write(_ work: @escaping @Sendable () throws -> Void) {
        isSaving = true
        updateChrome()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try work() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSaving = false
                switch result {
                case .success: self.dismissAfterSaving()
                case .failure(let error):
                    self.updateChrome()
                    self.present(error)
                }
            }
        }
    }

    private func dismissAfterSaving() {
        guard let window else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            window.animator().alphaValue = 0
        } completionHandler: {
            window.close()
        }
    }

    private func present(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    private func updateChrome() {
        for item in window?.toolbar?.items ?? [] {
            item.isHidden = source == nil
            item.isEnabled = source != nil && !isSaving
        }
    }

    // MARK: - CanvasViewDelegate

    func canvasDidRequestOpen(_ canvas: CanvasView) { onOpenRequest?() }
    func canvas(_ canvas: CanvasView, didReceive urls: [URL]) { onDrop?(urls) }
    func canvasRequestsCrop(_ canvas: CanvasView) { crop(nil) }

    func canvasSelectionDidChange(_ canvas: CanvasView) {
        let s = canvas.selection
        window?.subtitle = "\(Int(s.width)) × \(Int(s.height))"
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        generation += 1
        onClose?()
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .saveAs, .overwrite]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.isBordered = true
        item.target = self
        item.autovalidates = false
        switch id {
        case .saveAs:
            item.title = "Save As…"
            item.label = "Save As"
            item.toolTip = "Save the cropped image as a new file (⇧⌘S)"
            item.action = #selector(saveAs(_:))
        case .overwrite:
            item.title = "Overwrite"
            item.label = "Overwrite"
            item.toolTip = "Replace the original with the cropped image (⌘S)"
            item.action = #selector(overwrite(_:))
            item.style = .prominent
            item.backgroundTintColor = .controlAccentColor
        default:
            return nil
        }
        item.isHidden = source == nil
        return item
    }
}
