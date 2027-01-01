import AppKit
import Common

struct FocusedBorderWindowKey: Hashable, Sendable {
    let pid: Int32
    let nativeWindowId: UInt32
}

struct FocusedBorderWindowState: Sendable {
    let key: FocusedBorderWindowKey
    let windowId: OpaqueWindowId
    let windowObject: ObjectIdentifier
    let bundleId: String?
    let style: FocusedBorderConfig?
    let isVisibleWorkspace: Bool
    let isHiddenInCorner: Bool
    let isGlobalFocused: Bool
}

struct FocusedBorderCorrectionToken: Equatable, Sendable {
    fileprivate let sequence: UInt64
}

struct FocusedBorderFocusToken: Sendable {
    fileprivate let sequence: UInt64
}

@MainActor
protocol FocusedBorderSchedulerEnvironment: AnyObject {
    var isEnabled: Bool { get }
    var frontmostPid: Int32? { get }
    var mainMonitorHeight: CGFloat { get }
    func window(for key: FocusedBorderWindowKey) -> FocusedBorderWindowState?
    func readAxRect(of state: FocusedBorderWindowState) async throws -> Rect?
}

@MainActor
protocol FocusedBorderOutput: AnyObject {
    func show(windowNumber: Int, frame: CGRect, style: FocusedBorderConfig)
    func hide()
}

@MainActor
final class FocusedBorderScheduler {
    private struct Target {
        let key: FocusedBorderWindowKey
        var state: FocusedBorderWindowState
        var pendingGeometry = false
    }

    private let environment: any FocusedBorderSchedulerEnvironment
    private let output: any FocusedBorderOutput

    private var target: Target?
    private var isShown = false
    private var nextReadID: UInt64 = 0
    private var activeReadID: UInt64?
    private var activeReadTask: Task<Void, Never>?
    private var nextSequence: UInt64 = 0
    private var activeCorrection: FocusedBorderCorrectionToken?
    private var latestFocusQuerySequence: UInt64?
    private var queryBarrier: UInt64 = 0

    init(environment: any FocusedBorderSchedulerEnvironment, output: any FocusedBorderOutput) {
        self.environment = environment
        self.output = output
    }

    func beginFocusQuery() -> FocusedBorderFocusToken {
        nextSequence &+= 1
        activeCorrection = nil
        latestFocusQuerySequence = nextSequence
        return FocusedBorderFocusToken(sequence: nextSequence)
    }

    func completeFocusQuery(_ token: FocusedBorderFocusToken, key: FocusedBorderWindowKey?) {
        guard token.sequence == latestFocusQuerySequence, token.sequence > queryBarrier else { return }
        latestFocusQuerySequence = nil
        applyFocus(key)
    }

    func focusConfirmed(_ key: FocusedBorderWindowKey?) {
        guard environment.isEnabled else {
            invalidateAll()
            return
        }
        if let key, key.pid != environment.frontmostPid { return }
        let token = beginFocusQuery()
        completeFocusQuery(token, key: key)
    }

    func geometryChanged(_ key: FocusedBorderWindowKey) {
        guard environment.isEnabled else {
            invalidateAll()
            return
        }
        guard let target, target.key == key else { return }
        guard let state = validState(for: key, requireGlobalFocus: false),
              sameIdentity(target.state, state)
        else {
            clearTarget()
            return
        }
        if activeReadID != nil {
            self.target?.pendingGeometry = true
            return
        }
        self.target?.state = state
        self.target?.pendingGeometry = false
        startRead(for: state)
    }

    func invalidate(_ key: FocusedBorderWindowKey) {
        guard target?.key == key else { return }
        invalidateState()
    }

    func invalidate(pid: Int32) {
        guard let key = target?.key, key.pid == pid else { return }
        invalidate(key)
    }

    func invalidateAll() {
        invalidateState()
    }

    func beginCorrection() -> FocusedBorderCorrectionToken {
        nextSequence &+= 1
        let token = FocusedBorderCorrectionToken(sequence: nextSequence)
        activeCorrection = token
        return token
    }

    func completeCorrection(_ token: FocusedBorderCorrectionToken, nativeFocused: FocusedBorderWindowKey?) {
        guard activeCorrection == token else { return }
        activeCorrection = nil
        queryBarrier = max(queryBarrier, token.sequence)
        guard environment.isEnabled else {
            invalidateAll()
            return
        }
        guard let key = nativeFocused,
              key.pid == environment.frontmostPid,
              let state = validState(for: key, requireGlobalFocus: true)
        else {
            clearTarget()
            return
        }
        applyConfirmed(state)
    }

