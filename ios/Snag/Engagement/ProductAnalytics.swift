import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// How a paywall was closed.
public enum SnagPaywallOutcome: String, Sendable {
    case purchased, dismissed, restored
}

/// Product analytics: screens, onboarding and paywalls (event names and properties: backend docs/PRODUCT_ANALYTICS.md).
/// Each call is a `track()` with a fixed name, so these events also work in segments and workflow triggers.
extension Snag {
    /// Records a screen view (`screen_viewed`). In SwiftUI, `.snagScreen("Home")` calls this on appear.
    public static func screen(_ name: String, properties: [String: JSONValue] = [:]) {
        guard let c = requireCore(), !name.isEmpty else { return }
        var p = properties
        p["screen"] = .string(String(name.prefix(100)))
        c.record("screen_viewed", p)
    }

    /// Records reaching an onboarding step (`onboarding_step`). `index` orders the steps in reports (1 = first).
    public static func onboardingStep(_ step: String, index: Int) {
        guard let c = requireCore(), !step.isEmpty else { return }
        c.record("onboarding_step", ["step": .string(String(step.prefix(100))), "index": .int(index)])
    }

    /// Records finishing onboarding (`onboarding_completed`). The funnel's "onboarding done" step.
    public static func onboardingCompleted() {
        requireCore()?.record("onboarding_completed", [:])
    }

    /// Records a paywall being shown (`paywall_viewed`). `paywall` names the design, `placement` where it was shown.
    public static func paywallViewed(_ paywall: String, placement: String? = nil) {
        guard let c = requireCore(), !paywall.isEmpty else { return }
        let now = Date()
        c.paywallShownAt.update { $0[paywall] = now }
        var p: [String: JSONValue] = ["paywall": .string(String(paywall.prefix(100)))]
        if let placement, !placement.isEmpty { p["placement"] = .string(String(placement.prefix(100))) }
        c.record("paywall_viewed", p, at: now)
    }

    /// Records a paywall closing (`paywall_closed`), with the seconds since `paywallViewed` for the same paywall.
    public static func paywallClosed(_ paywall: String, outcome: SnagPaywallOutcome, productId: String? = nil,
                                     placement: String? = nil) {
        guard let c = requireCore(), !paywall.isEmpty else { return }
        let now = Date()
        let shown = c.paywallShownAt.update { d -> Date? in let v = d[paywall]; d[paywall] = nil; return v }
        var p: [String: JSONValue] = ["paywall": .string(String(paywall.prefix(100))), "outcome": .string(outcome.rawValue)]
        if let shown { p["seconds"] = .number((now.timeIntervalSince(shown) * 10).rounded() / 10) }
        if let productId, !productId.isEmpty { p["product_id"] = .string(productId) }
        if let placement, !placement.isEmpty { p["placement"] = .string(String(placement.prefix(100))) }
        c.record("paywall_closed", p, at: now)
    }

    /// Records a successful "Restore purchases" (`purchase_restored`). Purchases themselves come from the App Store.
    public static func purchaseRestored(productId: String? = nil) {
        guard let c = requireCore() else { return }
        var p: [String: JSONValue] = [:]
        if let productId, !productId.isEmpty { p["product_id"] = .string(productId) }
        c.record("purchase_restored", p)
    }
}

#if canImport(SwiftUI)
@available(iOS 15.0, macOS 12.0, *)
private struct SnagScreenModifier: ViewModifier {
    let name: String
    let properties: [String: JSONValue]
    func body(content: Content) -> some View {
        content.onAppear { Snag.screen(name, properties: properties) }
    }
}

@available(iOS 15.0, macOS 12.0, *)
extension View {
    /// Records `screen_viewed` each time this view appears.
    public func snagScreen(_ name: String, properties: [String: JSONValue] = [:]) -> some View {
        modifier(SnagScreenModifier(name: name, properties: properties))
    }
}
#endif
