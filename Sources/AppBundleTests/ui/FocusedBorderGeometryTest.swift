@testable import AppBundle
import AppKit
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
