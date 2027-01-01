@testable import AppBundle
import AppKit
import Common
import Testing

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
func requireMonitor(at point: Point = Point(x: 0, y: 0)) throws -> Monitor {
    try #require(Monitor.all.first { $0.info.rect.topLeftCorner == point })
}

@MainActor
func assertApproximatelyEquals(
    _ actual: CGFloat,
    _ expected: CGFloat,
    accuracy: CGFloat = 0.001,
    additionalMsg: String? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
) {
    guard actual.isFinite, expected.isFinite, abs(actual - expected) <= accuracy else {
        failExpectedActual(expected, actual, additionalMsg: additionalMsg, sourceLocation: sourceLocation)
        return
    }
}

@MainActor
func assertMonitorInfo(_ actual: MonitorInfo, equals expected: RegressionMonitorInfo, sourceLocation: SourceLocation = #_sourceLocation) {
    assertEquals(actual.name, expected.name, additionalMsg: "name", sourceLocation: sourceLocation)
    assertEquals(actual.monitorAppKitNsScreenScreensId, expected.monitorAppKitNsScreenScreensId, additionalMsg: "monitorAppKitNsScreenScreensId", sourceLocation: sourceLocation)
    assertEquals(actual.isMain, expected.isMain, additionalMsg: "isMain", sourceLocation: sourceLocation)
    for (field, actualValue, expectedValue) in [
        ("width", actual.width, expected.width),
        ("height", actual.height, expected.height),
        ("rect.topLeftX", actual.rect.topLeftX, expected.rect.topLeftX),
        ("rect.topLeftY", actual.rect.topLeftY, expected.rect.topLeftY),
        ("rect.width", actual.rect.width, expected.rect.width),
        ("rect.height", actual.rect.height, expected.rect.height),
        ("visibleRect.topLeftX", actual.visibleRect.topLeftX, expected.visibleRect.topLeftX),
        ("visibleRect.topLeftY", actual.visibleRect.topLeftY, expected.visibleRect.topLeftY),
        ("visibleRect.width", actual.visibleRect.width, expected.visibleRect.width),
        ("visibleRect.height", actual.visibleRect.height, expected.visibleRect.height),
    ] {
        assertApproximatelyEquals(actualValue, expectedValue, additionalMsg: field, sourceLocation: sourceLocation)
    }
}

@MainActor
func assertSoleMonitor(_ monitor: Monitor, sourceLocation: SourceLocation = #_sourceLocation) {
    assertEquals(Monitor.all.count, 1, additionalMsg: "monitor count", sourceLocation: sourceLocation)
    assertTrue(Monitor.all.contains { $0 === monitor }, sourceLocation: sourceLocation)
}

@MainActor
func assertWorkspaceMonitor(_ workspace: Workspace, is monitor: Monitor, sourceLocation: SourceLocation = #_sourceLocation) {
    assertTrue(workspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === monitor, sourceLocation: sourceLocation)
}

@MainActor
func assertWorkspaceWidth(_ workspace: Workspace, _ expected: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) {
    assertEquals(workspace.workspaceMonitorInfo.rect.width, expected, additionalMsg: "workspace monitor width", sourceLocation: sourceLocation)
    assertEquals(workspace.rootTilingContainer.hWeight, expected, additionalMsg: "root tiling hWeight", sourceLocation: sourceLocation)
}

@MainActor
func layoutFrames(_ workspace: Workspace, _ windows: [TestWindow]) async throws -> [Rect] {
    try await workspace.layoutWorkspace()
    return try windows.map { try #require($0.lastAppliedLayoutPhysicalRect) }
}

@MainActor
func assertHorizontalTiles(
    _ frames: [Rect],
    in available: Rect,
    innerGap: CGFloat = 0,
    sourceLocation: SourceLocation = #_sourceLocation,
) {
    for frame in frames {
        assertTrue(frame.width > 0, sourceLocation: sourceLocation)
        assertTrue(frame.minX >= available.minX - 0.001, sourceLocation: sourceLocation)
        assertTrue(frame.maxX <= available.maxX + 0.001, sourceLocation: sourceLocation)
    }
    guard let first = frames.first, let last = frames.last else {
        Issue.record("Expected at least one tiled frame", sourceLocation: sourceLocation)
        return
    }
    assertApproximatelyEquals(first.minX, available.minX, additionalMsg: "first.minX", sourceLocation: sourceLocation)
    assertApproximatelyEquals(last.maxX, available.maxX, additionalMsg: "last.maxX", sourceLocation: sourceLocation)
    for i in 1 ..< frames.count {
        assertApproximatelyEquals(frames[i].minX - frames[i - 1].maxX, innerGap, additionalMsg: "gap[\(i)]", sourceLocation: sourceLocation)
    }
}
