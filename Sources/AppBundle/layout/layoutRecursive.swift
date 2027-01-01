import AppKit
import Common

extension Workspace {
    @MainActor
    func layoutWorkspace() async throws { // todo revisit API
        if isEffectivelyEmpty { return }
        let context = LayoutContext(self)
        let rect = context.availableRect
        // If monitors are aligned vertically and the monitor below has smaller width, then macOS may not allow the
        // window on the upper monitor to take full width. rect.height - 1 resolves this problem
        // But I also faced this problem in monitors horizontal configuration. ¯\_(ツ)_/¯
        try await layoutRecursive(rect.topLeftCorner, width: rect.width, height: rect.height - 1, virtual: rect, context)
    }
}

extension TreeNode {
    @MainActor
    fileprivate func layoutRecursive(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let physicalRect = Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height)
        switch nodeCases {
            case .monitor(let it):
                try await it.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: it)
                    .layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .workspacesContainer: die()
            case .workspace(let workspace):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                try await workspace.rootTilingContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
                try await workspace.floatingWindowsContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .floatingWindowsContainer(let container):
                let windows = container.children.filterIsInstance(of: Window.self)
                // todo make it parallel among different workspaces. Get rid of 'try await'
                let cm = CancellationMode.cancellable
                let rects = try await windows.mapConcurrentlyOnMain(cm) { try await $0.getAxRect(cm) } // Probably not idempotent
                for (window, windowRect) in zip(windows, rects) {
                    window.lastAppliedLayoutPhysicalRect = nil
                    window.lastAppliedLayoutVirtualRect = nil
                    window.layoutFloatingWindow(context, windowRect)
                }
            case .window(let window):
                if window.windowId != currentlyManipulatedWithMouseWindowId {
                    lastAppliedLayoutVirtualRect = virtual
                    if window.isFullscreen && window == context.workspace.rootTilingContainer.mostRecentWindowRecursive {
                        lastAppliedLayoutPhysicalRect = nil
                        window.layoutFullscreen(context)
                    } else {
                        lastAppliedLayoutPhysicalRect = physicalRect
                        window.isFullscreen = false
                        window.setAxFrame(point, CGSize(width: width, height: height))
                    }
                }
            case .tilingContainer(let container):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                switch container.layout {
                    case .tiles:
                        try await container.layoutTiles(point, width: width, height: height, virtual: virtual, context)
                    case .accordion:
                        try await container.layoutAccordion(point, width: width, height: height, virtual: virtual, context)
                }
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
                return // Nothing to do for weirdos
        }
    }
}

private struct LayoutContext {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps
    let availableRect: Rect

    @MainActor
    init(_ workspace: Workspace) {
        self.workspace = workspace
        let gaps = workspace.resolvedGaps
        self.resolvedGaps = gaps
        self.availableRect = workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps(gaps)
    }
}

extension Window {
    @MainActor
    fileprivate func layoutFloatingWindow(_ context: LayoutContext, _ windowRect: Rect?) {
        let workspace = context.workspace
        let currentMonitor = windowRect?.center.monitorApproximation
        if let currentMonitor, let windowRect, workspace != currentMonitor.visibleWorkspace {
            let windowTopLeftCorner = windowRect.topLeftCorner
            let xProportion = (windowTopLeftCorner.x - currentMonitor.visibleRect.topLeftX) / currentMonitor.visibleRect.width
            let yProportion = (windowTopLeftCorner.y - currentMonitor.visibleRect.topLeftY) / currentMonitor.visibleRect.height

            let workspaceRect = workspace.workspaceMonitorInfo.visibleRect
            var newX = workspaceRect.topLeftX + xProportion * workspaceRect.width
            var newY = workspaceRect.topLeftY + yProportion * workspaceRect.height

            let windowWidth = windowRect.width
            let windowHeight = windowRect.height
            newX = newX.coerce(in: workspaceRect.minX ... max(workspaceRect.minX, workspaceRect.maxX - windowWidth))
            newY = newY.coerce(in: workspaceRect.minY ... max(workspaceRect.minY, workspaceRect.maxY - windowHeight))

            setAxFrame(Point(x: newX, y: newY), nil)
        }
        if isFullscreen {
            layoutFullscreen(context)
            isFullscreen = false
        }
    }

    @MainActor
    fileprivate func layoutFullscreen(_ context: LayoutContext) {
        let monitorRect = noOuterGapsInFullscreen
            ? context.workspace.workspaceMonitorInfo.visibleRect
            : context.availableRect
        setAxFrame(monitorRect.topLeftCorner, CGSize(width: monitorRect.width, height: monitorRect.height))
    }
}

