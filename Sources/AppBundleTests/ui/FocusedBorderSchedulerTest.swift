@testable import AppBundle
import AppKit
import Common
import Testing

private let defaultBorderStyle = FocusedBorderConfig(appBundleId: nil, rgb: 0x5E9EFF, width: 3)

private final class WindowToken {}
private enum AXReadFailure: Error { case failed }

private func appKitFrame(_ rect: Rect, mainHeight: CGFloat = 1000) -> CGRect {
    CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
}

@MainActor
private func waitForCount(
    _ expected: Int,
    timeout: Duration = .seconds(2),
    sourceLocation: SourceLocation = #_sourceLocation,
    currentCount: @MainActor () -> Int,
) async {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while true {
        let current = currentCount()
        if current >= expected { return }
        if clock.now >= deadline {
            Issue.record(
                "Timed out waiting for count \(expected); current count is \(current)",
                sourceLocation: sourceLocation,
            )
            return
        }
        await Task.yield()
    }
}

@MainActor
private final class ControlledAXRectReader {
    private(set) var requests: [FocusedBorderWindowState] = []
    private var continuations: [CheckedContinuation<Rect?, any Error>?] = []
    private var isClosed = false

    func read(_ state: FocusedBorderWindowState) async throws -> Rect? {
        if isClosed { throw CancellationError() }
        requests.append(state)
        continuations.append(nil)
        let index = requests.count - 1
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Rect?, any Error>) in
            continuations[index] = continuation
        }
    }

    func waitForRequestCount(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitForCount(count, sourceLocation: sourceLocation) { requests.count }
    }

    func complete(_ index: Int, with rect: Rect?) {
        guard let continuation = takeContinuation(index) else {
            Issue.record("No pending read at index \(index)")
            return
        }
        continuation.resume(returning: rect)
    }

    func fail(_ index: Int, error: any Error = AXReadFailure.failed) {
        guard let continuation = takeContinuation(index) else {
            Issue.record("No pending read at index \(index)")
            return
        }
        continuation.resume(throwing: error)
    }

    func failAllPending() {
        isClosed = true
        for index in requests.indices {
            if let continuation = continuations[index] {
                continuation.resume(throwing: CancellationError())
                continuations[index] = nil
            }
        }
    }

    private func takeContinuation(_ index: Int) -> CheckedContinuation<Rect?, any Error>? {
        guard continuations.indices.contains(index), let continuation = continuations[index] else { return nil }
        continuations[index] = nil
        return continuation
    }
}

@MainActor
private final class ControlledFocusQueries {
    private(set) var count = 0
    private var script: [FocusedBorderWindowKey?] = []
    private var scriptOffset = 0
    private var isManual = false
    private var isClosed = false
    private var continuations: [CheckedContinuation<FocusedBorderWindowKey?, Never>?] = []

    func setScript(_ keys: [FocusedBorderWindowKey?]) {
        script = keys
        scriptOffset = count
        isManual = false
    }

    func setManual() {
        isManual = true
        script = []
        scriptOffset = count
    }

    func query() async -> FocusedBorderWindowKey? {
        if isClosed { return nil }
        let index = count
        count += 1
        continuations.append(nil)
        if !isManual {
            let scriptIndex = index - scriptOffset
            return script.indices.contains(scriptIndex) ? script[scriptIndex] : nil
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<FocusedBorderWindowKey?, Never>) in
            continuations[index] = continuation
        }
    }

    func waitForQueryCount(_ expected: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitForCount(expected, sourceLocation: sourceLocation) { count }
    }

    func complete(_ index: Int, with key: FocusedBorderWindowKey?) {
        guard continuations.indices.contains(index), let continuation = continuations[index] else {
            Issue.record("No pending focus query at index \(index)")
            return
        }
        continuations[index] = nil
        continuation.resume(returning: key)
    }

    func close() {
        isClosed = true
        for index in continuations.indices {
            if let continuation = continuations[index] {
                continuation.resume(returning: nil)
                continuations[index] = nil
            }
        }
    }
}

@MainActor
private final class RecordingBorderOutput: FocusedBorderOutput {
    enum Event: Equatable {
        case show(windowNumber: Int, frame: CGRect, style: FocusedBorderConfig)
        case showWithFadeIn(windowNumber: Int, frame: CGRect, style: FocusedBorderConfig)
        case hide
    }

    private(set) var events: [Event] = []

    func show(windowNumber: Int, frame: CGRect, style: FocusedBorderConfig, fadeIn: Bool) {
        if fadeIn {
            events.append(.showWithFadeIn(windowNumber: windowNumber, frame: frame, style: style))
        } else {
            events.append(.show(windowNumber: windowNumber, frame: frame, style: style))
        }
    }

    func hide() {
        events.append(.hide)
    }

    func waitForEventCount(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitForCount(count, sourceLocation: sourceLocation) { events.count }
    }
}

