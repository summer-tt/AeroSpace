@testable import AppBundle
import AppKit
import Common

struct RegressionMonitorInfo: MonitorInfo {
    let monitorAppKitNsScreenScreensId: Int
    let name: String
    let rect: Rect
    let visibleRect: Rect
    let isMain: Bool

    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }

    init(
        id: Int = 1,
        name: String = "Test Monitor",
        x: CGFloat = 0,
        y: CGFloat = 0,
        width: CGFloat,
        height: CGFloat,
        visibleX: CGFloat? = nil,
        visibleY: CGFloat? = nil,
        visibleWidth: CGFloat? = nil,
        visibleHeight: CGFloat? = nil,
        isMain: Bool? = nil,
    ) {
        self.monitorAppKitNsScreenScreensId = id
        self.name = name
        self.rect = Rect(topLeftX: x, topLeftY: y, width: width, height: height)
        self.visibleRect = Rect(
            topLeftX: visibleX ?? x,
            topLeftY: visibleY ?? y,
            width: visibleWidth ?? width,
            height: visibleHeight ?? height,
        )
        self.isMain = isMain ?? (x == 0 && y == 0)
    }
}

@MainActor
func regressionDefaultMonitor() -> RegressionMonitorInfo {
    RegressionMonitorInfo(width: 1920, height: 1080, isMain: true)
}

/// Restores the 1920x1080 unit-test monitor for tests that run afterwards.
///
/// The old implementation only rearranges monitors when the monitor count changes, so the
/// restore uses two calls with different counts. This also works for the fixed implementation.
@MainActor
func regressionRestoreMonitorState() {
    let fallback = regressionDefaultMonitor()
    let scratch = RegressionMonitorInfo(
        id: 99,
        name: "Restore Scratch",
        x: -10_000,
        y: -10_000,
        width: 100,
        height: 100,
        isMain: false,
    )
    gcMonitors([fallback, scratch])
    gcMonitors([fallback])
}
