@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct FocusedBorderTest {
    @Test func followsNativeFocusWithoutWritingWindowFrames() async throws {
        setUpWorkspacesForTests()
        defer { setUpWorkspacesForTests() }
        let base = """
        [workspace.'2']
        default-root-container-layout = 'tiles'
        default-root-container-orientation = 'horizontal'
        gaps.inner.horizontal = 16
        """
        let enabled = base + "\n[workspace.'2'.focused-border]\nenabled = true\n"
        config = parseConfig(base).config
        let two = Workspace.getOrCreate(byName: "2")
        let windows = [1, 2, 3].map { TestWindow.new(id: OpaqueWindowId(UInt64($0)), parent: two.rootTilingContainer) }
        #expect(windows[0].focusWindow())
        try await two.layoutWorkspace()
        let frames = try windows.map { try #require($0.lastAppliedLayoutPhysicalRect) }
        let writes = windows.map(\.frameWrites)
        #expect(globalFocus.borderStyle(nativeFocused: windows[0]) == nil)

        config = parseConfig(enabled + "app-bundle-id = 'bobko.AeroSpace.test-app'").config
        for target in windows {
            #expect(target.focusWindow())
            #expect(globalFocus.borderStyle(nativeFocused: nil) == nil)
            for window in windows {
                #expect((globalFocus.borderStyle(nativeFocused: window) != nil) == (window === target))
            }
        }
        config = parseConfig(enabled + "app-bundle-id = 'com.deepseek.harness'").config
        #expect(globalFocus.borderStyle(nativeFocused: windows[2]) == nil)
        config = parseConfig(enabled + "width = 5").config
        #expect(globalFocus.borderStyle(nativeFocused: windows[2])?.width == 5)
        #expect(windows.map(\.frameWrites) == writes)
        try await two.layoutWorkspace()
        for (window, before) in zip(windows, frames) {
            let after = try #require(window.lastAppliedLayoutPhysicalRect)
            #expect(after.topLeftCorner == before.topLeftCorner)
            #expect(after.size == before.size)
        }
        config = parseConfig(base).config
        #expect(globalFocus.borderStyle(nativeFocused: windows[2]) == nil)

        config = parseConfig(enabled).config
        let other = TestWindow.new(id: 4, parent: Workspace.getOrCreate(byName: "20").rootTilingContainer)
        #expect(other.focusWindow())
        #expect(globalFocus.borderStyle(nativeFocused: other) == nil)
    }
}
