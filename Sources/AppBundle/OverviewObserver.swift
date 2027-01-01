import AppKit
import Common

enum DockOverviewNotification: String, CaseIterable, Equatable, Sendable {
    case showFrontWindows = "AXExposeShowFrontWindows"
    case showAllWindows = "AXExposeShowAllWindows"
    case exit = "AXExposeExit"
}

@MainActor
protocol DockOverviewSubscription: AnyObject {
    func subscribe(_ notification: DockOverviewNotification) -> Bool
    func unsubscribe(_ notification: DockOverviewNotification)
    func activate(onNotification: @escaping @MainActor (DockOverviewNotification) -> Void)
    func deactivate()
}

@MainActor
final class OverviewObserver {
    private struct Binding {
        let pid: pid_t
        let generation: UInt64
        let subscription: any DockOverviewSubscription
        let subscribed: [DockOverviewNotification]
    }

    static let shared = OverviewObserver(
        makeSubscription: { pid in
            guard let subscription = DockAXObserverSubscription(pid: pid) else { return nil }
            return subscription
        },
        currentDockPid: {
            NSWorkspace.shared.runningApplications
                .first(where: { $0.bundleIdentifier == dockAppBundleId })?
                .processIdentifier
        },
        onOverviewChanged: { FocusedBorder.overviewChanged(isActive: $0) },
    )

    private let makeSubscription: @MainActor (pid_t) -> (any DockOverviewSubscription)?
    private let currentDockPid: @MainActor () -> pid_t?
    private let onOverviewChanged: @MainActor (Bool) -> Void

    private var binding: Binding?
    private var nextGeneration: UInt64 = 0
    private var runningApplicationsObservation: NSKeyValueObservation?

    init(
        makeSubscription: @escaping @MainActor (pid_t) -> (any DockOverviewSubscription)?,
        currentDockPid: @escaping @MainActor () -> pid_t?,
        onOverviewChanged: @escaping @MainActor (Bool) -> Void,
    ) {
        self.makeSubscription = makeSubscription
        self.currentDockPid = currentDockPid
        self.onOverviewChanged = onOverviewChanged
    }

    static func initObserver() {
        guard !isUnitTest else { return }
        shared.startObservingDock()
    }

    func startObservingDock() {
        guard runningApplicationsObservation == nil else { return }
        // Dock is a background app, so NSWorkspace launch/terminate notifications are unreliable.
        // Observe the running apps list and reconcile against the actual current Dock PID on the main thread.
        runningApplicationsObservation = NSWorkspace.shared.observe(
            \.runningApplications,
            options: [.initial, .new],
        ) { [weak self] _, _ in
            reconcileDockBindingOnMainThread(self)
        }
    }

    func reconcileDockBinding() {
        let dockPid = currentDockPid()
        guard dockPid != binding?.pid else { return }
        stopCurrentBinding()
        if let dockPid, dockPid > 0 {
            bind(pid: dockPid)
        }
    }

    private func bind(pid: pid_t) {
        nextGeneration &+= 1
        let generation = nextGeneration
        guard let subscription = makeSubscription(pid) else { return }
        var subscribed: [DockOverviewNotification] = []
        for notification in dockOverviewRegistrationOrder {
            guard subscription.subscribe(notification) else {
                for subscribedNotification in subscribed.reversed() {
                    subscription.unsubscribe(subscribedNotification)
                }
                return
            }
            subscribed.append(notification)
        }
        binding = Binding(pid: pid, generation: generation, subscription: subscription, subscribed: subscribed)
        subscription.activate { [weak self] notification in
            self?.receive(notification, generation: generation)
        }
    }

    private func receive(_ notification: DockOverviewNotification, generation: UInt64) {
        guard binding?.generation == generation else { return }
        switch notification {
            case .showFrontWindows, .showAllWindows:
                onOverviewChanged(true)
            case .exit:
                onOverviewChanged(false)
        }
    }

    private func stopCurrentBinding() {
        guard let binding else { return }
        self.binding = nil
        for notification in binding.subscribed.reversed() {
            binding.subscription.unsubscribe(notification)
        }
        binding.subscription.deactivate()
        onOverviewChanged(false)
    }
}

private let dockAppBundleId = "com.apple.dock"

private func reconcileDockBindingOnMainThread(_ observer: OverviewObserver?) {
    if Thread.isMainThread {
        MainActor.assumeIsolated {
            guard let observer else { return }
            observer.reconcileDockBinding()
        }
    } else {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let observer else { return }
                observer.reconcileDockBinding()
            }
        }
    }
}

// Register AXExposeExit first so a failed exit registration can roll back before
// the overview ever hides the border. Only the two overview enter notifications
// are subscribed; AXExposeShowDesktop and other Dock notifications are ignored.
private let dockOverviewRegistrationOrder: [DockOverviewNotification] = [
    .exit,
    .showFrontWindows,
    .showAllWindows,
]

@MainActor
private var activeDockOverviewSubscription: DockAXObserverSubscription?

private func dockOverviewObserverCallback(
    _ observer: AXObserver,
    _: AXUIElement,
    _ notification: CFString,
    _: UnsafeMutableRawPointer?,
) {
    guard let notification = DockOverviewNotification(rawValue: notification as String) else { return }
    let observerId = ObjectIdentifier(observer)
    MainActor.assumeIsolated {
        guard let subscription = activeDockOverviewSubscription else { return }
        subscription.receive(notification, observerId: observerId)
    }
}

@MainActor
private final class DockAXObserverSubscription: DockOverviewSubscription {
    private let observer: AXObserver
    private let observerId: ObjectIdentifier
    private let element: AXUIElement
    private var onNotification: (@MainActor (DockOverviewNotification) -> Void)?

    init?(pid: pid_t) {
        var observer: AXObserver?
        guard unsafe AXObserverCreate(pid, dockOverviewObserverCallback, &observer) == .success,
              let observer
        else { return nil }
        self.observer = observer
        observerId = ObjectIdentifier(observer)
        element = AXUIElementCreateApplication(pid)
    }

    func subscribe(_ notification: DockOverviewNotification) -> Bool {
        AXObserverAddNotification(observer, element, notification.rawValue as CFString, nil) == .success
    }

    func unsubscribe(_ notification: DockOverviewNotification) {
        AXObserverRemoveNotification(observer, element, notification.rawValue as CFString)
    }

    func activate(onNotification: @escaping @MainActor (DockOverviewNotification) -> Void) {
        self.onNotification = onNotification
        activeDockOverviewSubscription = self
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    func deactivate() {
        if activeDockOverviewSubscription === self {
            activeDockOverviewSubscription = nil
        }
        onNotification = nil
        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFRunLoopSourceInvalidate(source)
    }

    fileprivate func receive(_ notification: DockOverviewNotification, observerId: ObjectIdentifier) {
        guard observerId == self.observerId else { return }
        onNotification?(notification)
    }
}
