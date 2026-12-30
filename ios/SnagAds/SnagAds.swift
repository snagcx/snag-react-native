import Foundation
#if os(iOS)
import UIKit
#if canImport(AppTrackingTransparency)
import AppTrackingTransparency
#endif
#if canImport(AdSupport)
import AdSupport
#endif
#endif

/// Ad context for forwarding events to Meta and TikTok server-side (backend docs/AD_ATTRIBUTION.md §3.4).
///
/// Collecting it is tracking under Apple's definition, so it lives in this separate module with its own privacy
/// manifest; the core `Snag` product stays tracking-free. Snag never shows the ATT prompt: show it yourself, then
/// call `Snag.trackingAuthorizationDidChange()`. Device identifiers and details are sent only when the user allowed
/// tracking (ATT authorized) and `setTrackingAllowed` is true; otherwise only the status is sent, which stops
/// forwarding for this device.
///
/// ```swift
/// import Snag
/// import SnagAds
///
/// Snag.configure(appKey: "pk_live_…")
/// SnagAds.enable()
/// // In-app "don't track me" setting:
/// SnagAds.setTrackingAllowed(false)
/// ```
public enum SnagAds {
    private struct State { var enabled = false; var listening = false }
    private static let state = LockedBox(State())
    static let store: AdsStore = DefaultAdsStore()
    static let reporter = AdContextReporter(store: store) { try await SnagAdsBridge.sendAdContext($0, tracking: $0.isTracking) }

    /// Starts sending the ad context: after each session opens, after `Snag.trackingAuthorizationDidChange()` and
    /// after `setTrackingAllowed(_:)`. Call after `Snag.configure`. Idempotent.
    public static func enable() {
        let firstListen = state.update { s -> Bool in
            s.enabled = true
            defer { s.listening = true }
            return !s.listening
        }
        if firstListen {
            SnagAdsBridge.addListener { _ in
                guard state.get().enabled else { return }
                Task { await report() }
            }
        }
        if !SnagAdsBridge.isConfigured {
            SnagAdsLog.info("SnagAds.enable() was called before Snag.configure; the ad context goes out once a session opens")
        } else if SnagAdsBridge.isSessionOpen {
            Task { await report() }
        }
    }

    /// The in-app tracking opt-out (Meta `application_tracking_enabled`). Persisted; default true. Independent of ATT,
    /// which Snag reads from the system.
    public static func setTrackingAllowed(_ allowed: Bool) {
        store.trackingAllowed = allowed
        if state.get().enabled, SnagAdsBridge.isConfigured { Task { await report() } }
    }

    /// The value set with `setTrackingAllowed(_:)` (default true).
    public static var isTrackingAllowed: Bool { store.trackingAllowed }

    static func report() async {
        // Off in Snag.setAnalyticsEnabled: nothing is read or sent.
        guard SnagAdsBridge.isAnalyticsEnabled, let installId = SnagAdsBridge.installId else { return }
        let inputs = await MainActor.run { collect(installId: installId, trackingAllowed: store.trackingAllowed) }
        await reporter.report(AdContext.make(inputs), deviceId: SnagAdsBridge.deviceId)
    }

    // MARK: Collection

    @MainActor
    static func collect(installId: String, trackingAllowed: Bool) -> AdContext.Inputs {
        let bundle = Bundle.main
        var inputs = AdContext.Inputs(
            installId: installId, idfv: nil, rawIDFA: nil, attStatus: .notApplicable, trackingAllowed: trackingAllowed,
            bundleId: bundle.bundleIdentifier ?? "",
            appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            appBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            osVersion: AdContext.osVersionString(ProcessInfo.processInfo.operatingSystemVersion),
            deviceModel: SnagAdsBridge.hardwareModel,
            locale: Locale.current.identifier,
            tzAbbrev: TimeZone.current.abbreviation() ?? "",
            deviceTz: TimeZone.current.identifier,
            screenW: nil, screenH: nil, screenScale: nil,
            cpuCores: ProcessInfo.processInfo.activeProcessorCount)
        #if os(iOS)
        #if canImport(AppTrackingTransparency)
        switch ATTrackingManager.trackingAuthorizationStatus {
        case .authorized: inputs.attStatus = .authorized
        case .denied: inputs.attStatus = .denied
        case .restricted: inputs.attStatus = .restricted
        case .notDetermined: inputs.attStatus = .notDetermined
        @unknown default: inputs.attStatus = .notDetermined
        }
        #endif
        // Without permission to track, nothing identifying is even read: AdContext.make sends only the status.
        guard inputs.attStatus == .authorized, trackingAllowed else { return inputs }
        inputs.idfv = UIDevice.current.identifierForVendor?.uuidString
        #if canImport(AdSupport)
        inputs.rawIDFA = ASIdentifierManager.shared().advertisingIdentifier.uuidString
        #endif
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        if let screen {
            inputs.screenW = Int(screen.bounds.width.rounded())
            inputs.screenH = Int(screen.bounds.height.rounded())
            inputs.screenScale = Double(screen.scale)
        }
        #endif
        return inputs
    }
}

/// Thread-safe box (the core's helper is internal to `Snag`).
final class LockedBox<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
    @discardableResult func update<R>(_ body: (inout Value) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}
