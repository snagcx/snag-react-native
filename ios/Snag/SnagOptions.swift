import Foundation

/// Options for `Snag.configure(appKey:options:)`. The defaults suit production apps.
public struct SnagOptions: Sendable {
    /// API base URL. Override for self-hosting or local development (e.g. `http://localhost:8010`).
    public var apiURL: URL
    /// How often queued events are sent, in seconds.
    public var flushInterval: TimeInterval
    /// Send as soon as this many events are queued.
    public var flushAt: Int
    /// Events kept on disk while offline; the oldest are dropped beyond this.
    public var maxQueuedEvents: Int
    /// APNs environment for the push token. `nil` detects it from the provisioning profile.
    public var apnsSandbox: Bool?
    public var logLevel: SnagLogLevel
    /// Report App Store purchases (StoreKit 2 current entitlements and transaction updates) to Snag so subscription
    /// state links to this user. Snag only finishes purchases it makes itself (`redeemOffer` without a
    /// `purchaseHandler`). Default true.
    public var observePurchases: Bool
    /// Send this install's Apple Ads attribution token (AdServices) to Snag once, so Snag can show which campaign and
    /// keyword brought each user. No ATT prompt needed. Default true.
    public var collectAppleAdsAttribution: Bool
    /// Record an `app_opened` event at each session start (launch, or return after 30+ minutes), for retention,
    /// funnels and churn risk. Screens, onboarding and paywalls are only recorded when you call their methods.
    /// Default true.
    public var autoCapture: Bool
    /// Set SKAdNetwork / AdAttributionKit conversion values from Snag's schema, so ad networks (Meta, TikTok, Google,
    /// Apple Ads, …) can measure and optimize installs without their SDKs. No ATT prompt needed. Default true.
    /// Turn off if another SDK (an MMP, or the Meta/TikTok SDK with SKAN on) already sets conversion values: only one
    /// component in an app may.
    public var conversionValues: Bool
    /// Whether analytics and ads data is collected before the app has called `Snag.setAnalyticsEnabled(_:)`. Set
    /// false to collect nothing until the user consents. Once `setAnalyticsEnabled` has been called, its value is
    /// remembered and this is ignored. Default true.
    public var analyticsEnabled: Bool

    public init(apiURL: URL = URL(string: "https://api.snag.cx")!, flushInterval: TimeInterval = 15, flushAt: Int = 20,
                maxQueuedEvents: Int = 1000, apnsSandbox: Bool? = nil, logLevel: SnagLogLevel = .warning,
                observePurchases: Bool = true, collectAppleAdsAttribution: Bool = true, autoCapture: Bool = true,
                conversionValues: Bool = true, analyticsEnabled: Bool = true) {
        self.apiURL = apiURL; self.flushInterval = flushInterval; self.flushAt = flushAt
        self.maxQueuedEvents = maxQueuedEvents; self.apnsSandbox = apnsSandbox; self.logLevel = logLevel
        self.observePurchases = observePurchases
        self.collectAppleAdsAttribution = collectAppleAdsAttribution
        self.autoCapture = autoCapture
        self.conversionValues = conversionValues
        self.analyticsEnabled = analyticsEnabled
    }
}

public enum SnagLogLevel: Int, Comparable, Sendable {
    case debug, info, warning, error, none
    public static func < (a: SnagLogLevel, b: SnagLogLevel) -> Bool { a.rawValue < b.rawValue }
}
