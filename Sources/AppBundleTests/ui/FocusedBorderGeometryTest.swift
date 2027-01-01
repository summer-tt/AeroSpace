@testable import AppBundle
import AppKit
import QuartzCore
import Testing

struct FocusedBorderGeometryTest {
    @Test func panelExpandsOutwardByWidthInAppKitCoordinates() {
        let windowFrame = CGRect(x: 100, y: 200, width: 800, height: 600)
        let geometry = FocusedBorderGeometry(windowFrame: windowFrame, width: 3)
        #expect(geometry.panelFrame == CGRect(x: 97, y: 197, width: 806, height: 606))
        #expect(geometry.lineWidth == 3)
    }

    @Test func strokeCenterlineIsHalfWidthOutsideWindowEdge() {
        let windowFrame = CGRect(x: 50.5, y: 80.25, width: 640, height: 480)
        for width in [1, 2, 3, 4, 7, 16, 32] {
            let geometry = FocusedBorderGeometry(windowFrame: windowFrame, width: width)
            let half = CGFloat(width) / 2

            // Stroke rectangle in screen coordinates is windowFrame expanded by width / 2.
            let screenStrokeRect = CGRect(
                x: geometry.panelFrame.minX + geometry.strokeRect.minX,
                y: geometry.panelFrame.minY + geometry.strokeRect.minY,
                width: geometry.strokeRect.width,
                height: geometry.strokeRect.height,
            )
            #expect(screenStrokeRect == windowFrame.insetBy(dx: -half, dy: -half))

            // The stroke fills exactly the space between the window and panel edges.
            #expect(screenStrokeRect.insetBy(dx: half, dy: half) == windowFrame)
            #expect(screenStrokeRect.insetBy(dx: -half, dy: -half) == geometry.panelFrame)

            // Path stays concentric with the window and fits inside the panel.
            #expect(screenStrokeRect.midX == windowFrame.midX)
            #expect(screenStrokeRect.midY == windowFrame.midY)
            #expect(geometry.strokeRect.minX >= 0)
            #expect(geometry.strokeRect.minY >= 0)
            #expect(geometry.strokeRect.maxX <= geometry.panelFrame.width)
            #expect(geometry.strokeRect.maxY <= geometry.panelFrame.height)
        }
    }

    @Test func innerCornerRadiusIsTwelvePointsForEveryWidth() {
        let windowFrame = CGRect(x: 0, y: 0, width: 300, height: 200)
        for width in [1, 2, 3, 5, 12, 32] {
            let geometry = FocusedBorderGeometry(windowFrame: windowFrame, width: width)
            #expect(geometry.cornerRadius - geometry.lineWidth / 2 == 12)
            #expect(geometry.cornerRadius > 0)
        }
    }

    @Test func fractionalWindowOriginsAndSizesKeepExactExpansion() {
        let windowFrame = CGRect(x: 123.5, y: 456.25, width: 789.75, height: 321.5)
        for width in [1, 3, 5] {
            let geometry = FocusedBorderGeometry(windowFrame: windowFrame, width: width)
            #expect(geometry.panelFrame == windowFrame.insetBy(dx: -CGFloat(width), dy: -CGFloat(width)))
            #expect(abs(geometry.strokeRect.width - (windowFrame.width + CGFloat(width))) < 1e-9)
            #expect(abs(geometry.strokeRect.height - (windowFrame.height + CGFloat(width))) < 1e-9)
        }
    }

    @Test func smallWindowsDoNotProduceNegativeStrokeSizes() {
        let windowFrame = CGRect(x: -20, y: -10, width: 2, height: 3)
        let geometry = FocusedBorderGeometry(windowFrame: windowFrame, width: 32)
        #expect(geometry.panelFrame == CGRect(x: -52, y: -42, width: 66, height: 67))
        #expect(geometry.strokeRect.width >= 0)
        #expect(geometry.strokeRect.height >= 0)
    }
}

private final class RecordingCALayer: CALayer {
    private var storedAnimations: [String: CAAnimation] = [:]
    private(set) var addedKeys: [String] = []
    private(set) var removedKeys: [String] = []

