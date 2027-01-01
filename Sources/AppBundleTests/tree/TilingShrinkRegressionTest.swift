@testable import AppBundle
import AppKit
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct TilingShrinkRegressionTest {
    init() { setUpWorkspacesForTests() }

    @Test func normalBalancedLayoutKeepsEqualDeltaDistribution() async throws {
        defer { setUpWorkspacesForTests() }

        let workspace = Workspace.getOrCreate(byName: name)
        let windows = [
            TestWindow.new(id: 1, parent: workspace.rootTilingContainer, adaptiveWeight: 1),
            TestWindow.new(id: 2, parent: workspace.rootTilingContainer, adaptiveWeight: 2),
            TestWindow.new(id: 3, parent: workspace.rootTilingContainer, adaptiveWeight: 3),
        ]
        #expect(workspace.rootTilingContainer.orientation == .h)

        let frames = try await layoutFrames(workspace, windows)

        // 1920 width, weight sum 6, equal delta 638: [639, 640, 641]
        let expectedWeights: [CGFloat] = [639, 640, 641]
        for (i, expected) in expectedWeights.enumerated() {
            assertApproximatelyEquals(windows[i].hWeight, expected, additionalMsg: "hWeight[\(i)]")
        }
        assertHorizontalTiles(frames, in: workspace.visibleRectPaddedByOuterGaps)
    }

    @Test func normalNegativeDeltaWithoutNonPositiveTileKeepsEqualDelta() async throws {
        defer { setUpWorkspacesForTests() }

        config.gaps.inner.horizontal = .constant(10)
        let workspace = Workspace.getOrCreate(byName: name)
        let windows = [
            TestWindow.new(id: 1, parent: workspace.rootTilingContainer, adaptiveWeight: 1500),
            TestWindow.new(id: 2, parent: workspace.rootTilingContainer, adaptiveWeight: 500),
        ]

        let frames = try await layoutFrames(workspace, windows)

        // 1920 - 2000 = -80, delta = -40: [1460, 460]. Both tiles stay well above the gap.
        let expectedWeights: [CGFloat] = [1460, 460]
        for (i, expected) in expectedWeights.enumerated() {
            assertApproximatelyEquals(windows[i].hWeight, expected, additionalMsg: "hWeight[\(i)]")
        }
        assertHorizontalTiles(frames, in: workspace.visibleRectPaddedByOuterGaps, innerGap: 10)
    }

    @Test func extremeUnbalancedShrinkKeepsAllTilesPositiveAndBounded() async throws {
        defer { setUpWorkspacesForTests() }

        config.gaps.inner.horizontal = .constant(10)
        let workspace = Workspace.getOrCreate(byName: name)
        let windows = [
            TestWindow.new(id: 1, parent: workspace.rootTilingContainer, adaptiveWeight: 10_000),
            TestWindow.new(id: 2, parent: workspace.rootTilingContainer, adaptiveWeight: 1),
        ]
        let available = workspace.visibleRectPaddedByOuterGaps
        #expect(available.width == 1920)

        let frames = try await layoutFrames(workspace, windows)

        for window in windows {
            assertTrue(window.hWeight > 0)
        }
        for frame in frames {
            assertTrue(frame.width > 0)
            assertTrue(frame.minX >= available.minX - 0.001)
            assertTrue(frame.maxX <= available.maxX + 0.001)
        }
        assertApproximatelyEquals(frames[1].minX - frames[0].maxX, 10, additionalMsg: "inner gap")
        assertTrue(frames[0].width + frames[1].width + 10 <= available.width + 0.001)
    }

    @Test func hugeInnerGapIsClampedSoTilesKeepAtLeastOnePointAndStayInBounds() async throws {
        defer { setUpWorkspacesForTests() }

        config.gaps.inner.horizontal = .constant(1200)
        let workspace = Workspace.getOrCreate(byName: name)
        let windows = [
            TestWindow.new(id: 1, parent: workspace.rootTilingContainer),
            TestWindow.new(id: 2, parent: workspace.rootTilingContainer),
            TestWindow.new(id: 3, parent: workspace.rootTilingContainer),
        ]
        let available = workspace.visibleRectPaddedByOuterGaps
        #expect(available.width == 1920)

        let frames = try await layoutFrames(workspace, windows)

        for frame in frames {
            assertTrue(frame.width >= 1 - 0.001)
            assertTrue(frame.minX >= available.minX - 0.001)
            assertTrue(frame.maxX <= available.maxX + 0.001)
        }
        let gaps = (1 ..< frames.count).map { frames[$0].minX - frames[$0 - 1].maxX }
        let maxGap = (available.width - CGFloat(windows.count)) / CGFloat(windows.count - 1)
        for gap in gaps {
            assertTrue(gap >= -0.001)
            assertTrue(gap <= maxGap + 0.001)
        }
    }

    @Test func tinyPositiveTileWeightDoesNotRoundToZeroWidth() async throws {
        defer { setUpWorkspacesForTests() }

        let workspace = Workspace.getOrCreate(byName: name)
        let windows = [
            TestWindow.new(id: 1, parent: workspace.rootTilingContainer, adaptiveWeight: 1919.75),
            TestWindow.new(id: 2, parent: workspace.rootTilingContainer, adaptiveWeight: 0.25),
        ]
        let available = workspace.visibleRectPaddedByOuterGaps
        let frames = try await layoutFrames(workspace, windows)

        for window in windows {
            assertTrue(window.hWeight > 0)
        }
        for frame in frames {
            assertTrue(frame.width > 0)
            assertTrue(frame.minX >= available.minX - 0.001)
            assertTrue(frame.maxX <= available.maxX + 0.001)
        }
        assertTrue(frames[1].width >= 1 - 0.001)
        assertApproximatelyEquals(frames[0].minX, available.minX, additionalMsg: "first.minX")
        assertApproximatelyEquals(frames[1].maxX, available.maxX, additionalMsg: "right boundary")
    }

    @Test func orientationSwitchAfterWideTilesKeepsVerticalTilesPositive() async throws {
        defer { setUpWorkspacesForTests() }

        let workspace = Workspace.getOrCreate(byName: name)
        let root = workspace.rootTilingContainer
        let windows = [
            TestWindow.new(id: 1, parent: root, adaptiveWeight: 1560),
            TestWindow.new(id: 2, parent: root, adaptiveWeight: 360),
        ]
        #expect(root.orientation == .h)

        root.changeOrientation(.v)
        let frames = try await layoutFrames(workspace, windows)

        // Available height is 1080 - 1 = 1079, while the vertical weight sum is 1560 + 360 = 1920.
        for window in windows {
            assertTrue(window.vWeight > 0)
        }
        for frame in frames {
            assertTrue(frame.height > 0)
            assertTrue(frame.minY >= 0)
            assertTrue(frame.maxY <= 1080 + 0.001)
        }
        assertApproximatelyEquals(frames[0].maxY, frames[1].minY, additionalMsg: "adjacent vertical frames")
        assertTrue(frames[0].height + frames[1].height <= 1079 + 0.001)
    }
}
