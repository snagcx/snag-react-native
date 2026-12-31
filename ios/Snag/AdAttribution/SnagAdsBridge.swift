import Foundation

extension Snag {
    /// Call after your app shows the App Tracking Transparency prompt (Snag never shows it) and the user answered.
    /// Snag re-reads the status and, with the `SnagAds` module enabled, re-sends the ad context. Safe to call any
    /// time; does nothing without `SnagAds`.
    public static func trackingAuthorizationDidChange() {
        SnagAdsBridge.emit(.trackingAuthorizationChanged)
    }
}

/// What the `SnagAds` module may use from the core (backend docs/AD_ATTRIBUTION.md §3.1). Not public API.
@_spi(SnagAds) public enum SnagAdsBridge {
    public enum Event: Sendable {
        /// A session opened or changed (launch, foreground re-open, identify, logout); the ad context can be sent.
        case sessionOpened
        /// `Snag.trackingAuthorizationDidChange()` was called.
        case trackingAuthorizationChanged
        /// `Snag.setAnalyticsEnabled(_:)` changed the user's choice.
        case analyticsChoiceChanged
    }

    private static let listeners = Locked<[@Sendable (Event) -> Void]>([])

    /// Listeners live for the process (across re-configures).
    public static func addListener(_ listener: @escaping @Sendable (Event) -> Void) {
        listeners.update { $0.append(listener) }
    }

    static func emit(_ event: Event) {
        for l in listeners.get() { l(event) }
    }

    public static var isConfigured: Bool { Snag.current != nil }

    /// False while the user has analytics and ads data switched off (`Snag.setAnalyticsEnabled`): send no ad context.
    public static var isAnalyticsEnabled: Bool { Snag.current?.analyticsOn.get() ?? false }

    /// True once this launch's session opened.
    public static var isSessionOpen: Bool { Snag.current?.sessionOpened.get() ?? false }

    /// The install id (lowercase UUID, survives logout, not reinstall). Nil before `Snag.configure`.
    public static var installId: String? { Snag.current?.storage.installId }

    /// Snag's device id for the current session (changes on logout). Nil before the first session.
    public static var deviceId: String? { Snag.current?.storage.deviceId }

    /// e.g. "iPhone15,2".
    public static var hardwareModel: String { DeviceInfo.hardwareModel() }

    /// `POST /v1/sdk/ad-context` as the current user. Throws when not configured, when analytics and ads data is
    /// switched off (nothing is sent, and the caller must not record the body as accepted) or the request fails.
    /// `tracking`: the body carries device identifiers, so it goes to the tracking host (ads.snag.cx), which iOS
    /// blocks until the user allows tracking. A status-only body goes to the regular API host.
    public static func sendAdContext<Body: Encodable & Sendable>(_ body: Body, tracking: Bool = false) async throws {
        guard let c = Snag.current else { throw SnagError.notConfigured }
        guard c.analyticsOn.get() else {
            throw SnagError.api(status: 0, code: "analytics_off", message: "Analytics and ads data is switched off")
        }
        try await c.session.ready()
        try await c.api.sendVoid("POST", "sdk/ad-context", body: body, tracking: tracking)
    }
}
