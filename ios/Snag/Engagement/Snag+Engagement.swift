import Foundation

extension Snag {
    // MARK: In-app messages

    /// Stop showing in-app messages (e.g. during onboarding or a purchase). They queue until you resume.
    @MainActor
    public static var inAppMessagesPaused: Bool {
        get { current?.inApp.paused ?? false }
        set { current?.inApp.paused = newValue }
    }

    /// Return false to skip a message for now (it stays pending and is offered again on the next launch).
    public static var shouldShowInAppMessage: (@MainActor @Sendable (SnagInAppMessage) -> Bool)? {
        get { current?.shouldShowInApp.get() ?? nil }
        set { current?.shouldShowInApp.set(newValue) }
    }

    /// Handle deep links from message buttons yourself. Return true if handled; otherwise Snag opens the URL.
    public static var onDeepLink: (@MainActor @Sendable (URL) -> Bool)? {
        get { current?.onDeepLink.get() ?? nil }
        set { current?.onDeepLink.set(newValue) }
    }

    /// Called when a message button asks for your paywall, with the placement set in the dashboard
    /// (e.g. show `Superwall.shared.register(placement:)` or a RevenueCat paywall).
    public static var onPaywallRequested: (@MainActor @Sendable (String?) -> Void)? {
        get { current?.onPaywallRequested.get() ?? nil }
        set { current?.onPaywallRequested.set(newValue) }
    }

    /// Fetch pending in-app messages now (Snag also checks on launch, on foreground and in real time).
    @MainActor
    public static func checkForInAppMessages() {
        guard let c = current else { return }
        Task { await c.inApp.refresh() }
    }
}
