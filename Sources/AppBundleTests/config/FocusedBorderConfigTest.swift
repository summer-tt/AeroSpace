@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct FocusedBorderConfigTest {
    @Test func disabledByDefaultAndOptIn() {
        #expect(parseConfig("").config.workspace["2"]?.focusedBorder == nil)
        let missingEnabled = parseConfig("[workspace.'2'.focused-border]\nwidth = 4")
        assertEquals(missingEnabled.errors, [])
        #expect(missingEnabled.config.workspace["2"]?.focusedBorder == nil)

        let explicitlyDisabled = parseConfig("""
            [workspace.'2'.focused-border]
            enabled = false
            app-bundle-id = 'com.deepseek.harness'
            color = '#FF0000'
            width = 5
            """)
        assertEquals(explicitlyDisabled.errors, [])
        #expect(explicitlyDisabled.config.workspace["2"]?.focusedBorder == nil)
    }

    @Test func defaultsAndOverrides() {
        let defaults = parseConfig("[workspace.'2'.focused-border]\nenabled = true")
        assertEquals(defaults.errors, [])
        #expect(defaults.allowReloadConfig)
        #expect(defaults.config.workspace["2"]?.focusedBorder == FocusedBorderConfig(
            appBundleId: nil,
            rgb: 0x5E9EFF,
            width: 3,
        ))

        let custom = parseConfig("""
            [workspace.'2'.focused-border]
            enabled = true
            app-bundle-id = 'com.deepseek.harness'
            color = '#00a1FF'
            width = 12
            [workspace.'3'.focused-border]
            enabled = true
            width = 1
            [workspace.'4'.focused-border]
            enabled = true
            width = 32
            color = '#000000'
            """)
        assertEquals(custom.errors, [])
        #expect(custom.config.workspace["2"]?.focusedBorder == FocusedBorderConfig(
            appBundleId: "com.deepseek.harness",
            rgb: 0x00A1FF,
            width: 12,
        ))
        #expect(custom.config.workspace["3"]?.focusedBorder == FocusedBorderConfig(appBundleId: nil, rgb: 0x5E9EFF, width: 1))
        #expect(custom.config.workspace["4"]?.focusedBorder == FocusedBorderConfig(appBundleId: nil, rgb: 0x000000, width: 32))
    }

    @Test func invalidValuesPreventReload() {
        for fields in [
            "enabled = 'yes'",
            "enabled = 1",
            "enabled = true\nwidth = 0",
            "enabled = true\nwidth = -1",
            "enabled = true\nwidth = 33",
            "enabled = true\nwidth = 3.5",
            "enabled = true\nwidth = '3'",
            "enabled = true\nwidth = true",
            "enabled = true\ncolor = '5E9EFF'",
            "enabled = true\ncolor = '#5E9EF'",
            "enabled = true\ncolor = '#5E9EFF00'",
            "enabled = true\ncolor = '#GGGGGG'",
            "enabled = true\ncolor = ''",
            "enabled = true\ncolor = 123456",
            "enabled = true\ncolor = 1.5",
            "enabled = true\napp-bundle-id = ''",
            "enabled = true\napp-bundle-id = '   '",
            "enabled = true\napp-bundle-id = 42",
            "unknown-key = 1",
            "enabled = false\nwidth = 0",
        ] {
            for version in [1, 2] {
                let result = parseConfig("config-version = \(version)\n[workspace.'2'.focused-border]\n\(fields)")
                #expect(!result.errors.isEmpty, "Expected error for: \(fields)")
                #expect(!result.allowReloadConfig, "Expected reload to be prevented for: \(fields)")
                #expect(result.config.workspace["2"]?.focusedBorder == nil)
            }
        }
        for invalid in [
            "[workspace.'2']\nfocused-border = true",
            "[workspace.'2']\nfocused-border = 'yes'",
            "[workspace.'2'.focused-border]",
        ] {
            let result = parseConfig(invalid)
            #expect(!result.errors.isEmpty, "Expected error for: \(invalid)")
            #expect(!result.allowReloadConfig, "Expected reload to be prevented for: \(invalid)")
        }
    }

    @Test func removingTableRemovesBorderOnNextParse() {
        let enabled = parseConfig("[workspace.'2'.focused-border]\nenabled = true").config
        #expect(enabled.workspace["2"]?.focusedBorder != nil)
        let removed = parseConfig("[workspace.'2']\ndefault-root-container-layout = 'tiles'").config
        #expect(removed.workspace["2"]?.focusedBorder == nil)
        #expect(parseConfig("").config.workspace["2"]?.focusedBorder == nil)
    }
}
