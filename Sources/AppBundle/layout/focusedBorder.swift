import AppKit
import Common

extension LiveFocus {
    // The model can retain the last managed window while a popup or another app has focus.
    @MainActor
    func borderStyle(nativeFocused: Window?) -> FocusedBorderConfig? {
        guard let style = config.workspace[workspace.name]?.focusedBorder,
              let window = windowOrNil, window === nativeFocused,
              window.nodeWorkspace == workspace, workspace.isVisible,
              style.appBundleId == nil || style.appBundleId == window.app.rawAppBundleId
        else { return nil }
        return style
    }
}

@MainActor
enum FocusedBorder {
    private static let scheduler = FocusedBorderScheduler(
        environment: FocusedBorderSchedulerEnvironmentImpl(),
        output: FocusedBorderOutputImpl(),
    )
    private static var focusQueryTask: Task<Void, Never>?

    static func hide() {
        invalidateAll()
    }

    static func overviewChanged(isActive: Bool) {
        guard scheduler.overviewChanged(isActive: isActive) else { return }
        focusQueryTask?.cancel()
        focusQueryTask = nil
    }

    static func invalidateAll() {
        focusQueryTask?.cancel()
        focusQueryTask = nil
        scheduler.invalidateAll()
    }

    static func focusMayHaveChanged() {
        focusQueryTask?.cancel()
        focusQueryTask = nil
        guard !scheduler.isSuspended else { return }
        guard !isUnitTest,
              TrayMenuModel.shared.isEnabled,
              let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != myPid,
              config.workspace.values.contains(where: { workspace in
                  guard let style = workspace.focusedBorder else { return false }
                  return style.appBundleId == nil || style.appBundleId == frontmost.bundleIdentifier
              })
        else {
            scheduler.invalidateAll()
            return
        }
        let token = scheduler.beginFocusQuery()
        focusQueryTask = Task.startUnstructured { @MainActor in
            let key = await queryFocusedWindowKey()
            guard !Task.isCancelled else { return }
            scheduler.completeFocusQuery(token, key: key)
        }
    }

    static func geometryChanged(pid: Int32, nativeWindowId: UInt32) {
        scheduler.geometryChanged(FocusedBorderWindowKey(pid: pid, nativeWindowId: nativeWindowId))
    }

    static func invalidate(pid: Int32, nativeWindowId: UInt32) {
        scheduler.invalidate(FocusedBorderWindowKey(pid: pid, nativeWindowId: nativeWindowId))
    }

    static func invalidate(pid: Int32) {
        scheduler.invalidate(pid: pid)
    }

    static func invalidate(window: Window?) {
        guard let window = window as? MacWindow,
              let nativeWindowId = window.macApp.nativeWindowId(of: window.windowId)
        else { return }
        scheduler.invalidate(FocusedBorderWindowKey(pid: window.app.pid, nativeWindowId: nativeWindowId))
    }

    static func beginCorrection() -> FocusedBorderCorrectionToken {
        scheduler.beginCorrection()
    }

    static func completeCorrection(_ token: FocusedBorderCorrectionToken, nativeFocused: Window?) {
        let key: FocusedBorderWindowKey?
        if let window = nativeFocused as? MacWindow,
           let nativeWindowId = window.macApp.nativeWindowId(of: window.windowId)
        {
            key = FocusedBorderWindowKey(pid: window.app.pid, nativeWindowId: nativeWindowId)
        } else {
            key = nil
        }
        scheduler.completeCorrection(token, nativeFocused: key)
    }

    fileprivate static func queryFocusedWindowKey() async -> FocusedBorderWindowKey? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = frontmost.processIdentifier
        guard pid != myPid, let app = MacApp.allAppsMap[pid] else { return nil }
        let nativeWindowId: UInt32?
        do {
            nativeWindowId = try await app.getFocusedNativeWindowIdReadOnly(.cancellable)
        } catch {
            return nil
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              MacApp.allAppsMap[pid] === app,
              let nativeWindowId,
              let window = Window.get(byNativeId: nativeWindowId, pid: pid) as? MacWindow,
              window.app.pid == pid,
              window.macApp === app,
              let mappedNativeWindowId = app.nativeWindowId(of: window.windowId),
              mappedNativeWindowId == nativeWindowId
        else { return nil }
        return FocusedBorderWindowKey(pid: pid, nativeWindowId: nativeWindowId)
    }
}

@MainActor
private final class FocusedBorderSchedulerEnvironmentImpl: FocusedBorderSchedulerEnvironment {
    var isEnabled: Bool { TrayMenuModel.shared.isEnabled }
    var hasAnyFocusedBorder: Bool { config.workspace.values.contains { $0.focusedBorder != nil } }
    var frontmostPid: Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var mainMonitorHeight: CGFloat { mainMonitorInfo.height }

    func queryFocusedWindowKey() async -> FocusedBorderWindowKey? {
        guard !isUnitTest else { return nil }
        return await FocusedBorder.queryFocusedWindowKey()
    }

    func window(for key: FocusedBorderWindowKey) -> FocusedBorderWindowState? {
        guard !isUnitTest,
              let macApp = MacApp.allAppsMap[key.pid],
              let window = Window.get(byNativeId: key.nativeWindowId, pid: key.pid) as? MacWindow,
              window.app.pid == key.pid,
              window.macApp === macApp,
              MacWindow.allWindowsMap[window.windowId] === window,
              let mappedNativeWindowId = macApp.nativeWindowId(of: window.windowId),
              mappedNativeWindowId == key.nativeWindowId
        else { return nil }

        let workspace = window.nodeWorkspace
        let isSupportedWindow = switch window.windowParentCases {
            case .tilingContainer, .floatingWindowsContainer, .macosFullscreenWindowsContainer: true
            case .macosMinimizedWindowsContainer, .macosHiddenAppsWindowsContainer, .macosPopupWindowsContainer, nil: false
        }
        var isGlobalFocused = false
        if isSupportedWindow, let workspace {
            isGlobalFocused = globalFocus.workspace == workspace && globalFocus.windowOrNil === window
        }
        return FocusedBorderWindowState(
            key: key,
            windowId: window.windowId,
            windowObject: ObjectIdentifier(window),
            bundleId: window.app.rawAppBundleId,
            style: isSupportedWindow ? workspace.flatMap { config.workspace[$0.name]?.focusedBorder } : nil,
            isVisibleWorkspace: isSupportedWindow && workspace?.isVisible == true,
            isHiddenInCorner: window.isHiddenInCorner,
            isGlobalFocused: isGlobalFocused,
        )
    }

    func readAxRect(of state: FocusedBorderWindowState) async throws -> Rect? {
        guard !isUnitTest,
              let window = Window.get(byNativeId: state.key.nativeWindowId, pid: state.key.pid) as? MacWindow,
              window.app.pid == state.key.pid,
              ObjectIdentifier(window) == state.windowObject,
              window.windowId == state.windowId
        else { return nil }
        return try await window.getAxRect(.cancellable)
    }
}

@MainActor
private final class FocusedBorderOutputImpl: FocusedBorderOutput {
    private var panel: FocusedBorderPanel?

    func show(windowNumber: Int, frame: CGRect, style: FocusedBorderConfig, fadeIn: Bool) {
        guard !isUnitTest else { return }
        let border = panel ?? FocusedBorderPanel()
        panel = border
        border.show(windowNumber: windowNumber, frame: frame, style: style, fadeIn: fadeIn)
    }

    func hide() {
        panel?.hideBorder()
    }
}
