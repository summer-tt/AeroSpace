import Common
import Foundation

enum InitialTilingState: String, Codable {
    case pending, completed
}

struct InitialTilingJournal {
    let url: URL
    private typealias Records = [String: [String: InitialTilingState]]

    private func read() throws -> Records {
        do {
            return try JSONDecoder().decode(Records.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        }
    }

    private func write(_ records: Records) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: url, options: .atomic)
    }

    func state(workspace: String, migrationId: String) throws -> InitialTilingState? {
        try read()[workspace]?[migrationId]
    }

    // Only a successful write grants a new reservation (nil). Existing records always block replay.
    func reserveOrExisting(workspace: String, migrationId: String) throws -> InitialTilingState? {
        var records = try read()
        if let state = records[workspace]?[migrationId] { return state }
        records[workspace, default: [:]][migrationId] = .pending
        try write(records)
        return nil
    }

    func complete(workspace: String, migrationId: String) throws {
        var records = try read()
        guard records[workspace]?[migrationId] == .pending else { throw CocoaError(.fileReadCorruptFile) }
        records[workspace]?[migrationId] = .completed
        try write(records)
    }
}

// Serialize journal transactions off the main actor. Only opt-in startup and reload reach this actor.
private actor InitialTilingStore {
    static let shared = InitialTilingStore()
    private let journal = InitialTilingJournal(url: URL.applicationSupportDirectory
        .appending(path: aeroSpaceAppId).appending(path: "initial-tiling.json"))
    private var lastCompleted: [String: String] = [:]

    func reserve(_ name: String, _ id: String) throws -> InitialTilingState? {
        if lastCompleted[name] == id { return .completed }
        let existing = try journal.reserveOrExisting(workspace: name, migrationId: id)
        if existing == .completed { lastCompleted[name] = id }
        return existing
    }

    func complete(_ name: String, _ id: String) throws {
        try journal.complete(workspace: name, migrationId: id)
        lastCompleted[name] = id
    }
}

@MainActor func isInitialTilingCandidate(_ window: Window, workspace: Workspace, rule: InitialTilingConfig) -> Bool {
    rule.enabled && window.nodeWorkspace === workspace && window.isFloating && window.lifeStatus == .alive &&
        window.layoutReason == .standard && !window.isFullscreen && window.app.rawAppBundleId == rule.appBundleId
}

@MainActor func matchesInitialTilingTitle(_ title: String, rule: InitialTilingConfig) -> Bool {
    !title.isEmpty && title.contains(caseInsensitiveRegex: rule.windowTitleRegexSubstring)
}

@MainActor func applyInitialTiling() async {
    let warnings = await initialTilingWarnings()
    if !warnings.isEmpty {
        let previous = MessageModel.shared.message.map { [$0.body] } ?? []
        TrayMenuModel.shared.lastReloadConfigContainedWarnings = true
        MessageModel.shared.message = Message(body: (previous + warnings).joined(separator: "\n"), containsWarnings: true)
    }
}

@MainActor func initialTilingWarnings() async -> [String] {
    guard !serverArgs.isReadOnly, !config.workspace.isEmpty, TrayMenuModel.shared.isEnabled else { return [] }
    var warnings: [String] = []
    for (name, settings) in config.workspace {
        guard let rule = settings.initialTiling, rule.enabled else { continue }
        let id = rule.migrationId
        let prefix = "Initial tiling for workspace '\(name)' (\(id))"
        let retry = "Review floating windows before choosing a new migration-id."
        do {
            switch try await InitialTilingStore.shared.reserve(name, id) {
                case .completed: continue
                case .pending:
                    warnings.append("\(prefix) was previously attempted. \(retry)")
                    continue
                case nil: break
            }
            guard let workspace = Workspace.all.first(where: { $0.name == name }),
                  try await tileMatchingWindows(workspace, rule) else {
                warnings.append("\(prefix) found no eligible floating windows. \(retry)")
                continue
            }
            try await InitialTilingStore.shared.complete(name, id)
        } catch {
            warnings.append("\(prefix) did not finish. \(error.localizedDescription) \(retry)")
        }
    }
    return warnings
}

private enum InitialTilingError: String, LocalizedError {
    case unavailable = "Window properties could not be verified."
    case changed = "A window or the configuration changed during migration."
    case timeout = "The window did not respond in time."

    var errorDescription: String? { rawValue }
}

@MainActor private func tileMatchingWindows(_ workspace: Workspace, _ rule: InitialTilingConfig) async throws -> Bool {
    var matched = false
    for case let window as MacWindow in workspace.floatingWindows {
        guard isInitialTilingCandidate(window, workspace: workspace, rule: rule) else { continue }
        let title = try await window.getTitle(.nonCancellable)
        guard !title.isEmpty else { throw InitialTilingError.unavailable }
        guard matchesInitialTilingTitle(title, rule: rule) else { continue }
        guard let level = try await window.getWindowLevel(.nonCancellable) else { throw InitialTilingError.unavailable }
        guard level == .normalWindow else { continue }
        let type = try await window.macApp.getAxUiElementWindowType(window.windowId, level, .nonCancellable)
        guard let kind = type.valueOrNilIfTimeout else { throw InitialTilingError.timeout }
        guard kind == .window else { continue }
        guard try await window.getMacosWindowNativeState(.nonCancellable) == .normal else { continue }
        let size = try await window.getAxSize(.nonCancellable)
        // Recheck identity and eligibility after asynchronous AX queries.
        guard let size, try await window.getTitle(.nonCancellable) == title,
              MacWindow.allWindowsMap[window.windowId] === window,
              config.workspace[workspace.name]?.initialTiling == rule,
              isInitialTilingCandidate(window, workspace: workspace, rule: rule) else { throw InitialTilingError.changed }
        // Match LayoutCommand's invalidation, but leave the cache intact for empty migrations.
        if !matched { resetClosedWindowsCache() }
        window.lastFloatingSize = size
        guard case .res = try await window.relayoutWindow(on: workspace, .nonCancellable, forceTile: true) else {
            throw InitialTilingError.timeout
        }
        matched = true
    }
    return matched
}
