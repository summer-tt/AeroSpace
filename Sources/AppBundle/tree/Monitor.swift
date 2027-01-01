import AppKit
import Common

@MainActor private var pointToMonitor: [Point: Monitor] = [:]

final class Monitor: TreeNode, NonLeafTreeNodeObject {
    fileprivate var _info: MonitorInfo
    var info: MonitorInfo { _info }

    @MainActor fileprivate init(_ info: MonitorInfo) {
        self._info = info
        super.init(parent: NilTreeNode.instance, adaptiveWeight: 0, index: 0)
    }

    override func getWeight(_ targetOrientation: Orientation) -> CGFloat {
        // Reading a weight must not create a workspace during monitor rearrangement.
        let name = (children.first as? WorkspacesContainer)?.visibleWorkspaceNameOrStale
        let gaps = name.flatMap { config.workspace[$0]?.gaps } ?? config.gaps
        return info.visibleRectPaddedByOuterGaps(ResolvedGaps(gaps: gaps, monitor: info)).getDimension(targetOrientation)
    }

    override func setWeight(_ targetOrientation: Orientation, _ newValue: CGFloat) {
        die("It's not possible to change weight of Monitor")
    }

    @MainActor static var all: [Monitor] { Array(pointToMonitor.values) }
}

@MainActor
private func monitorInfosByOrigin(_ monitorInfos: [MonitorInfo]) -> [Point: MonitorInfo] {
    var result: [Point: MonitorInfo] = [:]
    for info in monitorInfos {
        let origin = info.rect.topLeftCorner
        // Duplicate origins can appear transiently in the screen list. Keep the first entry.
        if result[origin] == nil {
            result[origin] = info
        }
    }
    return result
}

@MainActor
private func rearrangeMonitors(_ newMonitorInfos: [Point: MonitorInfo]) {
    guard !newMonitorInfos.isEmpty else { return }

    var newMonitorPoints = newMonitorInfos

    var oldPointToMonitor = pointToMonitor
    pointToMonitor = [:]

    var newPointToClosestOldPoint = [Point: Point]()
    var oldPointToClosestNewPoint = [Point: Point]()

    for point in newMonitorPoints.keys {
        newPointToClosestOldPoint[point] = oldPointToMonitor.keys.minBy { ($0 - point).vectorLength }
    }

    for point in oldPointToMonitor.keys {
        oldPointToClosestNewPoint[point] = newMonitorPoints.keys.minBy { ($0 - point).vectorLength }
    }

    for (newPoint, closestOldPoint) in newPointToClosestOldPoint {
        if oldPointToClosestNewPoint[closestOldPoint] == newPoint { // Closest points of each other
            let monitor = oldPointToMonitor.removeValue(forKey: closestOldPoint).orDie()
            monitor._info = newMonitorPoints.removeValue(forKey: newPoint).orDie()
            pointToMonitor[newPoint] = monitor
        }
    }

    var monitors = oldPointToMonitor.values.sortedBy { $0.info.rect.topLeftCorner.vectorLength } // [Monitor]
    let monitorInfos = newMonitorPoints.values.sortedBy { $0.rect.topLeftCorner.vectorLength } // [MonitorInfo]

    let mainMonitor = pointToMonitor[Point(x: 0, y: 0)] ?? pointToMonitor.first?.value
    while monitors.count > monitorInfos.count, let mainMonitor {
        let monitor = monitors.removeLast()
        for child in monitor.children {
            switch child.nodeCases {
                case .floatingWindowsContainer,
                     .macosFullscreenWindowsContainer,
                     .macosHiddenAppsWindowsContainer,
                     .macosMinimizedWindowsContainer,
                     .macosPopupWindowsContainer,
                     .monitor,
                     .tilingContainer,
                     .window,
                     .workspace: illegalChildParentRelation(child: child, parent: monitor)
                case .workspacesContainer(let it):
                    for workspace in it.children {
                        workspace.bind(to: mainMonitor.getWorkspacesContainerOrCreate(), adaptiveWeight: 1, index: INDEX_BIND_LAST)
                    }
            }
        }
    }

    for j in monitors.indices {
        monitors[j]._info = monitorInfos.getOrNil(atIndex: j).orDie()
        pointToMonitor[monitors[j].info.rect.topLeftCorner] = monitors[j]
    }

    var i = monitors.count
    while let monitorInfo = monitorInfos.getOrNil(atIndex: i) {
        let monitor = Monitor(monitorInfo)
        monitors.append(monitor)
        pointToMonitor[monitor.info.rect.topLeftCorner] = monitor
        i += 1
    }
}

extension MonitorInfo {
    @MainActor var visibleWorkspace: Workspace { // todo revisit this API
        let monitor = toMonitorOrRearrangeMonitors()
        return monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor)
    }

    @MainActor func toMonitorOrRearrangeMonitors() -> Monitor {
        if let existing = pointToMonitor[rect.topLeftCorner] {
            return existing
        }

        // The monitor configuration may have changed since the last gcMonitors call.
        // Take a fresh screen snapshot and retry the lookup once.
        let currentMonitorInfos = globalUnsortedMonitorInfos
        if pointToMonitor.isEmpty || currentMonitorInfos.contains(where: { $0.rect.topLeftCorner == rect.topLeftCorner }) {
            gcMonitors(currentMonitorInfos)
            if let existing = pointToMonitor[rect.topLeftCorner] {
                return existing
            }
        }

        // The point may belong to a disconnected or unknown screen.
        // Fall back to the closest known monitor instead of retrying forever.
        if let closest = Monitor.all.minBy({ ($0.info.rect.topLeftCorner - rect.topLeftCorner).vectorLength }) {
            return closest
        }

        // The screen list may be temporarily empty (e.g. during startup).
        let monitor = Monitor(mainMonitorInfo)
        pointToMonitor[monitor.info.rect.topLeftCorner] = monitor
        return monitor
    }

    @MainActor func setVisibleWorkspace(_ workspace: Workspace) -> Bool { // todo revisit this API (new name: setVisibleWorkspace)
        let container = toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
        return container.setVisibleWorkspace(workspace)
    }

    @MainActor func bindWorkspace(_ workspace: Workspace) -> Bool {
        return toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate().bindWorkspace(workspace)
    }
}

@MainActor
func gcMonitors(_ monitorInfos: [MonitorInfo] = globalUnsortedMonitorInfos) {
    let newMonitorInfos = monitorInfosByOrigin(monitorInfos)
    if newMonitorInfos.isEmpty {
        // The screen list can be temporarily empty during display reconfiguration.
        // Keep the last known state instead of wiping out the monitor cache.
        return
    }
    let isSameOriginSet = newMonitorInfos.count == pointToMonitor.count &&
        newMonitorInfos.keys.allSatisfy { pointToMonitor[$0] != nil }
    if isSameOriginSet {
        for (origin, info) in newMonitorInfos {
            if let monitor = pointToMonitor[origin] {
                monitor._info = info
            }
        }
        return
    }
    rearrangeMonitors(newMonitorInfos)
}
