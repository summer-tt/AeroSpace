@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct InitialTilingTest {
    init() { setUpWorkspacesForTests() }

    @Test func candidateRequiresMatchingAppWorkspaceAndFloatingState() throws {
        defer { setUpWorkspacesForTests() }
        let result = parseConfig("""
            [workspace.'2'.initial-tiling]
            enabled = true
            migration-id = 'v1'
            app-bundle-id = 'bobko.AeroSpace.test-app'
            window-title-regex-substring = '^Main [0-9]+$'
            """)
        assertEquals(result.errors, [])
        let rule = try #require(result.config.workspace["2"]?.initialTiling)
        #expect(rule.enabled)
        #expect(rule.migrationId == "v1")
        #expect(rule.appBundleId == TestApp.shared.rawAppBundleId)
        let workspace = Workspace.getOrCreate(byName: "2")
        let other = Workspace.getOrCreate(byName: "20")
        let floating = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        let tiled = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        #expect(isInitialTilingCandidate(floating, workspace: workspace, rule: rule))
        #expect(!isInitialTilingCandidate(floating, workspace: other, rule: rule))
        #expect(!isInitialTilingCandidate(tiled, workspace: workspace, rule: rule))
        let wrongApp = InitialTilingConfig(
            enabled: true,
            migrationId: rule.migrationId,
            appBundleId: "org.other",
            windowTitleRegexSubstring: rule.windowTitleRegexSubstring,
        )
        #expect(!isInitialTilingCandidate(floating, workspace: workspace, rule: wrongApp))
        floating.isFullscreen = true
        #expect(!isInitialTilingCandidate(floating, workspace: workspace, rule: rule))
        #expect(matchesInitialTilingTitle("Main 32", rule: rule))
        #expect(!matchesInitialTilingTitle("Main 32 - Settings", rule: rule))
        #expect(!matchesInitialTilingTitle("", rule: rule))
    }

    @Test func interruptedAndCompletedMigrationsCannotReplayAcrossRestarts() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let journal = InitialTilingJournal(url: url)
        #expect(try journal.state(workspace: "2", migrationId: "v1") == nil)
        #expect(try journal.reserveOrExisting(workspace: "2", migrationId: "v1") == nil)
        let restarted = InitialTilingJournal(url: url)
        #expect(try restarted.state(workspace: "2", migrationId: "v1") == .pending)
        #expect(try restarted.reserveOrExisting(workspace: "2", migrationId: "v1") == .pending)
        #expect(try restarted.reserveOrExisting(workspace: "20", migrationId: "v1") == nil)
        #expect(try restarted.reserveOrExisting(workspace: "2", migrationId: "v2") == nil)
        try restarted.complete(workspace: "2", migrationId: "v2")
        let nextLaunch = InitialTilingJournal(url: url)
        #expect(try nextLaunch.state(workspace: "2", migrationId: "v2") == .completed)
        #expect(try nextLaunch.reserveOrExisting(workspace: "2", migrationId: "v2") == .completed)
        #expect(try nextLaunch.state(workspace: "2", migrationId: "v1") == .pending)
        #expect(try nextLaunch.state(workspace: "20", migrationId: "v1") == .pending)
    }

    @Test func unreadableJournalBlocksMigrationWithoutOverwritingEvidence() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let malformed = Data("{".utf8)
        try malformed.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let journal = InitialTilingJournal(url: url)
        #expect(throws: (any Error).self) {
            _ = try journal.reserveOrExisting(workspace: "2", migrationId: "v1")
        }
        #expect(try Data(contentsOf: url) == malformed)
    }
}
