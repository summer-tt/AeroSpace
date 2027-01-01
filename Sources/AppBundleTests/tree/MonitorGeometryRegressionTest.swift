@testable import AppBundle
import AppKit
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct MonitorGeometryRegressionTest {
    init() { setUpWorkspacesForTests() }

    @Test func sameOriginRoundTripUpdatesGeometryIdentityAndLayout() async throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let monitor = try requireMonitor()
        assertMonitorInfo(monitor.info, equals: RegressionMonitorInfo(width: 1920, height: 1080, isMain: true))
        assertWorkspaceWidth(workspace, 1920)

        let small = RegressionMonitorInfo(id: 1, name: "Built-in Retina Display", width: 1728, height: 1117, visibleHeight: 1084, isMain: true)
        let large = RegressionMonitorInfo(id: 2, name: "Virtual 3440", width: 3440, height: 1410, visibleHeight: 1380, isMain: true)

        for expected in [small, large, small] {
            gcMonitors([expected])
            assertSoleMonitor(monitor)
            assertMonitorInfo(monitor.info, equals: expected)
            assertWorkspaceMonitor(workspace, is: monitor)
            assertWorkspaceWidth(workspace, expected.width)
            let frames = try await layoutFrames(workspace, [window])
            assertApproximatelyEquals(frames[0].width, expected.width, additionalMsg: "window width")
            assertApproximatelyEquals(frames[0].minX, expected.visibleRect.minX, additionalMsg: "frame.minX")
            assertApproximatelyEquals(frames[0].maxX, expected.visibleRect.maxX, additionalMsg: "frame.maxX")
            assertApproximatelyEquals(frames[0].minY, expected.visibleRect.minY, additionalMsg: "frame.minY")
            assertApproximatelyEquals(frames[0].maxY, expected.visibleRect.maxY - 1, additionalMsg: "frame.maxY")
        }
    }

    @Test func sameOriginScreenChangeUpdatesSnapshotFields() throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        let workspace = globalFocus.workspace
        let monitor = try requireMonitor()
        let updated = RegressionMonitorInfo(
            id: 2,
            name: "Built-in Retina Display",
            width: 1728,
            height: 1117,
            visibleX: 0,
            visibleY: 33,
            visibleWidth: 1728,
            visibleHeight: 1044,
            isMain: false,
        )

        gcMonitors([updated])

        assertSoleMonitor(monitor)
        assertMonitorInfo(monitor.info, equals: updated)
        assertWorkspaceMonitor(workspace, is: monitor)
        assertWorkspaceWidth(workspace, 1728)
        #expect(workspace.visibleRectPaddedByOuterGaps.topLeftY == 33)
        #expect(workspace.visibleRectPaddedByOuterGaps.height == 1044)
    }

    @Test func visibleRectOnlyChangeRetilesWindow() async throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let monitor = try requireMonitor()
        let docked = RegressionMonitorInfo(width: 1920, height: 1080, visibleY: 25, visibleHeight: 1000, isMain: true)

        gcMonitors([docked])

        assertSoleMonitor(monitor)
        assertMonitorInfo(monitor.info, equals: docked)
        assertWorkspaceMonitor(workspace, is: monitor)
        #expect(workspace.visibleRectPaddedByOuterGaps.minY == 25)
        #expect(workspace.visibleRectPaddedByOuterGaps.height == 1000)

        let frames = try await layoutFrames(workspace, [window])
        assertApproximatelyEquals(frames[0].minY, 25, additionalMsg: "frame.minY")
        assertApproximatelyEquals(frames[0].height, 999, additionalMsg: "frame.height")
        assertApproximatelyEquals(frames[0].maxY, 1024, additionalMsg: "frame.maxY")

        let restored = RegressionMonitorInfo(width: 1920, height: 1080, isMain: true)
        gcMonitors([restored])
        assertMonitorInfo(monitor.info, equals: restored)
        assertWorkspaceWidth(workspace, 1920)
    }

    @Test func dualDisplayToPlaceholderThenBuiltInAppliesFinalGeometry() async throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        let initialWorkspace = globalFocus.workspace
        let builtIn = RegressionMonitorInfo(id: 1, name: "Built-in Retina Display", width: 1728, height: 1117, visibleHeight: 1084, isMain: true)
        let external = RegressionMonitorInfo(id: 2, name: "External", x: 1728, width: 3440, height: 1410, visibleHeight: 1380, isMain: false)
        let placeholder = RegressionMonitorInfo(id: 1, name: "Placeholder", width: 1920, height: 1080, isMain: true)

        gcMonitors([builtIn, external])
        assertEquals(Monitor.all.count, 2)
        let mainMonitor = try requireMonitor()
        let externalMonitor = try requireMonitor(at: Point(x: 1728, y: 0))
        assertMonitorInfo(mainMonitor.info, equals: builtIn)
        assertMonitorInfo(externalMonitor.info, equals: external)

        let externalWorkspace = Workspace.getOrCreate(byName: "display-external")
        let externalWindow = TestWindow.new(id: 1, parent: externalWorkspace.rootTilingContainer)
        #expect(external.setVisibleWorkspace(externalWorkspace))
        assertWorkspaceMonitor(externalWorkspace, is: externalMonitor)
        assertWorkspaceWidth(externalWorkspace, 3440)

        let externalFrames = try await layoutFrames(externalWorkspace, [externalWindow])
        assertApproximatelyEquals(externalFrames[0].maxX, 5168, additionalMsg: "external frame.maxX")

        gcMonitors([placeholder])
        assertSoleMonitor(mainMonitor)
        assertWorkspaceMonitor(externalWorkspace, is: mainMonitor)
        assertWorkspaceMonitor(initialWorkspace, is: mainMonitor)
        assertWorkspaceWidth(externalWorkspace, 1920)

        gcMonitors([builtIn])
        assertSoleMonitor(mainMonitor)
        assertMonitorInfo(mainMonitor.info, equals: builtIn)
        assertWorkspaceMonitor(externalWorkspace, is: mainMonitor)
        assertWorkspaceMonitor(initialWorkspace, is: mainMonitor)
        assertWorkspaceWidth(externalWorkspace, 1728)

        let finalFrames = try await layoutFrames(externalWorkspace, [externalWindow])
        assertApproximatelyEquals(finalFrames[0].maxX, 1728, additionalMsg: "final frame.maxX")
    }

    @Test func sameCountDifferentOriginRefreshesMonitorAndWorkspace() async throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        let main = RegressionMonitorInfo(id: 1, name: "Built-in", width: 1728, height: 1117, visibleHeight: 1084, isMain: true)
        let external = RegressionMonitorInfo(id: 2, name: "External", x: 1728, width: 3440, height: 1410, visibleHeight: 1380, isMain: false)
        let movedExternal = RegressionMonitorInfo(id: 2, name: "External Moved", x: 2000, width: 3008, height: 1692, visibleHeight: 1662, isMain: false)

        gcMonitors([main, external])
        assertEquals(Monitor.all.count, 2)
        let mainMonitor = try requireMonitor()
        let externalMonitor = try requireMonitor(at: Point(x: 1728, y: 0))
        let externalWorkspace = Workspace.getOrCreate(byName: "display-moved-external")
        let externalWindow = TestWindow.new(id: 1, parent: externalWorkspace.rootTilingContainer)
        #expect(external.setVisibleWorkspace(externalWorkspace))
        assertWorkspaceMonitor(externalWorkspace, is: externalMonitor)

        gcMonitors([main, movedExternal])
        assertEquals(Monitor.all.count, 2)
        assertTrue(Monitor.all.contains { $0 === mainMonitor })
        assertTrue(Monitor.all.contains { $0 === externalMonitor })
        assertTrue(!Monitor.all.contains(where: { $0.info.rect.topLeftCorner == Point(x: 1728, y: 0) }))
        assertMonitorInfo(externalMonitor.info, equals: movedExternal)
        assertWorkspaceMonitor(externalWorkspace, is: externalMonitor)
        assertWorkspaceWidth(externalWorkspace, 3008)

        let frames = try await layoutFrames(externalWorkspace, [externalWindow])
        assertApproximatelyEquals(frames[0].maxX, 5008, additionalMsg: "moved frame.maxX")
    }

    @Test func hiddenWorkspaceKeepsMonitorAssociationWhenGeometryChanges() throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        let visibleWorkspace = globalFocus.workspace
        let hiddenWorkspace = Workspace.getOrCreate(byName: "display-hidden")
        let hiddenWindow = TestWindow.new(id: 1, parent: hiddenWorkspace.rootTilingContainer)
        assertTrue(!hiddenWorkspace.isVisible)

        let monitor = try requireMonitor()
        assertWorkspaceMonitor(visibleWorkspace, is: monitor)
        assertWorkspaceMonitor(hiddenWorkspace, is: monitor)

        let resized = RegressionMonitorInfo(width: 1728, height: 1117, visibleHeight: 1084, isMain: true)
        gcMonitors([resized])

        assertSoleMonitor(monitor)
        assertTrue(!hiddenWorkspace.isVisible)
        assertWorkspaceMonitor(visibleWorkspace, is: monitor)
        assertWorkspaceMonitor(hiddenWorkspace, is: monitor)
        assertMonitorInfo(hiddenWorkspace.workspaceMonitorInfo, equals: resized)
        #expect(hiddenWorkspace.workspaceMonitorInfo.visibleRect.bottomRightCorner == Point(x: 1728, y: 1084))
        assertWorkspaceWidth(hiddenWorkspace, 1728)
        assertTrue(hiddenWindow.parent != nil)
        assertTrue(hiddenWindow.nodeMonitorInfo?.rect.width == 1728)
    }

    @Test func emptyScreenListKeepsLastKnownMonitorAndRecovers() throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        let workspace = globalFocus.workspace
        _ = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let mounted = RegressionMonitorInfo(id: 1, name: "Mounted", width: 1728, height: 1117, visibleHeight: 1084, isMain: true)

        gcMonitors([mounted])
        let monitor = try requireMonitor()
        assertSoleMonitor(monitor)
        assertMonitorInfo(monitor.info, equals: mounted)

        let nextMonitorLists: [[RegressionMonitorInfo]] = [[], [mounted]]
        for monitors in nextMonitorLists {
            gcMonitors(monitors)
            assertSoleMonitor(monitor)
            assertMonitorInfo(monitor.info, equals: mounted)
            assertWorkspaceMonitor(workspace, is: monitor)
            assertWorkspaceWidth(workspace, 1728)
        }
    }

    @Test func unknownMonitorOriginFallsBackToClosestKnownMonitor() throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        let main = RegressionMonitorInfo(id: 1, name: "Built-in", width: 1728, height: 1117, visibleHeight: 1084, isMain: true)
        let external = RegressionMonitorInfo(id: 2, name: "External", x: 1728, width: 3440, height: 1410, visibleHeight: 1380, isMain: false)
        let updatedMain = RegressionMonitorInfo(id: 1, name: "Built-in Resized", width: 1600, height: 1000, visibleHeight: 970, isMain: true)

        gcMonitors([main, external])
        let mainMonitor = try requireMonitor()
        assertEquals(Monitor.all.count, 2)

        gcMonitors([updatedMain, external])
        assertMonitorInfo(mainMonitor.info, equals: updatedMain)

        let stray = RegressionMonitorInfo(id: 3, name: "Stray", x: 1800, y: 0, width: 1000, height: 800, isMain: false)
        let resolved = stray.toMonitorOrRearrangeMonitors()
        assertTrue(Monitor.all.contains { $0 === resolved })
        let closest = try #require(Monitor.all.minBy { ($0.info.rect.topLeftCorner - stray.rect.topLeftCorner).vectorLength })
        assertTrue(resolved === closest)
    }

    @Test func reconnectAndDuplicateScreenListsKeepMonitorsInSync() throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        let builtIn = RegressionMonitorInfo(id: 1, name: "Built-in", width: 1728, height: 1117, visibleHeight: 1084, isMain: true)
        let external = RegressionMonitorInfo(id: 2, name: "External", x: 1728, width: 3440, height: 1410, visibleHeight: 1380, isMain: false)
        let resizedExternal = RegressionMonitorInfo(id: 2, name: "External Resized", x: 1728, width: 3008, height: 1692, visibleHeight: 1662, isMain: false)

        gcMonitors([builtIn, external])
        assertEquals(Monitor.all.count, 2)
        let mainMonitor = try requireMonitor()
        let externalMonitor = try requireMonitor(at: Point(x: 1728, y: 0))
        let externalWorkspace = Workspace.getOrCreate(byName: "display-reconnect")
        _ = TestWindow.new(id: 1, parent: externalWorkspace.rootTilingContainer)
        #expect(external.setVisibleWorkspace(externalWorkspace))

        for _ in 0 ..< 3 { gcMonitors([builtIn, external]) }
        assertEquals(Monitor.all.count, 2)
        assertTrue(Monitor.all.contains { $0 === mainMonitor })
        assertTrue(Monitor.all.contains { $0 === externalMonitor })
        assertWorkspaceMonitor(externalWorkspace, is: externalMonitor)
        assertMonitorInfo(externalMonitor.info, equals: external)

        gcMonitors([builtIn])
        gcMonitors([builtIn])
        assertSoleMonitor(mainMonitor)
        assertMonitorInfo(mainMonitor.info, equals: builtIn)
        assertWorkspaceMonitor(externalWorkspace, is: mainMonitor)
        assertWorkspaceWidth(externalWorkspace, 1728)

        gcMonitors([builtIn, external])
        gcMonitors([builtIn, external])
        assertEquals(Monitor.all.count, 2)
        assertTrue(Monitor.all.contains { $0 === mainMonitor })
        let reconnectedExternal = try requireMonitor(at: Point(x: 1728, y: 0))
        assertWorkspaceMonitor(externalWorkspace, is: mainMonitor)
        #expect(external.setVisibleWorkspace(externalWorkspace))

        for _ in 0 ..< 3 { gcMonitors([builtIn, external]) }
        assertEquals(Monitor.all.count, 2)
        assertWorkspaceMonitor(externalWorkspace, is: reconnectedExternal)
        assertMonitorInfo(reconnectedExternal.info, equals: external)

        gcMonitors([builtIn, resizedExternal])
        assertEquals(Monitor.all.count, 2)
        assertMonitorInfo(reconnectedExternal.info, equals: resizedExternal)
        assertWorkspaceMonitor(externalWorkspace, is: reconnectedExternal)
        assertWorkspaceWidth(externalWorkspace, 3008)

        gcMonitors([builtIn, resizedExternal])
        assertEquals(Monitor.all.count, 2)
        assertTrue(Monitor.all.contains { $0 === reconnectedExternal })
        assertWorkspaceMonitor(externalWorkspace, is: reconnectedExternal)
    }

    @Test func externalMainToPlaceholderThenBuiltInKeepsTiledWindowsWithinFinalBounds() async throws {
        defer { setUpWorkspacesForTests() }
        defer { gcMonitors() }

        config.gaps.outer.left = .constant(8)
        config.gaps.outer.right = .constant(8)
        config.gaps.outer.top = .constant(8)
        config.gaps.outer.bottom = .constant(8)
        config.gaps.inner.horizontal = .constant(10)
        config.gaps.inner.vertical = .constant(10)

        let externalMain = RegressionMonitorInfo(id: 1, name: "External 2560", width: 2560, height: 1440, isMain: true)
        let builtInSecondary = RegressionMonitorInfo(id: 2, name: "Built-in Retina Display", x: 2560, width: 1512, height: 982, visibleY: 34, visibleHeight: 948, isMain: false)
        let placeholder = RegressionMonitorInfo(id: 1, name: "Placeholder", width: 2560, height: 1440, isMain: true)
        let builtInFinal = RegressionMonitorInfo(id: 1, name: "Built-in Retina Display", width: 1512, height: 982, visibleY: 34, visibleHeight: 948, isMain: true)

        let workspace = globalFocus.workspace
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let second = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)

        gcMonitors([externalMain, builtInSecondary])
        assertEquals(Monitor.all.count, 2)
        let mainMonitor = try requireMonitor()
        assertMonitorInfo(mainMonitor.info, equals: externalMain)

        let externalFrames = try await layoutFrames(workspace, [first, second])
        assertHorizontalTiles(externalFrames, in: workspace.visibleRectPaddedByOuterGaps, innerGap: 10)

        gcMonitors([placeholder])
        assertSoleMonitor(mainMonitor)
        assertMonitorInfo(mainMonitor.info, equals: placeholder)
        assertWorkspaceMonitor(workspace, is: mainMonitor)
        #expect(workspace.visibleRectPaddedByOuterGaps.width == 2544)

        gcMonitors([builtInFinal])
        assertSoleMonitor(mainMonitor)
        assertMonitorInfo(mainMonitor.info, equals: builtInFinal)
        assertWorkspaceMonitor(workspace, is: mainMonitor)
        #expect(workspace.visibleRectPaddedByOuterGaps.width == 1496)
        #expect(workspace.visibleRectPaddedByOuterGaps.height == 932)
        #expect(workspace.rootTilingContainer.hWeight == 1496)

        let available = workspace.visibleRectPaddedByOuterGaps
        let frames = try await layoutFrames(workspace, [first, second])
        assertHorizontalTiles(frames, in: available, innerGap: 10)
        assertApproximatelyEquals(frames[1].maxX, 1504, additionalMsg: "final right boundary")
        assertApproximatelyEquals(frames[0].minY, 42, additionalMsg: "final top boundary")
    }
}