extension TilingContainer {
    @MainActor
    fileprivate func layoutTiles(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        var point = point
        var virtualPoint = virtual.topLeftCorner

        let inhabitedChildren = inhabitedChildren

        let count = inhabitedChildren.count
        let available: CGFloat = orientation == .h ? width : height
        let rawGap: CGFloat = CGFloat(context.resolvedGaps.inner.get(orientation))
        let maxGap: CGFloat
        if count > 1 && available.isFinite {
            maxGap = max(CGFloat(0), (available - CGFloat(count)) / CGFloat(count - 1))
        } else {
            maxGap = 0
        }
        let effectiveGap: CGFloat = min(rawGap, maxGap)
        let lastIndex = inhabitedChildren.indices.last
        func gap(at i: Int) -> CGFloat {
            effectiveGap - (i == 0 ? effectiveGap / 2 : 0) - (i == lastIndex ? effectiveGap / 2 : 0)
        }

        let weights: [CGFloat] = inhabitedChildren.map { $0.getWeight(orientation) }
        let total: CGFloat = weights.reduce(CGFloat(0)) { $0 + $1 }
        guard let delta: CGFloat = (available - total).div(count) else { return }

        let normalFits: Bool = weights.enumerated().allSatisfy { (i, weight) in
            let adjusted: CGFloat = weight + delta
            return adjusted.isFinite && adjusted > 0 && adjusted - gap(at: i) >= 1
        }
        let fallback: (base: CGFloat, extra: CGFloat, shareTotal: CGFloat)?
        if !normalFits {
            let spaceForTiles: CGFloat = available - effectiveGap * CGFloat(max(0, count - 1))
            let validTotal: CGFloat = weights.reduce(CGFloat(0)) { sum, weight in
                if weight.isFinite && weight > 0 {
                    return sum + weight
                }
                return sum
            }
            let shareTotal: CGFloat
            if validTotal.isFinite && validTotal > 0 {
                shareTotal = validTotal
            } else {
                shareTotal = 0
            }
            if spaceForTiles.isFinite && spaceForTiles >= CGFloat(count) {
                fallback = (base: 1, extra: spaceForTiles - CGFloat(count), shareTotal: shareTotal)
            } else {
                let extra: CGFloat
                if spaceForTiles.isFinite {
                    extra = max(CGFloat(0), spaceForTiles)
                } else {
                    extra = 0
                }
                fallback = (base: 0, extra: extra, shareTotal: shareTotal)
            }
        } else {
            fallback = nil
        }

        for (i, child) in inhabitedChildren.enumerated() {
            let childGap = gap(at: i)
            let weight: CGFloat
            if let fallback = fallback {
                let rawWeight = weights[i]
                let share: CGFloat
                if rawWeight.isFinite && rawWeight > 0 {
                    share = rawWeight
                } else {
                    share = 0
                }
                let fraction: CGFloat
                if fallback.shareTotal > 0 {
                    fraction = share / fallback.shareTotal
                } else {
                    fraction = 1 / CGFloat(count)
                }
                weight = fallback.base + fallback.extra * fraction + childGap
            } else {
                weight = weights[i] + delta
            }
            child.setWeight(orientation, weight)
            try await child.layoutRecursive(
                i == 0 ? point : point.addingOffset(orientation, effectiveGap / 2),
                width: orientation == .h ? child.hWeight - childGap : width,
                height: orientation == .v ? child.vWeight - childGap : height,
                virtual: Rect(
                    topLeftX: virtualPoint.x,
                    topLeftY: virtualPoint.y,
                    width: orientation == .h ? child.hWeight : width,
                    height: orientation == .v ? child.vWeight : height,
                ),
                context,
            )
            virtualPoint = orientation == .h ? virtualPoint.addingXOffset(child.hWeight) : virtualPoint.addingYOffset(child.vWeight)
            point = orientation == .h ? point.addingXOffset(child.hWeight) : point.addingYOffset(child.vWeight)
        }
    }

    @MainActor
    fileprivate func layoutAccordion(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let inhabitedChildren = inhabitedChildren

        guard let mruIndex: Int = mostRecentInhabitedChild?.ownIndex(in: .inhabitedOnly) else { return }
        for (index, child) in inhabitedChildren.enumerated() {
            let padding = CGFloat(config.accordionPadding)
            let (lPadding, rPadding): (CGFloat, CGFloat) = switch index {
                case 0 where inhabitedChildren.count == 1: (0, 0)
                case 0:                                    (0, padding)
                case inhabitedChildren.indices.last:       (padding, 0)
                case mruIndex - 1:                         (0, 2 * padding)
                case mruIndex + 1:                         (2 * padding, 0)
                default:                                   (padding, padding)
            }
            switch orientation {
                case .h:
                    try await child.layoutRecursive(
                        point + Point(x: lPadding, y: 0),
                        width: width - rPadding - lPadding,
                        height: height,
                        virtual: virtual,
                        context,
                    )
                case .v:
                    try await child.layoutRecursive(
                        point + Point(x: 0, y: lPadding),
                        width: width,
                        height: height - lPadding - rPadding,
                        virtual: virtual,
                        context,
                    )
            }
        }
    }
}