    private func applyFocus(_ key: FocusedBorderWindowKey?) {
        guard environment.isEnabled else {
            invalidateAll()
            return
        }
        guard let key else {
            clearTarget()
            return
        }
        guard key.pid == environment.frontmostPid else { return }
        guard let state = validState(for: key, requireGlobalFocus: false) else {
            clearTarget()
            return
        }
        applyConfirmed(state)
    }

    private func applyConfirmed(_ state: FocusedBorderWindowState) {
        if let target, sameIdentity(target.state, state) {
            self.target?.state = state
            if activeReadID != nil {
                self.target?.pendingGeometry = true
            } else {
                self.target?.pendingGeometry = false
                startRead(for: state)
            }
            return
        }
        clearTarget()
        target = Target(key: state.key, state: state)
        startRead(for: state)
    }

    private func startRead(for state: FocusedBorderWindowState) {
        guard let target, target.key == state.key, sameIdentity(target.state, state) else { return }
        nextReadID &+= 1
        let readID = nextReadID
        activeReadID = readID
        activeReadTask = Task.startUnstructured { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let result: Result<Rect?, any Error>
            do {
                result = .success(try await environment.readAxRect(of: state))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            finishRead(key: state.key, readID: readID, snapshot: state, result: result)
        }
    }

    private func finishRead(
        key: FocusedBorderWindowKey,
        readID: UInt64,
        snapshot: FocusedBorderWindowState,
        result: Result<Rect?, any Error>,
    ) {
        guard let target, target.key == key, activeReadID == readID else { return }
        activeReadID = nil
        activeReadTask = nil
        guard environment.isEnabled else {
            invalidateAll()
            return
        }
        guard let current = validState(for: key, requireGlobalFocus: false),
              sameIdentity(current, snapshot)
        else {
            clearTarget()
            return
        }
        self.target?.state = current
        switch result {
            case .failure:
                hideIfShown() // Keep the valid target so the next geometry event can retry.
            case .success(let rect?):
                if rect.width > 0, rect.height > 0, key.nativeWindowId > 0, let style = current.style {
                    let frame = CGRect(
                        x: rect.minX,
                        y: environment.mainMonitorHeight - rect.maxY,
                        width: rect.width,
                        height: rect.height,
                    )
                    output.show(windowNumber: Int(key.nativeWindowId), frame: frame, style: style)
                    isShown = true
                } else {
                    hideIfShown()
                }
            case .success(nil):
                hideIfShown()
        }
        startPendingGeometryIfNeeded()
    }

    private func startPendingGeometryIfNeeded() {
        guard let target, target.pendingGeometry, activeReadID == nil else { return }
        self.target?.pendingGeometry = false
        guard let state = validState(for: target.key, requireGlobalFocus: false),
              sameIdentity(target.state, state)
        else {
            clearTarget()
            return
        }
        self.target?.state = state
        startRead(for: state)
    }

    private func validState(
        for key: FocusedBorderWindowKey,
        requireGlobalFocus: Bool,
    ) -> FocusedBorderWindowState? {
        guard environment.isEnabled,
              key.pid == environment.frontmostPid,
              let state = environment.window(for: key),
              state.key == key,
              let style = state.style,
              style.appBundleId == nil || style.appBundleId == state.bundleId,
              state.isVisibleWorkspace,
              !state.isHiddenInCorner,
              !requireGlobalFocus || state.isGlobalFocused
        else { return nil }
        return state
    }

    private func sameIdentity(_ lhs: FocusedBorderWindowState, _ rhs: FocusedBorderWindowState) -> Bool {
        lhs.key == rhs.key && lhs.windowId == rhs.windowId && lhs.windowObject == rhs.windowObject
    }

    private func hideIfShown() {
        if isShown {
            isShown = false
            output.hide()
        }
    }

    private func invalidateState() {
        nextSequence &+= 1
        queryBarrier = nextSequence
        latestFocusQuerySequence = nil
        activeCorrection = nil
        clearTarget()
    }

    private func clearTarget() {
        target = nil
        activeReadID = nil
        activeReadTask?.cancel()
        activeReadTask = nil
        hideIfShown()
    }
}
