@testable import AppBundle
import AppKit
import Common
import Foundation
import Testing

@MainActor
private final class FakeDockOverviewSubscription: DockOverviewSubscription {
    enum Event: Equatable {
        case subscribe(DockOverviewNotification)
        case unsubscribe(DockOverviewNotification)
        case activate
        case deactivate
    }

    private(set) var events: [Event] = []
    private(set) var activeSubscriptions: [DockOverviewNotification] = []
    private(set) var isActivated = false
    var rejectedNotifications: Set<DockOverviewNotification> = []
    // Keep the handler after deactivate() so tests can simulate late callbacks from an old process.
    private var notificationHandler: (@MainActor (DockOverviewNotification) -> Void)?

    func subscribe(_ notification: DockOverviewNotification) -> Bool {
        events.append(.subscribe(notification))
        guard !rejectedNotifications.contains(notification) else { return false }
        activeSubscriptions.append(notification)
        return true
    }

    func unsubscribe(_ notification: DockOverviewNotification) {
        events.append(.unsubscribe(notification))
        activeSubscriptions.removeAll { $0 == notification }
    }

    func activate(onNotification: @escaping @MainActor (DockOverviewNotification) -> Void) {
        events.append(.activate)
        notificationHandler = onNotification
        isActivated = true
    }

    func deactivate() {
        events.append(.deactivate)
        isActivated = false
    }

    func emit(_ notification: DockOverviewNotification) {
        notificationHandler?(notification)
    }
}

@MainActor
private final class OverviewObserverHarnessState {
    var subscriptions: [FakeDockOverviewSubscription] = []
    var overviewChanges: [Bool] = []
    var mainThreadChecks: [Bool] = []
    var shouldFailToCreateSubscription = false
    var rejectedNotifications: Set<DockOverviewNotification> = []
    var currentDockPid: pid_t?
}

@MainActor
private final class OverviewObserverHarness {
    private let state: OverviewObserverHarnessState
    let observer: OverviewObserver

    var subscriptions: [FakeDockOverviewSubscription] { state.subscriptions }
    var overviewChanges: [Bool] { state.overviewChanges }
    var mainThreadChecks: [Bool] { state.mainThreadChecks }
    var shouldFailToCreateSubscription: Bool {
        get { state.shouldFailToCreateSubscription }
        set { state.shouldFailToCreateSubscription = newValue }
    }
    var rejectedNotifications: Set<DockOverviewNotification> {
        get { state.rejectedNotifications }
        set { state.rejectedNotifications = newValue }
    }
    var currentDockPid: pid_t? {
        get { state.currentDockPid }
        set { state.currentDockPid = newValue }
    }

    init() {
        let state = OverviewObserverHarnessState()
        self.state = state
        observer = OverviewObserver(
            makeSubscription: { _ in
                guard !state.shouldFailToCreateSubscription else { return nil }
                let subscription = FakeDockOverviewSubscription()
                subscription.rejectedNotifications = state.rejectedNotifications
                state.subscriptions.append(subscription)
                return subscription
            },
            currentDockPid: { state.currentDockPid },
            onOverviewChanged: { isActive in
                state.mainThreadChecks.append(Thread.isMainThread)
                state.overviewChanges.append(isActive)
            },
        )
    }

    func reconcile(dockPid: pid_t?) {
        currentDockPid = dockPid
        observer.reconcileDockBinding()
    }
}

