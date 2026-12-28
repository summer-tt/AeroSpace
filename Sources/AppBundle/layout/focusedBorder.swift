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
    private static var panel: FocusedBorderPanel?

    static func hide() {
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }

    static func refresh(nativeFocused: Window?) async throws {
        guard !isUnitTest, let window = nativeFocused as? MacWindow,
              let style = globalFocus.borderStyle(nativeFocused: window)
        else { return hide() }

        // Read the actual AX frame after layout. Apps can constrain the requested size.
        let rect = try await window.getAxRect(.cancellable)
        try checkCancellation(.cancellable)
        guard TrayMenuModel.shared.isEnabled, !window.isHiddenInCorner, globalFocus.borderStyle(nativeFocused: window) == style,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == window.app.pid,
              let number = window.macApp.nativeWindowId(of: window.windowId),
              let rect, rect.width > 0, rect.height > 0
        else { return hide() }

        let frame = CGRect(x: rect.minX, y: mainMonitorInfo.height - rect.maxY, width: rect.width, height: rect.height)
        let border = panel ?? FocusedBorderPanel()
        panel = border
        border.show(windowNumber: Int(number), frame: frame, style: style)
    }
}
