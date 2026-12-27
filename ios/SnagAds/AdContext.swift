import Foundation
import CryptoKit
import os

/// App Tracking Transparency status as sent to Snag.
enum ATTStatus: String, Codable, Sendable {
    case authorized, denied, restricted
    case notDetermined = "not_determined"
    case notApplicable = "not_applicable"
}

/// Body of `POST /v1/sdk/ad-context` (backend docs/AD_ATTRIBUTION.md §3.4). Never carries disk space, uptime, carrier
/// or file timestamps; no IP (the server takes it from the request).
struct AdContext: Encodable, Equatable, Sendable {
    static let zeroIDFA = "00000000-0000-0000-0000-000000000000"

    var installId: String
    var idfv: String?
    var idfa: String?
    var attStatus: ATTStatus
    var trackingAllowed: Bool
    var bundleId: String
    var appVersion: String
    var appBuild: String
    var osVersion: String
    var deviceModel: String
    var locale: String
    var tzAbbrev: String
    var deviceTz: String
    var screenW: Int?
    var screenH: Int?
    var screenScale: Double?
    var cpuCores: Int
    /// Tracking isn't permitted (ATT not authorized, or the in-app setting off): only the status goes out, so the
    /// server knows to stop forwarding this device, and no identifier or device detail.
    var minimal = false
    /// Carries device identifiers (ATT authorized and tracking allowed): sent to the tracking host.
    var isTracking: Bool { !minimal }

    enum CodingKeys: String, CodingKey {
        case idfv, idfa, locale
        case installId = "install_id", attStatus = "att_status", trackingAllowed = "tracking_allowed",
             bundleId = "bundle_id", appVersion = "app_version", appBuild = "app_build", osVersion = "os_version",
             deviceModel = "device_model", tzAbbrev = "tz_abbrev", deviceTz = "device_tz", screenW = "screen_w",
             screenH = "screen_h", screenScale = "screen_scale", cpuCores = "cpu_cores"
    }

    /// Raw readings; `make` applies the rules (IDFA only when ATT is authorized and it isn't all zeros).
    struct Inputs: Sendable {
        var installId: String
        var idfv: String?
        var rawIDFA: String?
        var attStatus: ATTStatus
        var trackingAllowed: Bool
        var bundleId: String
        var appVersion: String
        var appBuild: String
        var osVersion: String
        var deviceModel: String
        var locale: String
        var tzAbbrev: String
        var deviceTz: String
        var screenW: Int?
        var screenH: Int?
        var screenScale: Double?
        var cpuCores: Int
    }

    /// Full context only when ATT is authorized and the in-app setting allows tracking; otherwise the minimal body.
    static func make(_ i: Inputs) -> AdContext {
        guard i.attStatus == .authorized, i.trackingAllowed else {
            return AdContext(installId: i.installId, idfv: nil, idfa: nil, attStatus: i.attStatus,
                             trackingAllowed: i.trackingAllowed, bundleId: "", appVersion: "", appBuild: "", osVersion: "",
                             deviceModel: "", locale: "", tzAbbrev: "", deviceTz: "", screenW: nil, screenH: nil,
                             screenScale: nil, cpuCores: 0, minimal: true)
        }
        var idfa: String? = nil
        if i.attStatus == .authorized, let raw = i.rawIDFA?.uppercased(), !raw.isEmpty, raw != zeroIDFA { idfa = raw }
        return AdContext(installId: i.installId, idfv: i.idfv?.isEmpty == false ? i.idfv : nil, idfa: idfa,
                         attStatus: i.attStatus, trackingAllowed: i.trackingAllowed, bundleId: i.bundleId,
                         appVersion: i.appVersion, appBuild: i.appBuild, osVersion: i.osVersion,
                         deviceModel: i.deviceModel, locale: i.locale, tzAbbrev: i.tzAbbrev, deviceTz: i.deviceTz,
                         screenW: i.screenW, screenH: i.screenH, screenScale: i.screenScale, cpuCores: i.cpuCores)
    }