    override func add(_ anim: CAAnimation, forKey key: String?) {
        if let key {
            addedKeys.append(key)
            storedAnimations[key] = anim
        }
        super.add(anim, forKey: key)
    }

    override func removeAnimation(forKey key: String) {
        removedKeys.append(key)
        storedAnimations.removeValue(forKey: key)
        super.removeAnimation(forKey: key)
    }

    override func animation(forKey key: String) -> CAAnimation? {
        storedAnimations[key]
    }
}

private func timingControlPoints(of function: CAMediaTimingFunction) -> [[Float]] {
    var firstControlPoint = [Float](repeating: 0, count: 2)
    var secondControlPoint = [Float](repeating: 0, count: 2)
    unsafe function.getControlPoint(at: 1, values: &firstControlPoint)
    unsafe function.getControlPoint(at: 2, values: &secondControlPoint)
    return [firstControlPoint, secondControlPoint]
}

@MainActor
struct FocusedBorderPanelFadeTest {
    @Test func fadeInAnimationOnlyAnimatesLayerOpacity() throws {
        let animation = FocusedBorderFadeController.makeFadeInAnimation()
        #expect(animation.keyPath == "opacity")
        #expect(animation.duration == 0.1)
        #expect((animation.fromValue as? NSNumber)?.floatValue == 0)
        #expect((animation.toValue as? NSNumber)?.floatValue == 1)
        let timingFunction = try #require(animation.timingFunction)
        let easeOut = CAMediaTimingFunction(name: .easeOut)
        #expect(timingControlPoints(of: timingFunction) == timingControlPoints(of: easeOut))
    }