@MainActor
private final class FakeBorderEnvironment: FocusedBorderSchedulerEnvironment {
    var isEnabled = true
    var hasAnyFocusedBorder = true
    var frontmostPid: Int32? = 1
    var mainMonitorHeight: CGFloat = 1000
    private(set) var windows: [FocusedBorderWindowKey: FocusedBorderWindowState] = [:]
    private var tokens: [FocusedBorderWindowKey: AnyObject] = [:]
    let reader = ControlledAXRectReader()
    let focusQueries = ControlledFocusQueries()

    func window(for key: FocusedBorderWindowKey) -> FocusedBorderWindowState? {
        windows[key]
    }

    func queryFocusedWindowKey() async -> FocusedBorderWindowKey? {
        await focusQueries.query()
    }

    func readAxRect(of state: FocusedBorderWindowState) async throws -> Rect? {
        try await reader.read(state)
    }

    @discardableResult
    func addWindow(
        pid: Int32 = 1,
        nativeWindowId: UInt32,
        windowId: UInt64? = nil,
        bundleId: String? = "app.one",
        style: FocusedBorderConfig? = defaultBorderStyle,
        visibleWorkspace: Bool = true,
        hiddenInCorner: Bool = false,
        globalFocused: Bool = false,
    ) -> FocusedBorderWindowState {
        let key = FocusedBorderWindowKey(pid: pid, nativeWindowId: nativeWindowId)
        let token = WindowToken()
        tokens[key] = token
        let state = FocusedBorderWindowState(
            key: key,
            windowId: OpaqueWindowId(windowId ?? UInt64(nativeWindowId)),
            windowObject: ObjectIdentifier(token),
            bundleId: bundleId,
            style: style,
            isVisibleWorkspace: visibleWorkspace,
            isHiddenInCorner: hiddenInCorner,
            isGlobalFocused: globalFocused,
        )
        windows[key] = state
        return state
    }

    @discardableResult
    func update(
        _ key: FocusedBorderWindowKey,
        windowId: OpaqueWindowId? = nil,
        windowObject: ObjectIdentifier? = nil,
        bundleId: String? = nil,
        style: FocusedBorderConfig? = nil,
        visibleWorkspace: Bool? = nil,
        hiddenInCorner: Bool? = nil,
        globalFocused: Bool? = nil,
    ) -> FocusedBorderWindowState {
        guard let current = windows[key] else {
            Issue.record("Unknown window key \(key)")
            return FocusedBorderWindowState(
                key: key,
                windowId: OpaqueWindowId(0),
                windowObject: ObjectIdentifier(WindowToken()),
                bundleId: nil,
                style: nil,
                isVisibleWorkspace: false,
                isHiddenInCorner: true,
                isGlobalFocused: false,
            )
        }
        let state = FocusedBorderWindowState(
            key: key,
            windowId: windowId ?? current.windowId,
            windowObject: windowObject ?? current.windowObject,
            bundleId: bundleId ?? current.bundleId,
            style: style ?? current.style,
            isVisibleWorkspace: visibleWorkspace ?? current.isVisibleWorkspace,
            isHiddenInCorner: hiddenInCorner ?? current.isHiddenInCorner,
            isGlobalFocused: globalFocused ?? current.isGlobalFocused,
        )
        windows[key] = state
        return state
    }
}

@MainActor
private final class BorderHarness {
    let environment: FakeBorderEnvironment
    let output: RecordingBorderOutput
    let scheduler: FocusedBorderScheduler

    init(
        focusRecheckInterval: Duration = .milliseconds(1),
        maxFocusChecks: Int = 4,
    ) {
        let environment = FakeBorderEnvironment()
        let output = RecordingBorderOutput()
        self.environment = environment
        self.output = output
        scheduler = FocusedBorderScheduler(
            environment: environment,
            output: output,
            focusRecheckInterval: focusRecheckInterval,
            maxFocusChecks: maxFocusChecks,
        )
    }

    @discardableResult
    func window(
        pid: Int32 = 1,
        native: UInt32,
        windowId: UInt64? = nil,
        bundleId: String? = "app.one",
        style: FocusedBorderConfig? = defaultBorderStyle,
        visibleWorkspace: Bool = true,
        hiddenInCorner: Bool = false,
        globalFocused: Bool = false,
    ) -> FocusedBorderWindowState {
        environment.addWindow(
            pid: pid,
            nativeWindowId: native,
            windowId: windowId,
            bundleId: bundleId,
            style: style,
            visibleWorkspace: visibleWorkspace,
            hiddenInCorner: hiddenInCorner,
            globalFocused: globalFocused,
        )
    }

    var reads: [FocusedBorderWindowState] { environment.reader.requests }
    var events: [RecordingBorderOutput.Event] { output.events }
    var focusQueryCount: Int { environment.focusQueries.count }

