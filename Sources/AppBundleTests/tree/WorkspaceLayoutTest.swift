@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WorkspaceLayoutTest {
    init() { setUpWorkspacesForTests() }

    private func installSettings(horizontal: Int = 16) {
        let result = parseConfig("""
            default-root-container-orientation = 'vertical'
            default-root-container-layout = 'accordion'
            gaps.outer.top = 3
            [workspace.'2']
            default-root-container-layout = 'tiles'
            default-root-container-orientation = 'horizontal'
            [workspace.'2'.gaps]
            inner.horizontal = \(horizontal)
            outer.left = 12
            outer.right = 12
            outer.top = 16
            outer.bottom = 24
            [workspace.'3']
            default-root-container-layout = 'accordion'
            """)
        assertEquals(result.errors, [])
        config = result.config
    }

    @Test func explicitLayoutWinsOverStartupHeuristicOnlyWhereConfigured() {
        defer { setUpWorkspacesForTests() }
        installSettings()
        let two = Workspace.getOrCreate(byName: "2")
        let three = Workspace.getOrCreate(byName: "3")
        let other = Workspace.getOrCreate(byName: "20")
        for id: OpaqueWindowId in [1, 2, 3, 4] {
            TestWindow.new(id: id, parent: two.rootTilingContainer)
        }
        TestWindow.new(id: 5, parent: three.rootTilingContainer)
        TestWindow.new(id: 6, parent: other.rootTilingContainer)
        #expect(other.rootTilingContainer.layout == .accordion)
        smartLayoutAtStartup(two)
        smartLayoutAtStartup(three)
        smartLayoutAtStartup(other)
        #expect(two.rootTilingContainer.layout == .tiles)
        #expect(two.rootTilingContainer.orientation == .h)
        #expect(three.rootTilingContainer.layout == .accordion)
        #expect(three.rootTilingContainer.orientation == .v)
        #expect(other.rootTilingContainer.layout == .tiles)
        #expect(other.rootTilingContainer.orientation == .v)
        #expect(other.resolvedGaps.outer.top == 3)
        #expect(other.resolvedGaps.inner.horizontal == 0)
    }

    @Test func layoutUsesTargetWorkspaceAndPreservesManualChanges() async throws {
        defer { setUpWorkspacesForTests() }
        installSettings()
        let two = Workspace.getOrCreate(byName: "2")
        let root = two.rootTilingContainer
        let left = TestWindow.new(id: 1, parent: root)
        let floating = TestWindow.new(id: 4, parent: two.floatingWindowsContainer)
        let screen = two.workspaceMonitorInfo.visibleRect
        let available = two.visibleRectPaddedByOuterGaps
        #expect(available.minX == screen.minX + 12)
        #expect(available.maxX == screen.maxX - 12)
        #expect(available.minY == screen.minY + 16)
        #expect(available.maxY == screen.maxY - 24)

        try await two.layoutWorkspace()
        let single = try #require(left.lastAppliedLayoutPhysicalRect)
        #expect(single.width == available.width)
        #expect(single.height == available.height - 1) // Native monitor alignment adjustment
        let middle = TestWindow.new(id: 2, parent: root)
        let right = TestWindow.new(id: 3, parent: root)
        // Start with equal weights after inserting siblings into the single-window tree.
        left.setWeight(.h, 1)
        try await two.layoutWorkspace()
        #expect(middle.focusWindow())
        await parseCommand("resize width +120").cmdOrDie.run(.defaultEnv, .emptyStdin)
        #expect(Workspace.getOrCreate(byName: "20").focusWorkspace())
        try await two.layoutWorkspace()
        let a = try #require(left.lastAppliedLayoutPhysicalRect)
        let b = try #require(middle.lastAppliedLayoutPhysicalRect)
        let c = try #require(right.lastAppliedLayoutPhysicalRect)
        #expect(a.minX == available.minX)
        #expect(abs(c.maxX - available.maxX) < 0.001)
        #expect(abs(b.minX - a.maxX - 16) < 0.001)
        #expect(abs(c.minX - b.maxX - 16) < 0.001)
        #expect(a.height == b.height && b.height == c.height)
        #expect(b.width > a.width && b.width > c.width)
        #expect(middle.frameWrites == 2)
        #expect(floating.frameWrites == 0)

        let weight = middle.hWeight
        installSettings(horizontal: 8)
        try await two.layoutWorkspace()
        let newLeft = try #require(left.lastAppliedLayoutPhysicalRect)
        let newMiddle = try #require(middle.lastAppliedLayoutPhysicalRect)
        #expect(abs(newMiddle.minX - newLeft.maxX - 8) < 0.001)
        #expect(abs(middle.hWeight - weight) < 0.001)
        right.closeAxWindow()
        try await two.layoutWorkspace()
        let remaining = try #require(middle.lastAppliedLayoutPhysicalRect)
        #expect(abs(remaining.maxX - available.maxX) < 0.001)
        root.layout = .accordion
        installSettings()
        #expect(two.rootTilingContainer.layout == .accordion)
        #expect(two.floatingWindows.contains(floating))
    }

    @Test func fullscreenRespectsNoOuterGaps() async throws {
        defer { setUpWorkspacesForTests() }
        installSettings()
        let two = Workspace.getOrCreate(byName: "2")
        let window = TestWindow.new(id: 1, parent: two.rootTilingContainer)
        window.markAsMostRecentChild()
        window.isFullscreen = true
        try await two.layoutWorkspace()
        let padded = try await window.getAxRect(.nonCancellable)
        #expect(padded?.size == two.visibleRectPaddedByOuterGaps.size)
        window.noOuterGapsInFullscreen = true
        try await two.layoutWorkspace()
        let full = try await window.getAxRect(.nonCancellable)
        #expect(full?.size == two.workspaceMonitorInfo.visibleRect.size)
    }

    @Test func detectionUsesWindowWorkspaceAndTitle() async throws {
        defer { setUpWorkspacesForTests() }
        let result = parseConfig("""
            [[on-window-detected]]
            if = 'test %{workspace} = 2 && test %{app-bundle-id} = bobko.AeroSpace.test-app && test %{window-title} ~= ^TestWindow'
            run = 'layout tiling'
            """)
        assertEquals(result.errors, [])
        let callback = try #require(result.config.onWindowDetected.first)
        let target = TestWindow.new(id: 1, parent: Workspace.getOrCreate(byName: "2").floatingWindowsContainer)
        let other = TestWindow.new(id: 2, parent: Workspace.getOrCreate(byName: "20").floatingWindowsContainer)
        assertEquals(await callback.matches(target), true)
        assertEquals(await callback.matches(other), false)
        #expect(target.titleReads == 1)
        #expect(other.titleReads == 0)
    }
}
