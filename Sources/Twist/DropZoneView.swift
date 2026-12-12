import AppKit
import QuartzCore

/// The invitation shown before an image is opened. Click to choose, or drop.
final class DropZoneView: NSView {
    var onClick: (() -> Void)?

    var isHighlighted = false {
        didSet { if isHighlighted != oldValue { updateAppearance(animated: true) } }
    }

    private var isHovered = false {
        didSet { if isHovered != oldValue { updateAppearance(animated: true) } }
    }

    private let border = CAShapeLayer()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "Drop an Image")
    private let subtitle = NSTextField(labelWithString: "or click to choose one")
    private let stack: NSStackView

    override init(frame: NSRect) {
        stack = NSStackView(views: [icon, title, subtitle])
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(border)
        border.lineWidth = 2
        border.lineDashPattern = [7, 6]
        border.lineCap = .round

        title.font = .systemFont(ofSize: 22, weight: .semibold)
        title.textColor = .labelColor
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor

        stack.orientation = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(18, after: icon)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel("Drop an image, or click to choose one")
        updateAppearance(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        border.frame = bounds
        border.path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 24, cornerHeight: 24, transform: nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    private func updateAppearance(animated: Bool) {
        let accent = NSColor.controlAccentColor
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.18)
        if isHighlighted {
            border.strokeColor = accent.cgColor
            border.fillColor = accent.withAlphaComponent(0.1).cgColor
            border.lineDashPattern = nil
        } else {
            border.strokeColor = NSColor(white: 1, alpha: isHovered ? 0.4 : 0.2).cgColor
            border.fillColor = NSColor(white: 1, alpha: isHovered ? 0.03 : 0).cgColor
            border.lineDashPattern = [7, 6]
        }
        CATransaction.commit()

        let color: NSColor = isHighlighted ? accent : .secondaryLabelColor
        let config = NSImage.SymbolConfiguration(pointSize: 56, weight: .light)
            .applying(.init(hierarchicalColor: color))
        icon.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
    }
}
