@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WorkspaceSettingsTest {
    @Test func inheritanceIsPerFieldAndIndependentOfTableOrder() throws {
        let global = """
        [gaps]
        inner.horizontal = 8
        inner.vertical = 6
        outer.left = 7
        outer.top = [{ monitor.main = 10 }, 1]
        outer.bottom = [{ monitor.main = 20 }, 2]
        outer.right = 9
        """
        let local = """
        [workspace."2"]
        default-root-container-layout = 'tiles'
        default-root-container-orientation = 'horizontal'
        [workspace."2".gaps]
        inner.horizontal = [{ monitor.main = 16 }, 12]
        outer.top = 0
        outer.bottom = [{ monitor."^MissingMonitor$" = 100 }, 24]
        [workspace."20"]
        default-root-container-orientation = 'vertical'
        """
        for version in [1, 2] {
            for tables in [[global, local], [local, global]] {
                let result = parseConfig("config-version = \(version)\n" + tables.joined(separator: "\n"))
                assertEquals(result.errors, [])
                let settings = try #require(result.config.workspace["2"])
                #expect(settings.defaultRootContainerLayout == .tiles)
                #expect(settings.defaultRootContainerOrientation == .horizontal)
                let gaps = ResolvedGaps(gaps: settings.gaps, monitor: mainMonitorInfo)
                #expect(gaps.inner.horizontal == 16)
                #expect(gaps.inner.vertical == 6)
                #expect(gaps.outer.left == 7)
                #expect(gaps.outer.right == 9)
                #expect(gaps.outer.top == 0)
                #expect(gaps.outer.bottom == 24)
                let other = try #require(result.config.workspace["20"])
                #expect(other.gaps == result.config.gaps)
                #expect(other.defaultRootContainerLayout == nil)
                #expect(other.defaultRootContainerOrientation == .vertical)
            }
        }
    }

    @Test func optInOnly() {
        #expect(parseConfig("").config.workspace.isEmpty)
        let disabled = parseConfig("workspace.'2'.initial-tiling.enabled = false")
        assertEquals(disabled.errors, [])
        #expect(disabled.config.workspace["2"]?.initialTiling == nil)
    }

    @Test func invalidSettingsAreDiagnosed() {
        for field in [
            "default-root-container-layout = 'h_tiles'",
            "default-root-container-orientation = 'diagonal'",
            "gaps.outer.topp = 12",
            "gaps.inner.horizontal = true",
            "gaps.outer.top = [{ monitor.main = 10 }]",
            "initial-tiling.enabled = true",
            "initial-tiling.enabled = 'yes'",
        ] {
            let result = parseConfig("[workspace.'2']\n\(field)")
            #expect(!result.errors.isEmpty, "Expected an error for \(field)")
            #expect(!result.allowReloadConfig)
        }
    }

    @Test func unsafeMigrationMatchersAreRejected() {
        for (id, bundle, pattern) in [
            ("  ", "org.example", "^Main$"),
            ("v1", "   ", "^Main$"),
            ("v1", "org.example", ""),
            ("v1", "org.example", ".*"),
            ("v1", "org.example", "["),
        ] {
            let result = parseConfig("""
                [workspace.'2'.initial-tiling]
                enabled = true
                migration-id = '\(id)'
                app-bundle-id = '\(bundle)'
                window-title-regex-substring = '\(pattern)'
                """)
            #expect(!result.errors.isEmpty)
            #expect(!result.allowReloadConfig)
            #expect(result.config.workspace["2"]?.initialTiling == nil)
        }
    }
}
