import AppKit
import QuartzCore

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

// Owns the fade-in policy and its cancellation. The panel sets the initial opacity before ordering
// the window on screen and starts the animation only after the window is ordered.
@MainActor
final class FocusedBorderFadeController {
    static let animationKey = "focused-border-fade-in"
    static let fadeInDuration: CFTimeInterval = 0.1

    let layer: CALayer
    private(set) var targetWindowNumber: Int?

    init(layer: CALayer) {
        self.layer = layer
    }

    // Returns true when the caller must start a new fade-in animation after ordering the panel.
    func prepareShow(windowNumber: Int, fadeIn: Bool, reduceMotion: Bool) -> Bool {
        let isSameWindow = targetWindowNumber == windowNumber
        targetWindowNumber = windowNumber
        if isSameWindow, !reduceMotion {
            // Geometry updates (fadeIn == false) and repeated fade requests keep any in-flight fade.
            return false
        }
        let startsFade = fadeIn && !reduceMotion
        withoutImplicitAnimations {
            layer.removeAnimation(forKey: Self.animationKey)
            layer.opacity = startsFade ? 0 : 1
        }
        return startsFade
    }

    func startFadeIn() {
        let animation = Self.makeFadeInAnimation()
        withoutImplicitAnimations {
            layer.opacity = 1
            layer.add(animation, forKey: Self.animationKey)
        }
    }

    func reset() {
        withoutImplicitAnimations {
            layer.removeAnimation(forKey: Self.animationKey)
            layer.opacity = 1
        }
        targetWindowNumber = nil
    }

    static func makeFadeInAnimation() -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = NSNumber(value: Float(0))
        animation.toValue = NSNumber(value: Float(1))
        animation.duration = fadeInDuration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return animation
    }

    // Explicit opacity changes must not create implicit animations that survive cancellation.
    private func withoutImplicitAnimations(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

@MainActor
final class FocusedBorderPanel: NSPanel {
    private let borderView = FocusedBorderView(frame: .zero)
    private var fadeController: FocusedBorderFadeController?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        borderView.wantsLayer = true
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

    func show(windowNumber: Int, frame: CGRect, style: FocusedBorderConfig, fadeIn: Bool = false) {
        guard windowNumber > 0, windowNumber != self.windowNumber, frame.width > 0, frame.height > 0 else {
            hideBorder()
            return
        }
        let fadeController = bindFadeController()
        let startsFade = fadeController?.prepareShow(
            windowNumber: windowNumber,
            fadeIn: fadeIn,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        ) ?? false
        let geometry = FocusedBorderGeometry(windowFrame: frame, width: style.width)
        borderView.update(geometry: geometry, rgb: style.rgb)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            setFrame(geometry.panelFrame, display: false)
        }
        order(.above, relativeTo: windowNumber)
        if startsFade {
            fadeController?.startFadeIn()
        }
    }

    func hideBorder() {
        if isVisible {
            orderOut(nil)
        }
        fadeController?.reset()
    }

    // The border view may not have a layer until it is attached to the window.
    private func bindFadeController() -> FocusedBorderFadeController? {
        guard let layer = borderView.layer else {
            fadeController = nil
            return nil
        }
        if let fadeController, fadeController.layer === layer {
            return fadeController
        }
        let controller = FocusedBorderFadeController(layer: layer)
        fadeController = controller
        return controller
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
