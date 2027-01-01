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
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer, adaptiveWeight: 1)
        let second = TestWindow.new(id: 2, parent: workspace.rootTilingContainer, adaptiveWeight: 2)
        let third = TestWindow.new(id: 3, parent: workspace.rootTilingContainer, adaptiveWeight: 3)
        #expect(workspace.rootTilingContainer.orientation == .h)

        try await workspace.layoutWorkspace()

        // 1920 width, weight sum 6, equal delta 638: [639, 640, 641]
        #expect(abs(first.hWeight - 639) < 0.001)
        #expect(abs(second.hWeight - 640) < 0.001)
        #expect(abs(third.hWeight - 641) < 0.001)

        let r1 = try #require(first.lastAppliedLayoutPhysicalRect)
        let r2 = try #require(second.lastAppliedLayoutPhysicalRect)
        let r3 = try #require(third.lastAppliedLayoutPhysicalRect)
        #expect(abs(r1.minX - 0) < 0.001)
        #expect(abs(r1.maxX - 639) < 0.001)
        #expect(abs(r2.minX - 639) < 0.001)
        #expect(abs(r2.maxX - 1279) < 0.001)
        #expect(abs(r3.minX - 1279) < 0.001)
        #expect(abs(r3.maxX - 1920) < 0.001)
    }

    @Test func normalNegativeDeltaWithoutNonPositiveTileKeepsEqualDelta() async throws {
        defer { setUpWorkspacesForTests() }

        config.gaps.inner.horizontal = .constant(10)
        let workspace = Workspace.getOrCreate(byName: name)
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer, adaptiveWeight: 1500)
        let second = TestWindow.new(id: 2, parent: workspace.rootTilingContainer, adaptiveWeight: 500)

        try await workspace.layoutWorkspace()

        // 1920 - 2000 = -80, delta = -40: [1460, 460]. Both tiles stay well above the gap.
        #expect(abs(first.hWeight - 1460) < 0.001)
        #expect(abs(second.hWeight - 460) < 0.001)
        let r1 = try #require(first.lastAppliedLayoutPhysicalRect)
        let r2 = try #require(second.lastAppliedLayoutPhysicalRect)
        #expect(abs(r1.minX - 0) < 0.001)
        #expect(abs(r1.width - 1455) < 0.001)
        #expect(abs(r2.minX - 1465) < 0.001)
        #expect(abs(r2.width - 455) < 0.001)
        #expect(abs(r2.maxX - 1920) < 0.001)
    }

    @Test func extremeUnbalancedShrinkKeepsAllTilesPositiveAndBounded() async throws {
        defer { setUpWorkspacesForTests() }

        config.gaps.inner.horizontal = .constant(10)
        let workspace = Workspace.getOrCreate(byName: name)
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer, adaptiveWeight: 10_000)
        let second = TestWindow.new(id: 2, parent: workspace.rootTilingContainer, adaptiveWeight: 1)
        let available = workspace.visibleRectPaddedByOuterGaps
        #expect(available.width == 1920)

        try await workspace.layoutWorkspace()

        #expect(first.hWeight > 0)
        #expect(second.hWeight > 0)
        let r1 = try #require(first.lastAppliedLayoutPhysicalRect)
        let r2 = try #require(second.lastAppliedLayoutPhysicalRect)
        #expect(r1.width > 0)
        #expect(r2.width > 0)
        #expect(r1.minX >= available.minX - 0.001)
        #expect(r1.maxX <= available.maxX + 0.001)
        #expect(r2.minX >= available.minX - 0.001)
        #expect(r2.maxX <= available.maxX + 0.001)
        #expect(abs((r2.minX - r1.maxX) - 10) < 0.001)
        #expect(r1.width + r2.width + 10 <= available.width + 0.001)
    }

    @Test func orientationSwitchAfterWideTilesKeepsVerticalTilesPositive() async throws {
        defer { setUpWorkspacesForTests() }

        let workspace = Workspace.getOrCreate(byName: name)
        let root = workspace.rootTilingContainer
        let first = TestWindow.new(id: 1, parent: root, adaptiveWeight: 1560)
        let second = TestWindow.new(id: 2, parent: root, adaptiveWeight: 360)
        #expect(root.orientation == .h)

        root.changeOrientation(.v)
        try await workspace.layoutWorkspace()

        // Available height is 1080 - 1 = 1079, while the vertical weight sum is 1560 + 360 = 1920.
        #expect(first.vWeight > 0)
        #expect(second.vWeight > 0)
        let r1 = try #require(first.lastAppliedLayoutPhysicalRect)
        let r2 = try #require(second.lastAppliedLayoutPhysicalRect)
        #expect(r1.height > 0)
        #expect(r2.height > 0)
        #expect(r1.minY >= 0)
        #expect(abs(r1.maxY - r2.minY) < 0.001)
        #expect(r2.maxY <= 1080 + 0.001)
        #expect(r1.height + r2.height <= 1079 + 0.001)
    }
}