    func waitForReadCount(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await environment.reader.waitForRequestCount(count, sourceLocation: sourceLocation)
    }
    func waitForEventCount(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await output.waitForEventCount(count, sourceLocation: sourceLocation)
    }
    func waitForFocusQueryCount(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await environment.focusQueries.waitForQueryCount(count, sourceLocation: sourceLocation)
    }
    func scriptFocus(_ keys: [FocusedBorderWindowKey?]) { environment.focusQueries.setScript(keys) }
    func holdFocusQueries() { environment.focusQueries.setManual() }
    func completeFocusQuery(_ index: Int, with key: FocusedBorderWindowKey?) {
        environment.focusQueries.complete(index, with: key)
    }
    func completeRead(_ index: Int, _ rect: Rect?) { environment.reader.complete(index, with: rect) }
    func failRead(_ index: Int, error: any Error = AXReadFailure.failed) { environment.reader.fail(index, error: error) }
    func cleanup() {
        if scheduler.isSuspended {
            scheduler.overviewChanged(isActive: true)
        }
        environment.reader.failAllPending()
        environment.focusQueries.close()
    }
    func waitUntilNotSuspended(sourceLocation: SourceLocation = #_sourceLocation) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while scheduler.isSuspended {
            if clock.now >= deadline {
                Issue.record("Timed out waiting for scheduler to leave suspended state", sourceLocation: sourceLocation)
                return
            }
            await Task.yield()
        }
    }

    func drain() async {
        for _ in 0 ..< 16 {
            await Task.yield()
        }
    }
}

