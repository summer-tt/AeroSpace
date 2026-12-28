import AppKit

private let borderInnerCornerRadius: CGFloat = 12

// Pure geometry shared by window placement and NSView drawing.
struct FocusedBorderGeometry: Equatable {
    // Panel rectangle in AppKit screen coordinates, expanded outward by width on every side.
    let panelFrame: CGRect
    // Stroke centerline rectangle in panel-local coordinates, inset width / 2 from panel edges.
    let strokeRect: CGRect
    let lineWidth: CGFloat
    // Centerline radius chosen so the inner edge of the stroke has a 12 pt radius.
    let cornerRadius: CGFloat

    init(windowFrame: CGRect, width: Int) {
        let lineWidth = CGFloat(width)
        self.lineWidth = lineWidth
        self.cornerRadius = borderInnerCornerRadius + lineWidth / 2
        let panelFrame = windowFrame.insetBy(dx: -lineWidth, dy: -lineWidth)
        self.panelFrame = panelFrame
        self.strokeRect = CGRect(
            x: lineWidth / 2,
            y: lineWidth / 2,
            width: max(0, panelFrame.width - lineWidth),
            height: max(0, panelFrame.height - lineWidth),
        )
    }
}

@MainActor
final class FocusedBorderPanel: NSPanel {
    private let borderView = FocusedBorderView(frame: .zero)
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        contentView = borderView
        level = .normal
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle, .transient]
    }

    func show(windowNumber: Int, frame: CGRect, style: FocusedBorderConfig) {
        guard windowNumber > 0, windowNumber != self.windowNumber, frame.width > 0, frame.height > 0 else {
            orderOut(nil)
            return
        }
        let geometry = FocusedBorderGeometry(windowFrame: frame, width: style.width)
        borderView.update(geometry: geometry, rgb: style.rgb)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            setFrame(geometry.panelFrame, display: false)
        }
        order(.above, relativeTo: windowNumber)
    }
}

@MainActor
private final class FocusedBorderView: NSView {
    private var geometry = FocusedBorderGeometry(windowFrame: .zero, width: 0)
    private var strokeColor = NSColor.clear

    override var isOpaque: Bool { false }

    func update(geometry: FocusedBorderGeometry, rgb: UInt32) {
        self.geometry = geometry
        strokeColor = NSColor(
            srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1,
        )
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        guard geometry.strokeRect.width > 0, geometry.strokeRect.height > 0 else { return }
        strokeColor.setStroke()
        let path = NSBezierPath(
            roundedRect: geometry.strokeRect,
            xRadius: geometry.cornerRadius,
            yRadius: geometry.cornerRadius,
        )
        path.lineWidth = geometry.lineWidth
        path.stroke()
    }
}
