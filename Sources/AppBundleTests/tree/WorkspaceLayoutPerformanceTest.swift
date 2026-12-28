@testable import AppBundle
import Common
import Foundation
import Testing

// AEROSPACE_LAYOUT_BENCHMARK=1 swift test -c release --filter WorkspaceLayoutPerformanceTest
// Measures the layout pass with simulated AX writes, not input-to-display latency.
@MainActor
@Suite(.serializedGlobally)
struct WorkspaceLayoutPerformanceTest {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AEROSPACE_LAYOUT_BENCHMARK"] == "1"))
    func layoutDistribution() async throws {
        defer { setUpWorkspacesForTests() }
        let clock = ContinuousClock()
        let baseline = ProcessInfo.processInfo.environment["AEROSPACE_LAYOUT_BASELINE"] == "1"
        let settings = (1 ... 100).map { "workspace.'\($0)'.gaps.inner.horizontal = 16" }.joined(separator: "\n")
        for count in [3, 10, 30, 50] {
            setUpWorkspacesForTests()
            let workspace = Workspace.getOrCreate(byName: "2")
            let root = workspace.rootTilingContainer
            let windows = (1 ... count).map { TestWindow.new(id: OpaqueWindowId(UInt64($0)), parent: root) }
            for (scenario, toml) in [
                ("global", "gaps.inner.horizontal = 16"),
                ("single", "workspace.'2'.gaps.inner.horizontal = 16"),
                ("100-workspaces", settings),
                ("monitor", "workspace.'2'.gaps.inner.horizontal = [{ monitor.main = 16 }, 12]"),
            ] {
                if baseline && scenario != "global" { continue }
                let result = parseConfig(toml)
                try #require(result.errors.isEmpty)
                config = result.config
                for _ in 0 ..< 50 { try await workspace.layoutWorkspace() }
                let initialWrites = windows.map(\.frameWrites)
                var samples: [Duration] = []
                samples.reserveCapacity(1000)
                for _ in 0 ..< 1000 {
                    let start = clock.now
                    try await workspace.layoutWorkspace()
                    samples.append(start.duration(to: clock.now))
                }
                samples.sort()
                print("layout \(scenario) windows=\(count) P50=\(samples[499]) P95=\(samples[949]) P99=\(samples[989]) max=\(samples[999])")
                for sample in samples {
                    let parts = sample.components
                    let ns = parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000
                    print("AEROSPACE_LAYOUT_SAMPLE,\(scenario),\(count),\(ns)")
                }
                for (window, initial) in zip(windows, initialWrites) {
                    #expect(window.frameWrites - initial == 1000)
                }
            }
        }
    }
}
