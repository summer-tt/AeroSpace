import Common

struct WorkspaceConfig: Withable, Equatable, Sendable {
    var defaultRootContainerLayout: Layout?
    var defaultRootContainerOrientation: DefaultContainerOrientation?
    var gaps: Gaps
    var initialTiling: InitialTilingConfig?
    var focusedBorder: FocusedBorderConfig? = nil
}

struct InitialTilingConfig: Equatable, Sendable {
    let enabled: Bool
    let migrationId: String
    let appBundleId: String
    let windowTitleRegexSubstring: CaseInsensitiveRegex
}

@MainActor
func parseWorkspaceConfigs(
    _ raw: OrderedJson,
    _ backtrace: ConfigBacktrace,
    _ c: inout ConfigParserContext,
    inheriting gaps: Gaps,
) -> [String: WorkspaceConfig] {
    guard let table = raw.asDictOrNil else {
        let message = expectedActualTypeError(expected: .table, actual: raw.tomlType)
        c.errors.append(.init(backtrace, message, preventConfigReload: true))
        return [:]
    }
    let fields: [String: any ParserProtocol<WorkspaceConfig>] = [
        "default-root-container-layout": Parser(\.defaultRootContainerLayout, { parseLayout($0, $1).map(Optional.init) }),
        "default-root-container-orientation": Parser(\.defaultRootContainerOrientation, { parseDefaultContainerOrientation($0, $1).map(Optional.init) }),
        "gaps": Parser(\.gaps, { parseGaps($0, $1, &$2, inheriting: gaps) }),
        "initial-tiling": Parser(\.initialTiling, parseInitialTiling),
        "focused-border": Parser(\.focusedBorder, parseFocusedBorder),
    ]
    let firstError = c.errors.count
    if table.isEmpty {
        c.errors.append(.init(backtrace, "empty table is not allowed here"))
    }
    var result: [String: WorkspaceConfig] = [:]
    for (name, value) in table {
        let path = backtrace + .key(name)
        guard !name.allSatisfy(\.isWhitespace) else {
            c.errors.append(.init(path, "Workspace name must not be blank"))
            continue
        }
        let settings = parseNonEmptyTable(value, WorkspaceConfig(gaps: gaps), fields, path, &c)
        if let migration = settings.initialTiling, "".contains(caseInsensitiveRegex: migration.windowTitleRegexSubstring) {
            let titlePath = path + .key("initial-tiling") + .key("window-title-regex-substring")
            c.errors.append(.init(titlePath, "The title pattern must not match an empty string"))
        }
        result[name] = settings
    }
    // Never activate a partial set of workspace settings or migrations.
    guard firstError == c.errors.count else {
        for index in firstError ..< c.errors.count {
            let error = c.errors[index]
            c.errors[index] = .init(error.backtrace, error.message, preventConfigReload: true)
        }
        return [:]
    }
    return result
}

private struct InitialTilingFields: Withable {
    var enabled = false
    var migrationId = ""
    var appBundleId = ""
    var titlePattern = ""
}

private let initialTilingParser: [String: any ParserProtocol<InitialTilingFields>] = [
    "enabled": Parser(\.enabled, parseBool),
    "migration-id": Parser(\.migrationId, parseString),
    "app-bundle-id": Parser(\.appBundleId, parseString),
    "window-title-regex-substring": Parser(\.titlePattern, parseString),
]

private func parseInitialTiling(_ raw: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext) -> InitialTilingConfig? {
    let firstError = c.errors.count
    let fields = parseNonEmptyTable(raw, InitialTilingFields(), initialTilingParser, backtrace, &c)
    guard fields.enabled, c.errors.count == firstError else { return nil }
    for (key, value) in [
        ("migration-id", fields.migrationId),
        ("app-bundle-id", fields.appBundleId),
        ("window-title-regex-substring", fields.titlePattern),
    ] where value.allSatisfy(\.isWhitespace) {
        c.errors.append(.init(backtrace + .key(key), "A non-blank string is required when initial tiling is enabled"))
    }
    guard c.errors.count == firstError else { return nil }
    let pattern = CaseInsensitiveRegex.new(fields.titlePattern).toParsedConfig(backtrace + .key("window-title-regex-substring"))
    guard let regex = pattern.getOrNil(appendErrorTo: &c.errors) else { return nil }
    return InitialTilingConfig(
        enabled: fields.enabled,
        migrationId: fields.migrationId,
        appBundleId: fields.appBundleId,
        windowTitleRegexSubstring: regex,
    )
}