@MainActor
struct FocusedBorderSchedulerTest {
    @Test func fastFocusConfirmationShowsBeforeCorrection() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10, globalFocused: false)
        let rect = Rect(topLeftX: 100, topLeftY: 40, width: 300, height: 200)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        #expect(h.reads.map(\.key) == [a.key])
        h.completeRead(0, rect)
        await h.waitForEventCount(1)

        #expect(h.events == [
            .show(
                windowNumber: 10,
                frame: CGRect(x: 100, y: 760, width: 300, height: 200),
                style: defaultBorderStyle,
            ),
        ])
        #expect(h.reads.count == 1)
    }

    @Test func sameAppFocusSwitchStartsNewReadAndDiscardsStaleResults() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let b = h.window(native: 11)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectB = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)
        let rectA2 = Rect(topLeftX: 30, topLeftY: 40, width: 500, height: 350)
        let showB = RecordingBorderOutput.Event.show(
            windowNumber: 11,
            frame: appKitFrame(rectB),
            style: defaultBorderStyle,
        )
        let showA2 = RecordingBorderOutput.Event.show(
            windowNumber: 10,
            frame: appKitFrame(rectA2),
            style: defaultBorderStyle,
        )

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)

        h.scheduler.focusConfirmed(b.key)
        await h.waitForReadCount(2)
        #expect(h.reads.map(\.key) == [a.key, b.key])
        h.completeRead(1, rectB)
        await h.waitForEventCount(1)
        #expect(h.events == [showB])

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(3)
        await h.waitForEventCount(2)
        #expect(h.events == [showB, .hide])
        #expect(h.reads.map(\.key) == [a.key, b.key, a.key])
        h.completeRead(2, rectA2)
        await h.waitForEventCount(3)
        #expect(h.events == [showB, .hide, showA2])

        h.completeRead(0, rectA)
        await h.drain()
        #expect(h.events == [showB, .hide, showA2])
        #expect(h.reads.count == 3)
    }

    @Test func repeatedFocusConfirmationForDisplayedTargetDoesNotHide() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 15, topLeftY: 20, width: 320, height: 220)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(2)
        #expect(h.events == [.show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle)])
        h.completeRead(1, rect2)
        await h.waitForEventCount(2)

        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .show(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle),
        ])
    }

    @Test func focusConfirmedNilClearsDisplayedTarget() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect)
        await h.waitForEventCount(1)

        h.scheduler.focusConfirmed(nil)
        await h.waitForEventCount(2)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect), style: defaultBorderStyle),
            .hide,
        ])

        h.scheduler.geometryChanged(a.key)
        await h.drain()
        #expect(h.reads.count == 1)
    }

    @Test func newerFocusQueryCompletionWinsAndOlderCompletionIsIgnored() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let b = h.window(native: 11)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectB = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)
        let showA = RecordingBorderOutput.Event.show(windowNumber: 10, frame: appKitFrame(rectA), style: defaultBorderStyle)
        let showB = RecordingBorderOutput.Event.show(windowNumber: 11, frame: appKitFrame(rectB), style: defaultBorderStyle)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        let oldQuery = h.scheduler.beginFocusQuery()
        let newQuery = h.scheduler.beginFocusQuery()
        h.scheduler.completeFocusQuery(newQuery, key: b.key)
        await h.waitForReadCount(2)
        await h.waitForEventCount(2)
        h.scheduler.completeFocusQuery(oldQuery, key: nil)
        await h.drain()
        #expect(h.events == [showA, .hide])
        #expect(h.reads.count == 2)

        h.completeRead(1, rectB)
        await h.waitForEventCount(3)
        #expect(h.events == [showA, .hide, showB])

        h.scheduler.completeFocusQuery(oldQuery, key: a.key)
        await h.drain()
        #expect(h.events == [showA, .hide, showB])
        #expect(h.reads.count == 2)
    }

    @Test func olderFocusQueryCompletionCannotOverrideNewerCorrection() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10, globalFocused: true)
        let b = h.window(native: 11)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        let oldQuery = h.scheduler.beginFocusQuery()
        let correction = h.scheduler.beginCorrection()
        h.scheduler.completeCorrection(correction, nativeFocused: a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        h.scheduler.completeFocusQuery(oldQuery, key: b.key)
        await h.drain()
        #expect(h.events == [.show(windowNumber: 10, frame: appKitFrame(rectA), style: defaultBorderStyle)])
        #expect(h.reads.count == 1)
    }

    @Test func correctionRecoversAfterFocusQueryReturnsNilForUnregisteredWindow() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10, globalFocused: true)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectA2 = Rect(topLeftX: 30, topLeftY: 40, width: 500, height: 350)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        let query = h.scheduler.beginFocusQuery()
        h.scheduler.completeFocusQuery(query, key: nil)
        await h.waitForEventCount(2)
        #expect(h.events.last == .hide)

        let correction = h.scheduler.beginCorrection()
        h.scheduler.completeCorrection(correction, nativeFocused: a.key)
        await h.waitForReadCount(2)
        h.completeRead(1, rectA2)
        await h.waitForEventCount(3)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rectA), style: defaultBorderStyle),
            .hide,
            .show(windowNumber: 10, frame: appKitFrame(rectA2), style: defaultBorderStyle),
        ])
    }

    @Test func staleFailureDoesNotTouchNewTarget() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let b = h.window(native: 11)
        let rectB = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)
        let rectB2 = Rect(topLeftX: 25, topLeftY: 30, width: 450, height: 320)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.scheduler.focusConfirmed(b.key)
        await h.waitForReadCount(2)
        h.completeRead(1, rectB)
        await h.waitForEventCount(1)

        h.failRead(0)
        await h.drain()
        #expect(h.events == [.show(windowNumber: 11, frame: appKitFrame(rectB), style: defaultBorderStyle)])

        h.scheduler.geometryChanged(b.key)
        await h.waitForReadCount(3)
        h.completeRead(2, rectB2)
        await h.waitForEventCount(2)
        #expect(h.events == [
            .show(windowNumber: 11, frame: appKitFrame(rectB), style: defaultBorderStyle),
            .show(windowNumber: 11, frame: appKitFrame(rectB2), style: defaultBorderStyle),
        ])
    }

    @Test func currentReadFailureHidesAndCanRetry() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(2)
        h.failRead(1)
        await h.waitForEventCount(2)
        #expect(h.events.last == .hide)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(3)
        h.completeRead(2, rect2)
        await h.waitForEventCount(3)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .hide,
            .show(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle),
        ])
    }

    @Test func repeatedGeometryChangesCoalesceIntoOneFollowUpRead() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect0 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect1 = Rect(topLeftX: 15, topLeftY: 15, width: 320, height: 220)
        let rect2 = Rect(topLeftX: 40, topLeftY: 50, width: 500, height: 400)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect0)
        await h.waitForEventCount(1)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(2)
        h.scheduler.geometryChanged(a.key)
        h.scheduler.geometryChanged(a.key)
        h.scheduler.geometryChanged(a.key)
        await h.drain()
        #expect(h.reads.count == 2)

        h.completeRead(1, rect1)
        await h.waitForEventCount(2)
        await h.waitForReadCount(3)
        #expect(h.reads.count == 3)
        h.completeRead(2, rect2)
        await h.waitForEventCount(3)
        await h.drain()

        #expect(h.reads.count == 3)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect0), style: defaultBorderStyle),
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .show(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle),
        ])
    }

    @Test func unrelatedPidOrWindowEventsDoNotPreemptCurrentTarget() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let otherPidSameNative = h.window(pid: 2, native: 10)
        let samePidOtherWindow = h.window(native: 11, bundleId: "app.two")
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 15, topLeftY: 15, width: 320, height: 220)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(2)

        h.scheduler.geometryChanged(otherPidSameNative.key)
        h.scheduler.geometryChanged(samePidOtherWindow.key)
        h.scheduler.focusConfirmed(otherPidSameNative.key)
        await h.drain()
        #expect(h.reads.count == 2)
        #expect(h.events == [.show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle)])

        h.completeRead(1, rect2)
        await h.waitForEventCount(2)
        #expect(h.events.last == .show(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle))
    }

    @Test func invalidatingDisplayedTargetHidesAndDropsLateRead() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(2)
        h.scheduler.invalidate(a.key)
        await h.waitForEventCount(2)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .hide,
        ])

        h.completeRead(1, rect2)
        h.scheduler.geometryChanged(a.key)
        await h.drain()
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .hide,
        ])
        #expect(h.reads.count == 2)
    }

    @Test func completionRechecksVisibility() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(2)
        h.environment.update(a.key, hiddenInCorner: true)
        h.completeRead(1, rect2)
        await h.waitForEventCount(2)
        await h.drain()

        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .hide,
        ])
        h.scheduler.geometryChanged(a.key)
        await h.drain()
        #expect(h.reads.count == 2)
    }

    @Test func invalidGeometryHidesAndRecoversOnNextGeometryChange() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(2)
        h.completeRead(1, Rect(topLeftX: 0, topLeftY: 0, width: 0, height: 100))
        await h.waitForEventCount(2)
        #expect(h.events.last == .hide)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(3)
        h.completeRead(2, rect2)
        await h.waitForEventCount(3)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .hide,
            .show(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle),
        ])
    }

    @Test func replacedWindowObjectInvalidatesInFlightRead() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let replacement = WindowToken()
        let rect = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.environment.update(a.key, windowObject: ObjectIdentifier(replacement))
        h.completeRead(0, rect)
        await h.drain()

        #expect(h.events.isEmpty)
        #expect(h.reads.count == 1)
    }

    @Test func geometryChangeForReplacedWindowObjectDoesNotReadOrDrawWithoutFocusConfirmation() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let replacement = WindowToken()
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.environment.update(a.key, windowObject: ObjectIdentifier(replacement))
        h.scheduler.geometryChanged(a.key)
        await h.waitForEventCount(2)
        await h.drain()
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .hide,
        ])
        #expect(h.reads.count == 1)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(2)
        h.completeRead(1, rect2)
        await h.waitForEventCount(3)
        #expect(h.events.last == .show(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle))
    }

    @Test func styleFilteringSkipsAXAndHides() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10, bundleId: "app.one", style: defaultBorderStyle)
        let mismatchedStyle = FocusedBorderConfig(appBundleId: "app.one", rgb: 0xFF0000, width: 4)
        let b = h.window(native: 11, bundleId: "app.two", style: mismatchedStyle)
        let c = h.window(native: 12, style: nil)
        let matchingStyle = FocusedBorderConfig(appBundleId: "app.two", rgb: 0x00FF00, width: 6)
        let d = h.window(native: 13, bundleId: "app.two", style: matchingStyle)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectD = Rect(topLeftX: 30, topLeftY: 40, width: 500, height: 350)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        h.scheduler.focusConfirmed(b.key)
        await h.waitForEventCount(2)
        h.scheduler.focusConfirmed(c.key)
        await h.drain()
        #expect(h.reads.count == 1)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rectA), style: defaultBorderStyle),
            .hide,
        ])

        h.scheduler.focusConfirmed(d.key)
        await h.waitForReadCount(2)
        h.completeRead(1, rectD)
        await h.waitForEventCount(3)
        #expect(h.events.last == .show(windowNumber: 13, frame: appKitFrame(rectD), style: matchingStyle))
        #expect(h.reads.map(\.key) == [a.key, d.key])
    }

    @Test func hiddenInvisibleUnregisteredAndWrongProcessWindowsAreNotTargets() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let hidden = h.window(native: 11, hiddenInCorner: true)
        let invisible = h.window(native: 12, visibleWorkspace: false)
        let unregisteredKey = FocusedBorderWindowKey(pid: 1, nativeWindowId: 99)
        let otherProcess = h.window(pid: 2, native: 10)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        h.scheduler.focusConfirmed(hidden.key)
        await h.waitForEventCount(2)
        h.scheduler.focusConfirmed(invisible.key)
        h.scheduler.focusConfirmed(unregisteredKey)
        h.scheduler.focusConfirmed(otherProcess.key)
        await h.drain()
        #expect(h.reads.count == 1)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rectA), style: defaultBorderStyle),
            .hide,
        ])
    }

    @Test func disableHidesAndQueuesNothing() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(2)
        h.environment.isEnabled = false
        h.scheduler.invalidateAll()
        await h.waitForEventCount(2)
        h.completeRead(1, rect2)
        await h.drain()
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .hide,
        ])

        h.scheduler.focusConfirmed(a.key)
        h.scheduler.geometryChanged(a.key)
        let token = h.scheduler.beginCorrection()
        h.scheduler.completeCorrection(token, nativeFocused: a.key)
        await h.drain()
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .hide,
        ])
        #expect(h.reads.count == 2)
    }

    @Test func correctionInitializesStrictFocusAndIgnoresNonGlobalFocus() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let nonGlobal = h.window(native: 10, globalFocused: false)
        let focused = h.window(native: 11, globalFocused: true)
        let rect = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        let invalidToken = h.scheduler.beginCorrection()
        h.scheduler.completeCorrection(invalidToken, nativeFocused: nonGlobal.key)
        await h.drain()
        #expect(h.reads.isEmpty)
        #expect(h.events.isEmpty)

        let token = h.scheduler.beginCorrection()
        h.scheduler.completeCorrection(token, nativeFocused: focused.key)
        await h.waitForReadCount(1)
        #expect(h.reads.map(\.key) == [focused.key])
        h.completeRead(0, rect)
        await h.waitForEventCount(1)
        #expect(h.events == [.show(windowNumber: 11, frame: appKitFrame(rect), style: defaultBorderStyle)])
    }

    @Test func staleCorrectionCannotOverwriteOrHideNewFocus() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10, globalFocused: true)
        let b = h.window(native: 11, globalFocused: false)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectB = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)
        let rectA2 = Rect(topLeftX: 30, topLeftY: 40, width: 500, height: 350)
        let showA = RecordingBorderOutput.Event.show(windowNumber: 10, frame: appKitFrame(rectA), style: defaultBorderStyle)
        let showB = RecordingBorderOutput.Event.show(windowNumber: 11, frame: appKitFrame(rectB), style: defaultBorderStyle)
        let showA2 = RecordingBorderOutput.Event.show(windowNumber: 10, frame: appKitFrame(rectA2), style: defaultBorderStyle)

        let initial = h.scheduler.beginCorrection()
        h.scheduler.completeCorrection(initial, nativeFocused: a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        let stale = h.scheduler.beginCorrection()
        h.scheduler.focusConfirmed(b.key)
        await h.waitForReadCount(2)
        await h.waitForEventCount(2)
        h.completeRead(1, rectB)
        await h.waitForEventCount(3)
        #expect(h.events == [showA, .hide, showB])

        h.scheduler.completeCorrection(stale, nativeFocused: a.key)
        await h.drain()
        #expect(h.reads.count == 2)
        #expect(h.events == [showA, .hide, showB])

        let staleNil = h.scheduler.beginCorrection()
        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(3)
        await h.waitForEventCount(4)
        h.completeRead(2, rectA2)
        await h.waitForEventCount(5)
        #expect(h.events == [showA, .hide, showB, .hide, showA2])

        h.scheduler.completeCorrection(staleNil, nativeFocused: nil)
        await h.drain()
        #expect(h.reads.count == 3)
        #expect(h.events == [showA, .hide, showB, .hide, showA2])
    }

    @Test func newerCorrectionCompletingFirstInvalidatesOlderCorrection() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10, globalFocused: true)
        let b = h.window(native: 11, globalFocused: true)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let showA = RecordingBorderOutput.Event.show(windowNumber: 10, frame: appKitFrame(rectA), style: defaultBorderStyle)

        let oldToken = h.scheduler.beginCorrection()
        let newToken = h.scheduler.beginCorrection()
        h.scheduler.completeCorrection(newToken, nativeFocused: a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)
        #expect(h.events == [showA])

        h.scheduler.completeCorrection(oldToken, nativeFocused: b.key)
        await h.drain()
        #expect(h.reads.count == 1)
        #expect(h.events == [showA])
    }

    @Test func overviewEnterHidesImmediatelyAndBlocksRefreshUntilExit() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let b = h.window(native: 11)
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle),
            .hide,
        ])
        #expect(h.scheduler.isSuspended)

        let staleQuery = h.scheduler.beginFocusQuery()
        let staleCorrection = h.scheduler.beginCorrection()
        h.scheduler.geometryChanged(a.key)
        h.scheduler.focusConfirmed(b.key)
        h.scheduler.invalidate(a.key)
        h.scheduler.invalidateAll()
        h.scheduler.completeFocusQuery(staleQuery, key: b.key)
        h.scheduler.completeCorrection(staleCorrection, nativeFocused: a.key)
        await h.drain()
        #expect(h.events.count == 2)
        #expect(h.reads.count == 1)
        #expect(h.focusQueryCount == 0)

        h.scriptFocus([a.key, a.key])
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForReadCount(2)
        #expect(h.focusQueryCount == 2)
        #expect(!h.scheduler.isSuspended)
        h.completeRead(1, rect2)
        await h.waitForEventCount(3)
        #expect(h.events.last == .showWithFadeIn(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle))

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(3)
        h.completeRead(2, rect1)
        await h.waitForEventCount(4)
        #expect(h.events.last == .show(windowNumber: 10, frame: appKitFrame(rect1), style: defaultBorderStyle))

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(4)
        h.completeRead(3, rect2)
        await h.waitForEventCount(5)
        #expect(h.events.last == .show(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle))
    }

    @Test func overviewExitRequiresTwoMatchingNativeFocusChecks() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 30, topLeftY: 40, width: 500, height: 350)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.holdFocusQueries()
        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForFocusQueryCount(1)

        // One native focus sample is not enough to bring the border back.
        h.completeFocusQuery(0, with: a.key)
        await h.drain()
        #expect(h.reads.count == 1)
        #expect(h.events.count == 2)

        // The matching second sample confirms stable focus.
        await h.waitForFocusQueryCount(2)
        h.completeFocusQuery(1, with: a.key)
        await h.waitForReadCount(2)
        h.completeRead(1, rect2)
        await h.waitForEventCount(3)
        #expect(h.events.last == .showWithFadeIn(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle))
        #expect(h.focusQueryCount == 2)
    }

    @Test func overviewExitUsesFocusChangedDuringOverview() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let b = h.window(pid: 2, native: 20)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectB = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        h.environment.frontmostPid = 2
        h.scriptFocus([b.key, b.key])
        h.scheduler.overviewChanged(isActive: false)

        await h.waitForReadCount(2)
        #expect(h.reads.map(\.key) == [a.key, b.key])
        #expect(h.focusQueryCount == 2)
        h.completeRead(1, rectB)
        await h.waitForEventCount(3)
        #expect(h.events.last == .showWithFadeIn(windowNumber: 20, frame: appKitFrame(rectB), style: defaultBorderStyle))
    }

    @Test func overviewExitRetriesWhenFocusChangesThenStabilizes() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let b = h.window(native: 11)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectB = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        h.holdFocusQueries()
        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForFocusQueryCount(1)
        h.completeFocusQuery(0, with: a.key)
        await h.waitForFocusQueryCount(2)
        h.completeFocusQuery(1, with: b.key)
        await h.waitForFocusQueryCount(3)
        h.completeFocusQuery(2, with: b.key)

        await h.waitForReadCount(2)
        #expect(h.reads.map(\.key) == [a.key, b.key])
        #expect(h.focusQueryCount == 3)
        h.completeRead(1, rectB)
        await h.waitForEventCount(3)
        #expect(h.events.last == .showWithFadeIn(windowNumber: 11, frame: appKitFrame(rectB), style: defaultBorderStyle))
    }

    @Test func overviewExitKeepsCheckingTransientNilFocusUntilBudget() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect)
        await h.waitForEventCount(1)

        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        h.scriptFocus([nil, nil, a.key, a.key])
        h.scheduler.overviewChanged(isActive: false)

        await h.waitForFocusQueryCount(4)
        await h.waitForReadCount(2)
        #expect(h.focusQueryCount == 4)
        h.completeRead(1, rect)
        await h.waitForEventCount(3)
        #expect(h.events.last == .showWithFadeIn(windowNumber: 10, frame: appKitFrame(rect), style: defaultBorderStyle))
    }

    @Test func overviewExitRetryLimitStopsWithoutShowingUnstableWindow() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let b = h.window(native: 11)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectA2 = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        h.scriptFocus([a.key, b.key, a.key, b.key, a.key, b.key])
        h.scheduler.overviewChanged(isActive: false)

        await h.waitForFocusQueryCount(4)
        await h.waitUntilNotSuspended()
        _ = try? await Task.sleep(for: .milliseconds(20))
        #expect(h.focusQueryCount == 4)
        #expect(h.reads.count == 1)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rectA), style: defaultBorderStyle),
            .hide,
        ])

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(2)
        h.completeRead(1, rectA2)
        await h.waitForEventCount(3)
        #expect(h.events.last == .show(windowNumber: 10, frame: appKitFrame(rectA2), style: defaultBorderStyle))
    }

    @Test func overviewExitWithoutAnyConfiguredBorderDoesNotQueryFocus() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        h.environment.hasAnyFocusedBorder = false

        h.scheduler.overviewChanged(isActive: true)
        h.scheduler.overviewChanged(isActive: false)
        await h.drain()
        _ = try? await Task.sleep(for: .milliseconds(20))
        #expect(h.focusQueryCount == 0)
        #expect(h.reads.isEmpty)
        #expect(h.events.isEmpty)

        h.environment.hasAnyFocusedBorder = true
        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect)
        await h.waitForEventCount(1)
        #expect(h.events == [.show(windowNumber: 10, frame: appKitFrame(rect), style: defaultBorderStyle)])
        #expect(h.focusQueryCount == 0)
    }

    @Test func overviewExitWithNoMatchingWindowStaysHiddenAndLaterFocusDoesNotFade() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let noStyle = h.window(native: 12, style: nil)
        let d = h.window(native: 13)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectD = Rect(topLeftX: 30, topLeftY: 40, width: 500, height: 350)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        h.holdFocusQueries()
        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForFocusQueryCount(1)
        h.completeFocusQuery(0, with: noStyle.key)
        await h.waitForFocusQueryCount(2)
        h.completeFocusQuery(1, with: noStyle.key)
        await h.waitUntilNotSuspended()
        #expect(h.reads.count == 1)
        #expect(h.events.count == 2)

        h.scheduler.focusConfirmed(d.key)
        await h.waitForReadCount(2)
        h.completeRead(1, rectD)
        await h.waitForEventCount(3)
        #expect(h.events.last == .show(windowNumber: 13, frame: appKitFrame(rectD), style: defaultBorderStyle))
    }

    @Test func overviewExitWithNilFocusStaysHiddenAfterBudget() async {
        let h = BorderHarness(focusRecheckInterval: .milliseconds(1), maxFocusChecks: 2)
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        h.scriptFocus([nil, nil])
        h.scheduler.overviewChanged(isActive: true)
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForFocusQueryCount(2)
        await h.waitUntilNotSuspended()
        #expect(h.focusQueryCount == 2)
        #expect(h.reads.isEmpty)
        #expect(h.events.isEmpty)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect)
        await h.waitForEventCount(1)
        #expect(h.events.last == .show(windowNumber: 10, frame: appKitFrame(rect), style: defaultBorderStyle))
    }

    @Test func overviewReenterCancelsPendingRestoreAndNextExitStartsFresh() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let b = h.window(native: 11)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectB = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        h.holdFocusQueries()
        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForFocusQueryCount(1)

        h.scheduler.overviewChanged(isActive: true)
        h.completeFocusQuery(0, with: a.key)
        await h.drain()
        #expect(h.reads.count == 1)
        #expect(h.events.count == 2)

        h.scheduler.overviewChanged(isActive: false)
        await h.waitForFocusQueryCount(2)
        h.completeFocusQuery(1, with: b.key)
        await h.waitForFocusQueryCount(3)
        h.completeFocusQuery(2, with: b.key)
        await h.waitForReadCount(2)
        h.completeRead(1, rectB)
        await h.waitForEventCount(3)
        #expect(h.events.last == .showWithFadeIn(windowNumber: 11, frame: appKitFrame(rectB), style: defaultBorderStyle))
        #expect(h.focusQueryCount == 3)
    }

    @Test func overviewReenterDuringFocusRecheckIntervalCancelsRestore() async {
        let h = BorderHarness(focusRecheckInterval: .seconds(60), maxFocusChecks: 4)
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect)
        await h.waitForEventCount(1)

        h.scriptFocus([a.key, a.key])
        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForFocusQueryCount(1)
        h.scheduler.overviewChanged(isActive: true)
        await h.drain()
        #expect(h.focusQueryCount == 1)
        #expect(h.reads.count == 1)
        #expect(h.events.count == 2)
    }

    @Test func overviewResumeDiscardsFocusQueriesAndCorrectionsFromBeforeBoundaries() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10, globalFocused: true)
        let b = h.window(native: 11, globalFocused: true)
        let rectA = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rectB = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rectA)
        await h.waitForEventCount(1)

        let staleQuery = h.scheduler.beginFocusQuery()
        let staleCorrection = h.scheduler.beginCorrection()
        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        let pausedCorrection = h.scheduler.beginCorrection()
        let pausedQuery = h.scheduler.beginFocusQuery()

        h.scriptFocus([b.key, b.key])
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForReadCount(2)
        h.completeRead(1, rectB)
        await h.waitForEventCount(3)
        #expect(h.events.last == .showWithFadeIn(windowNumber: 11, frame: appKitFrame(rectB), style: defaultBorderStyle))

        h.scheduler.completeFocusQuery(staleQuery, key: a.key)
        h.scheduler.completeFocusQuery(pausedQuery, key: a.key)
        h.scheduler.completeCorrection(staleCorrection, nativeFocused: a.key)
        h.scheduler.completeCorrection(pausedCorrection, nativeFocused: a.key)
        await h.drain()
        #expect(h.events.count == 3)
        #expect(h.reads.count == 2)
    }

    @Test func overviewDiscardsStaleGeometryReadAcrossPause() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect1 = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)
        let rect2 = Rect(topLeftX: 20, topLeftY: 20, width: 400, height: 300)
        let staleRect = Rect(topLeftX: 50, topLeftY: 60, width: 600, height: 400)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect1)
        await h.waitForEventCount(1)

        h.scheduler.geometryChanged(a.key)
        await h.waitForReadCount(2)

        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        h.scriptFocus([a.key, a.key])
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForReadCount(3)

        h.completeRead(1, staleRect)
        await h.drain()
        #expect(h.events.count == 2)
        #expect(h.events.last == .hide)

        h.completeRead(2, rect2)
        await h.waitForEventCount(3)
        #expect(h.events.last == .showWithFadeIn(windowNumber: 10, frame: appKitFrame(rect2), style: defaultBorderStyle))
        #expect(h.reads.count == 3)
    }

    @Test func overviewRepeatedEventsAreIdempotent() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        h.scheduler.overviewChanged(isActive: false)
        h.scheduler.overviewChanged(isActive: false)
        await h.drain()
        #expect(h.focusQueryCount == 0)
        #expect(h.events.isEmpty)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect)
        await h.waitForEventCount(1)

        h.scriptFocus([a.key, a.key, a.key, a.key])
        h.scheduler.overviewChanged(isActive: true)
        h.scheduler.overviewChanged(isActive: true)
        await h.waitForEventCount(2)
        #expect(h.events == [
            .show(windowNumber: 10, frame: appKitFrame(rect), style: defaultBorderStyle),
            .hide,
        ])

        h.scheduler.overviewChanged(isActive: false)
        h.scheduler.overviewChanged(isActive: false)
        await h.waitForReadCount(2)
        h.completeRead(1, rect)
        await h.waitForEventCount(3)
        await h.drain()
        #expect(h.focusQueryCount == 2)
        #expect(h.events.count == 3)
        #expect(h.events.last == .showWithFadeIn(windowNumber: 10, frame: appKitFrame(rect), style: defaultBorderStyle))
    }

    @Test func normalFocusPathDoesNotQueryOverviewFocusStability() async {
        let h = BorderHarness()
        defer { h.cleanup() }
        let a = h.window(native: 10)
        let rect = Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200)

        h.scheduler.focusConfirmed(a.key)
        await h.waitForReadCount(1)
        h.completeRead(0, rect)
        await h.waitForEventCount(1)
        #expect(h.focusQueryCount == 0)
        #expect(h.events == [.show(windowNumber: 10, frame: appKitFrame(rect), style: defaultBorderStyle)])
    }
}
