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
        defer { regressionRestoreMonitorState() }

        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let monitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 0, y: 0) })
        #expect(monitor.info.name == "Test Monitor")
        #expect(monitor.info.rect.width == 1920)
        #expect(workspace.rootTilingContainer.hWeight == 1920)

        let small = RegressionMonitorInfo(
            id: 1,
            name: "Built-in Retina Display",
            width: 1728,
            height: 1117,
            visibleHeight: 1084,
            isMain: true,
        )
        let large = RegressionMonitorInfo(
            id: 2,
            name: "Virtual 3440",
            width: 3440,
            height: 1410,
            visibleHeight: 1380,
            isMain: true,
        )

        for expected in [small, large, small] {
            gcMonitors([expected])

            #expect(Monitor.all.count == 1)
            #expect(Monitor.all.contains { $0 === monitor })
            #expect(monitor.info.name == expected.name)
            #expect(monitor.info.monitorAppKitNsScreenScreensId == expected.monitorAppKitNsScreenScreensId)
            #expect(monitor.info.isMain == expected.isMain)
            #expect(monitor.info.rect.topLeftX == expected.rect.topLeftX)
            #expect(monitor.info.rect.topLeftY == expected.rect.topLeftY)
            #expect(monitor.info.rect.width == expected.rect.width)
            #expect(monitor.info.rect.height == expected.rect.height)
            #expect(monitor.info.visibleRect.topLeftX == expected.visibleRect.topLeftX)
            #expect(monitor.info.visibleRect.topLeftY == expected.visibleRect.topLeftY)
            #expect(monitor.info.visibleRect.width == expected.visibleRect.width)
            #expect(monitor.info.visibleRect.height == expected.visibleRect.height)
            #expect(workspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === monitor)
            #expect(workspace.rootTilingContainer.hWeight == expected.rect.width)

            try await workspace.layoutWorkspace()
            let frame = try #require(window.lastAppliedLayoutPhysicalRect)
            #expect(frame.width > 0)
            #expect(abs(frame.minX - expected.visibleRect.minX) < 0.001)
            #expect(abs(frame.maxX - expected.visibleRect.maxX) < 0.001)
            #expect(abs(frame.minY - expected.visibleRect.minY) < 0.001)
            #expect(abs(frame.maxY - (expected.visibleRect.maxY - 1)) < 0.001)
        }
    }

    @Test func sameOriginScreenChangeUpdatesSnapshotFields() throws {
        defer { setUpWorkspacesForTests() }
        defer { regressionRestoreMonitorState() }

        let workspace = globalFocus.workspace
        let monitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 0, y: 0) })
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

        #expect(Monitor.all.count == 1)
        #expect(Monitor.all.contains { $0 === monitor })
        #expect(monitor.info.name == "Built-in Retina Display")
        #expect(monitor.info.monitorAppKitNsScreenScreensId == 2)
        #expect(monitor.info.isMain == false)
        #expect(monitor.info.width == 1728)
        #expect(monitor.info.height == 1117)
        #expect(monitor.info.rect.topLeftX == 0)
        #expect(monitor.info.rect.topLeftY == 0)
        #expect(monitor.info.visibleRect.topLeftX == 0)
        #expect(monitor.info.visibleRect.topLeftY == 33)
        #expect(monitor.info.visibleRect.width == 1728)
        #expect(monitor.info.visibleRect.height == 1044)
        #expect(workspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === monitor)
        #expect(workspace.workspaceMonitorInfo.rect.width == 1728)
        #expect(workspace.visibleRectPaddedByOuterGaps.topLeftY == 33)
        #expect(workspace.visibleRectPaddedByOuterGaps.width == 1728)
        #expect(workspace.visibleRectPaddedByOuterGaps.height == 1044)
        #expect(workspace.rootTilingContainer.hWeight == 1728)
    }

    @Test func visibleRectOnlyChangeRetilesWindow() async throws {
        defer { setUpWorkspacesForTests() }
        defer { regressionRestoreMonitorState() }

        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let monitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 0, y: 0) })
        let docked = RegressionMonitorInfo(
            width: 1920,
            height: 1080,
            visibleY: 25,
            visibleHeight: 1000,
            isMain: true,
        )

        gcMonitors([docked])

        #expect(Monitor.all.count == 1)
        #expect(Monitor.all.contains { $0 === monitor })
        #expect(monitor.info.rect.width == 1920)
        #expect(monitor.info.rect.height == 1080)
        #expect(monitor.info.visibleRect.topLeftY == 25)
        #expect(monitor.info.visibleRect.height == 1000)
        #expect(workspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === monitor)
        #expect(workspace.visibleRectPaddedByOuterGaps.minY == 25)
        #expect(workspace.visibleRectPaddedByOuterGaps.height == 1000)

        try await workspace.layoutWorkspace()
        let frame = try #require(window.lastAppliedLayoutPhysicalRect)
        #expect(frame.minY == 25)
        #expect(abs(frame.height - 999) < 0.001)
        #expect(abs(frame.maxY - 1024) < 0.001)

        gcMonitors([regressionDefaultMonitor()])
        #expect(monitor.info.visibleRect.topLeftY == 0)
        #expect(monitor.info.visibleRect.height == 1080)
        #expect(workspace.rootTilingContainer.hWeight == 1920)
    }

    @Test func dualDisplayToPlaceholderThenBuiltInAppliesFinalGeometry() async throws {
        defer { setUpWorkspacesForTests() }
        defer { regressionRestoreMonitorState() }

        let initialWorkspace = globalFocus.workspace
        let builtIn = RegressionMonitorInfo(
            id: 1,
            name: "Built-in Retina Display",
            width: 1728,
            height: 1117,
            visibleHeight: 1084,
            isMain: true,
        )
        let external = RegressionMonitorInfo(
            id: 2,
            name: "External",
            x: 1728,
            width: 3440,
            height: 1410,
            visibleHeight: 1380,
            isMain: false,
        )
        let placeholder = RegressionMonitorInfo(
            id: 1,
            name: "Placeholder",
            width: 1920,
            height: 1080,
            isMain: true,
        )

        gcMonitors([builtIn, external])
        #expect(Monitor.all.count == 2)
        let mainMonitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 0, y: 0) })
        let externalMonitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 1728, y: 0) })
        #expect(mainMonitor.info.rect.width == 1728)
        #expect(externalMonitor.info.rect.width == 3440)

        let externalWorkspace = Workspace.getOrCreate(byName: "display-external")
        let externalWindow = TestWindow.new(id: 1, parent: externalWorkspace.rootTilingContainer)
        #expect(external.setVisibleWorkspace(externalWorkspace))
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === externalMonitor)
        #expect(externalWorkspace.workspaceMonitorInfo.rect.width == 3440)

        try await externalWorkspace.layoutWorkspace()
        var frame = try #require(externalWindow.lastAppliedLayoutPhysicalRect)
        #expect(abs(frame.maxX - 5168) < 0.001)

        gcMonitors([placeholder])
        #expect(Monitor.all.count == 1)
        #expect(Monitor.all.contains { $0 === mainMonitor })
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === mainMonitor)
        #expect(externalWorkspace.workspaceMonitorInfo.rect.width == 1920)
        #expect(initialWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === mainMonitor)
        #expect(externalWorkspace.rootTilingContainer.hWeight == 1920)

        gcMonitors([builtIn])
        #expect(Monitor.all.count == 1)
        #expect(Monitor.all.contains { $0 === mainMonitor })
        #expect(mainMonitor.info.name == "Built-in Retina Display")
        #expect(mainMonitor.info.rect.width == 1728)
        #expect(mainMonitor.info.visibleRect.height == 1084)
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === mainMonitor)
        #expect(initialWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === mainMonitor)
        #expect(externalWorkspace.workspaceMonitorInfo.rect.width == 1728)
        #expect(externalWorkspace.rootTilingContainer.hWeight == 1728)

        try await externalWorkspace.layoutWorkspace()
        frame = try #require(externalWindow.lastAppliedLayoutPhysicalRect)
        #expect(abs(frame.maxX - 1728) < 0.001)
    }

    @Test func sameCountDifferentOriginRefreshesMonitorAndWorkspace() async throws {
        defer { setUpWorkspacesForTests() }
        defer { regressionRestoreMonitorState() }

        let main = RegressionMonitorInfo(
            id: 1,
            name: "Built-in",
            width: 1728,
            height: 1117,
            visibleHeight: 1084,
            isMain: true,
        )
        let external = RegressionMonitorInfo(
            id: 2,
            name: "External",
            x: 1728,
            width: 3440,
            height: 1410,
            visibleHeight: 1380,
            isMain: false,
        )
        let movedExternal = RegressionMonitorInfo(
            id: 2,
            name: "External Moved",
            x: 2000,
            width: 3008,
            height: 1692,
            visibleHeight: 1662,
            isMain: false,
        )

        gcMonitors([main, external])
        #expect(Monitor.all.count == 2)
        let mainMonitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 0, y: 0) })
        let externalMonitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 1728, y: 0) })
        let externalWorkspace = Workspace.getOrCreate(byName: "display-moved-external")
        let externalWindow = TestWindow.new(id: 1, parent: externalWorkspace.rootTilingContainer)
        #expect(external.setVisibleWorkspace(externalWorkspace))
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === externalMonitor)

        gcMonitors([main, movedExternal])

        #expect(Monitor.all.count == 2)
        #expect(Monitor.all.contains { $0 === mainMonitor })
        #expect(Monitor.all.contains { $0 === externalMonitor })
        #expect(!Monitor.all.contains { $0.info.rect.topLeftCorner == Point(x: 1728, y: 0) })
        #expect(externalMonitor.info.name == "External Moved")
        #expect(externalMonitor.info.rect.topLeftX == 2000)
        #expect(externalMonitor.info.rect.width == 3008)
        #expect(externalMonitor.info.visibleRect.height == 1662)
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === externalMonitor)
        #expect(externalWorkspace.workspaceMonitorInfo.rect.topLeftX == 2000)
        #expect(externalWorkspace.rootTilingContainer.hWeight == 3008)

        try await externalWorkspace.layoutWorkspace()
        let frame = try #require(externalWindow.lastAppliedLayoutPhysicalRect)
        #expect(abs(frame.maxX - 5008) < 0.001)
    }

    @Test func hiddenWorkspaceKeepsMonitorAssociationWhenGeometryChanges() throws {
        defer { setUpWorkspacesForTests() }
        defer { regressionRestoreMonitorState() }

        let visibleWorkspace = globalFocus.workspace
        let hiddenWorkspace = Workspace.getOrCreate(byName: "display-hidden")
        let hiddenWindow = TestWindow.new(id: 1, parent: hiddenWorkspace.rootTilingContainer)
        #expect(!hiddenWorkspace.isVisible)

        let monitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 0, y: 0) })
        #expect(visibleWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === monitor)
        #expect(hiddenWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === monitor)

        let resized = RegressionMonitorInfo(
            width: 1728,
            height: 1117,
            visibleHeight: 1084,
            isMain: true,
        )
        gcMonitors([resized])

        #expect(Monitor.all.count == 1)
        #expect(Monitor.all.contains { $0 === monitor })
        #expect(!hiddenWorkspace.isVisible)
        #expect(visibleWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === monitor)
        #expect(hiddenWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === monitor)
        #expect(hiddenWorkspace.workspaceMonitorInfo.visibleRect.width == 1728)
        #expect(hiddenWorkspace.workspaceMonitorInfo.visibleRect.height == 1084)
        #expect(hiddenWorkspace.workspaceMonitorInfo.visibleRect.bottomRightCorner == Point(x: 1728, y: 1084))
        #expect(hiddenWorkspace.rootTilingContainer.hWeight == 1728)
        #expect(hiddenWindow.parent != nil)
        #expect(hiddenWindow.nodeMonitorInfo?.rect.width == 1728)
    }

    @Test func emptyScreenListKeepsLastKnownMonitorAndRecovers() throws {
        defer { setUpWorkspacesForTests() }
        defer { regressionRestoreMonitorState() }

        let workspace = globalFocus.workspace
        _ = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let mounted = RegressionMonitorInfo(
            id: 1,
            name: "Mounted",
            width: 1728,
            height: 1117,
            visibleHeight: 1084,
            isMain: true,
        )

        gcMonitors([mounted])
        let monitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 0, y: 0) })
        #expect(Monitor.all.count == 1)
        #expect(monitor.info.rect.width == 1728)
        // Stop before the old implementation's empty-list crash when the assertion above fails.
        try #require(monitor.info.rect.width == 1728)

        gcMonitors([])

        #expect(Monitor.all.count == 1)
        #expect(Monitor.all.contains { $0 === monitor })
        #expect(monitor.info.rect.width == 1728)
        #expect(monitor.info.visibleRect.height == 1084)
        #expect(workspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === monitor)
        #expect(workspace.rootTilingContainer.hWeight == 1728)

        gcMonitors([mounted])
        #expect(Monitor.all.count == 1)
        #expect(Monitor.all.contains { $0 === monitor })
        #expect(monitor.info.rect.width == 1728)
        #expect(workspace.rootTilingContainer.hWeight == 1728)
    }

    @Test func unknownMonitorOriginFallsBackToClosestKnownMonitor() throws {
        defer { setUpWorkspacesForTests() }
        defer { regressionRestoreMonitorState() }

        let main = RegressionMonitorInfo(
            id: 1,
            name: "Built-in",
            width: 1728,
            height: 1117,
            visibleHeight: 1084,
            isMain: true,
        )
        let external = RegressionMonitorInfo(
            id: 2,
            name: "External",
            x: 1728,
            width: 3440,
            height: 1410,
            visibleHeight: 1380,
            isMain: false,
        )
        let updatedMain = RegressionMonitorInfo(
            id: 1,
            name: "Built-in Resized",
            width: 1600,
            height: 1000,
            visibleHeight: 970,
            isMain: true,
        )

        gcMonitors([main, external])
        let mainMonitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 0, y: 0) })
        #expect(Monitor.all.count == 2)

        gcMonitors([updatedMain, external])
        #expect(mainMonitor.info.rect.width == 1600)
        // Stop before the old implementation's unbounded recursion when the assertion above fails.
        try #require(mainMonitor.info.rect.width == 1600)

        let stray = RegressionMonitorInfo(id: 3, name: "Stray", x: 1800, y: 0, width: 1000, height: 800, isMain: false)
        let resolved = stray.toMonitorOrRearrangeMonitors()
        #expect(Monitor.all.contains { $0 === resolved })
        let closest = try #require(Monitor.all.minBy { ($0.info.rect.topLeftCorner - stray.rect.topLeftCorner).vectorLength })
        #expect(resolved === closest)
    }

    @Test func reconnectAndDuplicateScreenListsKeepMonitorsInSync() throws {
        defer { setUpWorkspacesForTests() }
        defer { regressionRestoreMonitorState() }

        let builtIn = RegressionMonitorInfo(
            id: 1,
            name: "Built-in",
            width: 1728,
            height: 1117,
            visibleHeight: 1084,
            isMain: true,
        )
        let external = RegressionMonitorInfo(
            id: 2,
            name: "External",
            x: 1728,
            width: 3440,
            height: 1410,
            visibleHeight: 1380,
            isMain: false,
        )
        let resizedExternal = RegressionMonitorInfo(
            id: 2,
            name: "External Resized",
            x: 1728,
            width: 3008,
            height: 1692,
            visibleHeight: 1662,
            isMain: false,
        )

        gcMonitors([builtIn, external])
        #expect(Monitor.all.count == 2)
        let mainMonitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 0, y: 0) })
        let externalMonitor = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 1728, y: 0) })
        let externalWorkspace = Workspace.getOrCreate(byName: "display-reconnect")
        _ = TestWindow.new(id: 1, parent: externalWorkspace.rootTilingContainer)
        #expect(external.setVisibleWorkspace(externalWorkspace))

        for _ in 0 ..< 3 {
            gcMonitors([builtIn, external])
        }
        #expect(Monitor.all.count == 2)
        #expect(Monitor.all.contains { $0 === mainMonitor })
        #expect(Monitor.all.contains { $0 === externalMonitor })
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === externalMonitor)
        #expect(externalMonitor.info.rect.width == 3440)

        gcMonitors([builtIn])
        gcMonitors([builtIn])
        #expect(Monitor.all.count == 1)
        #expect(Monitor.all.contains { $0 === mainMonitor })
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === mainMonitor)
        #expect(externalWorkspace.rootTilingContainer.hWeight == 1728)
        #expect(mainMonitor.info.rect.width == 1728)

        gcMonitors([builtIn, external])
        gcMonitors([builtIn, external])
        #expect(Monitor.all.count == 2)
        #expect(Monitor.all.contains { $0 === mainMonitor })
        let reconnectedExternal = try #require(Monitor.all.first { $0.info.rect.topLeftCorner == Point(x: 1728, y: 0) })
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === mainMonitor)
        #expect(external.setVisibleWorkspace(externalWorkspace))

        for _ in 0 ..< 3 {
            gcMonitors([builtIn, external])
        }
        #expect(Monitor.all.count == 2)
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === reconnectedExternal)
        #expect(reconnectedExternal.info.rect.width == 3440)

        gcMonitors([builtIn, resizedExternal])
        #expect(Monitor.all.count == 2)
        #expect(reconnectedExternal.info.name == "External Resized")
        #expect(reconnectedExternal.info.rect.width == 3008)
        #expect(reconnectedExternal.info.visibleRect.height == 1662)
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === reconnectedExternal)
        #expect(externalWorkspace.workspaceMonitorInfo.rect.width == 3008)
        #expect(externalWorkspace.rootTilingContainer.hWeight == 3008)

        gcMonitors([builtIn, resizedExternal])
        #expect(Monitor.all.count == 2)
        #expect(Monitor.all.contains { $0 === reconnectedExternal })
        #expect(externalWorkspace.workspaceMonitorInfo.toMonitorOrRearrangeMonitors() === reconnectedExternal)
    }
}