@MainActor
struct OverviewObserverTest {
    @Test func registersExitFirstThenBothEnterNotifications() {
        let h = OverviewObserverHarness()
        h.reconcile(dockPid: 100)

        #expect(h.subscriptions.count == 1)
        #expect(h.subscriptions[0].events == [
            .subscribe(.exit),
            .subscribe(.showFrontWindows),
            .subscribe(.showAllWindows),
            .activate,
        ])
        #expect(h.subscriptions[0].isActivated)
        #expect(h.subscriptions[0].activeSubscriptions == [.exit, .showFrontWindows, .showAllWindows])
        #expect(h.overviewChanges.isEmpty)
    }

    @Test func subscribesOnlyToTwoOverviewEnterNotificationsAndExit() {
        #expect(DockOverviewNotification.showFrontWindows.rawValue == "AXExposeShowFrontWindows")
        #expect(DockOverviewNotification.showAllWindows.rawValue == "AXExposeShowAllWindows")
        #expect(DockOverviewNotification.exit.rawValue == "AXExposeExit")
        #expect(DockOverviewNotification(rawValue: "AXExposeShowDesktop") == nil)
        #expect(DockOverviewNotification(rawValue: "AXWindowMoved") == nil)

        let h = OverviewObserverHarness()
        h.reconcile(dockPid: 100)
        #expect(Set(h.subscriptions[0].activeSubscriptions) == [.exit, .showFrontWindows, .showAllWindows])
    }

    @Test func bothEnterNotificationsAndExitAreDeliveredSynchronouslyInOrder() {
        let h = OverviewObserverHarness()
        h.reconcile(dockPid: 100)
        let subscription = h.subscriptions[0]

        subscription.emit(.showFrontWindows)
        #expect(h.overviewChanges == [true])
        subscription.emit(.showAllWindows)
        #expect(h.overviewChanges == [true, true])
        subscription.emit(.exit)
        #expect(h.overviewChanges == [true, true, false])
        #expect(h.mainThreadChecks == [true, true, true])
        #expect(subscription.isActivated)
    }

    @Test func repeatedNotificationsAreForwardedInOrderWithoutRebinding() {
        let h = OverviewObserverHarness()
        h.reconcile(dockPid: 100)
        let subscription = h.subscriptions[0]
        let eventsAfterBind = subscription.events

        subscription.emit(.showAllWindows)
        subscription.emit(.showAllWindows)
        subscription.emit(.exit)
        subscription.emit(.exit)
        subscription.emit(.showFrontWindows)

        #expect(h.overviewChanges == [true, true, false, false, true])
        #expect(h.subscriptions.count == 1)
        #expect(subscription.events == eventsAfterBind)
    }

    @Test func exitSubscriptionFailureLeavesNormalStateAndDoesNotSubscribeEnterNotifications() {
        let h = OverviewObserverHarness()
        h.rejectedNotifications = [.exit]
        h.reconcile(dockPid: 100)

        #expect(h.subscriptions.count == 1)
        #expect(h.subscriptions[0].events == [.subscribe(.exit)])
        #expect(!h.subscriptions[0].isActivated)
        #expect(h.subscriptions[0].activeSubscriptions.isEmpty)
        #expect(h.overviewChanges.isEmpty)
    }

    @Test func partialRegistrationFailureRollsBackSubscribedNotifications() {
        let frontFailure = OverviewObserverHarness()
        frontFailure.rejectedNotifications = [.showFrontWindows]
        frontFailure.reconcile(dockPid: 100)
        #expect(frontFailure.subscriptions[0].events == [
            .subscribe(.exit),
            .subscribe(.showFrontWindows),
            .unsubscribe(.exit),
        ])
        #expect(!frontFailure.subscriptions[0].isActivated)
        #expect(frontFailure.subscriptions[0].activeSubscriptions.isEmpty)
        #expect(frontFailure.overviewChanges.isEmpty)

        let allFailure = OverviewObserverHarness()
        allFailure.rejectedNotifications = [.showAllWindows]
        allFailure.reconcile(dockPid: 100)
        #expect(allFailure.subscriptions[0].events == [
            .subscribe(.exit),
            .subscribe(.showFrontWindows),
            .subscribe(.showAllWindows),
            .unsubscribe(.showFrontWindows),
            .unsubscribe(.exit),
        ])
        #expect(!allFailure.subscriptions[0].isActivated)
        #expect(allFailure.subscriptions[0].activeSubscriptions.isEmpty)
        #expect(allFailure.overviewChanges.isEmpty)
    }

    @Test func failedSubscriptionCreationKeepsNormalStateAndRetriesOnLaterReconcile() {
        let h = OverviewObserverHarness()
        h.shouldFailToCreateSubscription = true
        h.reconcile(dockPid: 100)
        #expect(h.subscriptions.isEmpty)
        #expect(h.overviewChanges.isEmpty)

        h.shouldFailToCreateSubscription = false
        h.reconcile(dockPid: 100)
        #expect(h.subscriptions.count == 1)
        h.subscriptions[0].emit(.showFrontWindows)
        #expect(h.overviewChanges == [true])
    }

    @Test func repeatedReconcileForBoundDockDoesNotRebindOrRestore() {
        let h = OverviewObserverHarness()
        h.reconcile(dockPid: 100)
        let subscription = h.subscriptions[0]
        let events = subscription.events
        subscription.emit(.showAllWindows)

        h.reconcile(dockPid: 100)

        #expect(h.subscriptions.count == 1)
        #expect(subscription.events == events)
        #expect(h.overviewChanges == [true])
    }

    @Test func dockDisappearanceUnregistersRestoresNormalStateAndIgnoresStaleCallbacks() {
        let h = OverviewObserverHarness()
        h.reconcile(dockPid: 100)
        let old = h.subscriptions[0]
        old.emit(.showAllWindows)
        #expect(h.overviewChanges == [true])

        h.reconcile(dockPid: nil)
        #expect(old.events == [
            .subscribe(.exit),
            .subscribe(.showFrontWindows),
            .subscribe(.showAllWindows),
            .activate,
            .unsubscribe(.showAllWindows),
            .unsubscribe(.showFrontWindows),
            .unsubscribe(.exit),
            .deactivate,
        ])
        #expect(!old.isActivated)
        #expect(old.activeSubscriptions.isEmpty)
        #expect(h.overviewChanges == [true, false])

        old.emit(.showFrontWindows)
        old.emit(.exit)
        h.reconcile(dockPid: nil)
        #expect(h.overviewChanges == [true, false])

        h.reconcile(dockPid: 200)
        #expect(h.subscriptions.count == 2)
        old.emit(.showAllWindows)
        #expect(h.overviewChanges == [true, false])

        let fresh = h.subscriptions[1]
        fresh.emit(.showFrontWindows)
        #expect(h.overviewChanges == [true, false, true])
        fresh.emit(.exit)
        #expect(h.overviewChanges == [true, false, true, false])
    }

    @Test func dockPidChangeReplacesExistingBindingAndRestoresNormalState() {
        let h = OverviewObserverHarness()
        h.reconcile(dockPid: 100)
        let old = h.subscriptions[0]
        old.emit(.showFrontWindows)

        h.reconcile(dockPid: 200)

        #expect(h.overviewChanges == [true, false])
        #expect(Array(old.events.suffix(4)) == [
            .unsubscribe(.showAllWindows),
            .unsubscribe(.showFrontWindows),
            .unsubscribe(.exit),
            .deactivate,
        ])
        #expect(h.subscriptions.count == 2)
        let fresh = h.subscriptions[1]
        old.emit(.showAllWindows)
        #expect(h.overviewChanges == [true, false])
        fresh.emit(.showAllWindows)
        #expect(h.overviewChanges == [true, false, true])
    }

    @Test func missingOrInvalidDockPidDoesNotBindOrAffectCurrentBinding() {
        let h = OverviewObserverHarness()
        h.reconcile(dockPid: nil)
        h.reconcile(dockPid: 0)
        #expect(h.subscriptions.isEmpty)
        #expect(h.overviewChanges.isEmpty)

        h.reconcile(dockPid: 100)
        let subscription = h.subscriptions[0]
        subscription.emit(.showAllWindows)

        h.reconcile(dockPid: 100)
        #expect(h.overviewChanges == [true])
        #expect(subscription.isActivated)

        subscription.emit(.exit)
        #expect(h.overviewChanges == [true, false])
    }
}