    @Test func fadeInPreparesTransparentLayerThenAnimatesToOpaque() throws {
        let layer = RecordingCALayer()
        let fade = FocusedBorderFadeController(layer: layer)

        #expect(fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        #expect(layer.opacity == 0)
        #expect(layer.addedKeys.isEmpty)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
        #expect(fade.targetWindowNumber == 10)

        fade.startFadeIn()
        #expect(layer.opacity == 1)
        #expect(layer.addedKeys == [FocusedBorderFadeController.animationKey])
        let animation = try #require(
            layer.animation(forKey: FocusedBorderFadeController.animationKey) as? CABasicAnimation,
        )
        #expect(animation.keyPath == "opacity")
        #expect(animation.duration == 0.1)
    }

    @Test func reduceMotionShowsBorderImmediatelyWithoutFade() {
        let layer = RecordingCALayer()
        let fade = FocusedBorderFadeController(layer: layer)
        #expect(!fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: true))
        #expect(layer.opacity == 1)
        #expect(layer.addedKeys.isEmpty)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
        #expect(fade.targetWindowNumber == 10)
    }

    @Test func ordinaryShowDoesNotStartFade() {
        let layer = RecordingCALayer()
        let fade = FocusedBorderFadeController(layer: layer)
        #expect(!fade.prepareShow(windowNumber: 10, fadeIn: false, reduceMotion: false))
        #expect(layer.opacity == 1)
        #expect(layer.addedKeys.isEmpty)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
        #expect(fade.targetWindowNumber == 10)
    }

    @Test func ordinaryShowFollowedByFadeRequestForSameWindowDoesNotFade() {
        let layer = RecordingCALayer()
        let fade = FocusedBorderFadeController(layer: layer)
        #expect(!fade.prepareShow(windowNumber: 10, fadeIn: false, reduceMotion: false))
        #expect(!fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        #expect(layer.opacity == 1)
        #expect(layer.addedKeys.isEmpty)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
    }

    @Test func sameWindowGeometryUpdateKeepsRunningFadeIn() {
        let layer = RecordingCALayer()
        let fade = FocusedBorderFadeController(layer: layer)
        #expect(fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        fade.startFadeIn()
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) != nil)
        let addedBeforeUpdate = layer.addedKeys.count
        let removedBeforeUpdate = layer.removedKeys.count

        // Real geometry updates pass fadeIn == false for the same window.
        #expect(!fade.prepareShow(windowNumber: 10, fadeIn: false, reduceMotion: false))
        #expect(layer.opacity == 1)
        #expect(layer.addedKeys.count == addedBeforeUpdate)
        #expect(layer.removedKeys.count == removedBeforeUpdate)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) != nil)

        #expect(!fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        #expect(layer.opacity == 1)
        #expect(layer.addedKeys.count == addedBeforeUpdate)
        #expect(layer.removedKeys.count == removedBeforeUpdate)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) != nil)
    }

    @Test func sameWindowFadeRequestAfterAnimationCompletedDoesNotReplay() {
        let layer = RecordingCALayer()
        let fade = FocusedBorderFadeController(layer: layer)
        #expect(fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        fade.startFadeIn()
        layer.removeAnimation(forKey: FocusedBorderFadeController.animationKey)
        let addedBeforeUpdate = layer.addedKeys.count
        let removedBeforeUpdate = layer.removedKeys.count

        #expect(!fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        #expect(!fade.prepareShow(windowNumber: 10, fadeIn: false, reduceMotion: false))
        #expect(layer.opacity == 1)
        #expect(layer.addedKeys.count == addedBeforeUpdate)
        #expect(layer.removedKeys.count == removedBeforeUpdate)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
    }

    @Test func reduceMotionCancelsRunningFadeForSameWindow() {
        for fadeIn in [false, true] {
            let layer = RecordingCALayer()
            let fade = FocusedBorderFadeController(layer: layer)
            #expect(fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
            fade.startFadeIn()
            #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) != nil)
            let removedBeforeCancel = layer.removedKeys.count

            #expect(!fade.prepareShow(windowNumber: 10, fadeIn: fadeIn, reduceMotion: true))
            #expect(layer.opacity == 1)
            #expect(layer.removedKeys.count == removedBeforeCancel + 1)
            #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
            #expect(fade.targetWindowNumber == 10)
        }
    }

    @Test func fadeForAnotherWindowCancelsPreviousFadeAndStartsFresh() {
        let layer = RecordingCALayer()
        let fade = FocusedBorderFadeController(layer: layer)
        #expect(fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        fade.startFadeIn()
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) != nil)
        let removedBeforeSwitch = layer.removedKeys.count

        #expect(fade.prepareShow(windowNumber: 11, fadeIn: true, reduceMotion: false))
        #expect(layer.opacity == 0)
        #expect(layer.removedKeys.count == removedBeforeSwitch + 1)
        #expect(layer.addedKeys.count == 1)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
        #expect(fade.targetWindowNumber == 11)

        fade.startFadeIn()
        #expect(layer.opacity == 1)
        #expect(layer.addedKeys.count == 2)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) != nil)
    }

    @Test func ordinaryShowForAnotherWindowCancelsPreviousFade() {
        let layer = RecordingCALayer()
        let fade = FocusedBorderFadeController(layer: layer)
        #expect(fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        fade.startFadeIn()
        let removedBeforeSwitch = layer.removedKeys.count

        #expect(!fade.prepareShow(windowNumber: 11, fadeIn: false, reduceMotion: false))
        #expect(layer.opacity == 1)
        #expect(layer.removedKeys.count == removedBeforeSwitch + 1)
        #expect(layer.addedKeys.count == 1)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
        #expect(fade.targetWindowNumber == 11)
    }

    @Test func resetCancelsFadeResetsOpacityAndAllowsFadeForSameWindowAgain() {
        let layer = RecordingCALayer()
        let fade = FocusedBorderFadeController(layer: layer)
        #expect(fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        fade.startFadeIn()
        let addedBeforeReset = layer.addedKeys.count
        let removedBeforeReset = layer.removedKeys.count

        fade.reset()
        #expect(layer.opacity == 1)
        #expect(layer.removedKeys.count == removedBeforeReset + 1)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
        #expect(fade.targetWindowNumber == nil)

        fade.reset()
        #expect(layer.opacity == 1)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) == nil)
        #expect(fade.targetWindowNumber == nil)

        #expect(fade.prepareShow(windowNumber: 10, fadeIn: true, reduceMotion: false))
        #expect(layer.opacity == 0)
        fade.startFadeIn()
        #expect(layer.opacity == 1)
        #expect(layer.addedKeys.count == addedBeforeReset + 1)
        #expect(layer.animation(forKey: FocusedBorderFadeController.animationKey) != nil)
    }
}
