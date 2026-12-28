import Common

struct FocusedBorderConfig: Equatable, Sendable {
    let appBundleId: String?
    let rgb: UInt32
    let width: Int
}

private struct FocusedBorderFields: Withable {
    var enabled = false
    var appBundleId: String? = nil
    var color = "#5E9EFF"
    var width = 3
}

private let focusedBorderParser: [String: any ParserProtocol<FocusedBorderFields>] = [
    "enabled": Parser(\.enabled, parseBool),
    "app-bundle-id": Parser(\.appBundleId, { parseString($0, $1).map(Optional.init) }),
    "color": Parser(\.color, parseString),
    "width": Parser(\.width, parseInt),
]

func parseFocusedBorder(_ raw: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext) -> FocusedBorderConfig? {
    // Unsupported scalar types were removed during TOML conversion. Never substitute defaults for them.
    guard !c.errors.contains(where: { $0.backtrace.isInWorkspaceFocusedBorder }) else { return nil }
    let firstError = c.errors.count
    let fields = parseNonEmptyTable(raw, FocusedBorderFields(), focusedBorderParser, backtrace, &c)
    if let appBundleId = fields.appBundleId, appBundleId.allSatisfy(\.isWhitespace) {
        c.errors.append(.init(backtrace + .key("app-bundle-id"), "app-bundle-id must not be blank"))
    }
    let rgb = parseFocusedBorderColor(fields.color, backtrace + .key("color")).getOrNil(appendErrorTo: &c.errors)
    if !(1 ... 32).contains(fields.width) {
        c.errors.append(.init(backtrace + .key("width"), "width must be an integer in [1, 32] range"))
    }
    guard fields.enabled, c.errors.count == firstError, let rgb else { return nil }
    return FocusedBorderConfig(appBundleId: fields.appBundleId, rgb: rgb, width: fields.width)
}

private func parseFocusedBorderColor(_ string: String, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<UInt32> {
    let message = "color must be a #RRGGBB hex string, e.g. '#5E9EFF'"
    let hex = string.dropFirst()
    guard string.hasPrefix("#"), hex.count == 6, hex.allSatisfy(\.isHexDigit),
          let rgb = UInt32(hex, radix: 16)
    else {
        return .failure(.init(backtrace, message))
    }
    return .success(rgb)
}