    /// "18.6" / "17.4.1": numbers only.
    static func osVersionString(_ v: OperatingSystemVersion) -> String {
        "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    }

    // Unknown values are sent as explicit nulls, so the server can tell "none" from an old SDK.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(installId, forKey: .installId)
        try c.encode(attStatus, forKey: .attStatus)
        try c.encode(trackingAllowed, forKey: .trackingAllowed)
        if minimal { return }
        try c.encode(idfv, forKey: .idfv)
        try c.encode(idfa, forKey: .idfa)
        try c.encode(bundleId, forKey: .bundleId)
        try c.encode(appVersion, forKey: .appVersion)
        try c.encode(appBuild, forKey: .appBuild)
        try c.encode(osVersion, forKey: .osVersion)
        try c.encode(deviceModel, forKey: .deviceModel)
        try c.encode(locale, forKey: .locale)
        try c.encode(tzAbbrev, forKey: .tzAbbrev)
        try c.encode(deviceTz, forKey: .deviceTz)
        try c.encode(screenW, forKey: .screenW)
        try c.encode(screenH, forKey: .screenH)
        try c.encode(screenScale, forKey: .screenScale)
        try c.encode(cpuCores, forKey: .cpuCores)
    }

    /// Stable fingerprint of this body as sent to `deviceId` (a new Snag device, e.g. after logout, needs it again).
    func dedupeKey(deviceId: String?) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        var data = Data((deviceId ?? "").utf8)
        data.append(0)
        data.append((try? enc.encode(self)) ?? Data())
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// SnagAds' own persisted state (UserDefaults).
protocol AdsStore: AnyObject, Sendable {
    /// `SnagAds.setTrackingAllowed`; default true.
    var trackingAllowed: Bool { get set }
    /// Dedupe key and time of the last body the server accepted.
    var lastContextKey: String? { get set }
    var lastContextAt: Date? { get set }
}

final class DefaultAdsStore: AdsStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let prefix = "snag.ads."

    init(defaults: UserDefaults? = nil) { self.defaults = defaults ?? UserDefaults(suiteName: "cx.snag.sdk") ?? .standard }

    var trackingAllowed: Bool {
        get { defaults.object(forKey: prefix + "tracking_allowed") as? Bool ?? true }
        set { defaults.set(newValue, forKey: prefix + "tracking_allowed") }
    }
    var lastContextKey: String? {
        get { defaults.string(forKey: prefix + "context_key") }
        set { defaults.set(newValue, forKey: prefix + "context_key") }
    }
    var lastContextAt: Date? {
        get { defaults.object(forKey: prefix + "context_at") as? Date }
        set { defaults.set(newValue, forKey: prefix + "context_at") }
    }
}

/// Sends the ad context, skipping a body identical to the last accepted one when that is less than 24 h old.
actor AdContextReporter {
    static let resendAfter: TimeInterval = 24 * 3600

    private let store: AdsStore
    private let now: @Sendable () -> Date
    private let send: @Sendable (AdContext) async throws -> Void
    private var inFlight: String?

    init(store: AdsStore, now: @escaping @Sendable () -> Date = { Date() },
         send: @escaping @Sendable (AdContext) async throws -> Void) {
        self.store = store; self.now = now; self.send = send
    }

    /// True when the body was sent and accepted.
    @discardableResult
    func report(_ context: AdContext, deviceId: String?) async -> Bool {
        let key = context.dedupeKey(deviceId: deviceId)
        if key == inFlight { return false }
        if key == store.lastContextKey, let at = store.lastContextAt, now().timeIntervalSince(at) < Self.resendAfter,
           now() >= at {
            return false
        }
        inFlight = key
        defer { if inFlight == key { inFlight = nil } }
        do {
            try await send(context)
            store.lastContextKey = key
            store.lastContextAt = now()
            return true
        } catch {
            SnagAdsLog.info("Couldn't send the ad context (\(error.localizedDescription)); will retry")
            return false
        }
    }
}

enum SnagAdsLog {
    private static let logger = Logger(subsystem: "cx.snag.sdk", category: "SnagAds")
    static func info(_ m: @autoclosure () -> String) { let s = m(); logger.info("\(s, privacy: .public)") }
}
