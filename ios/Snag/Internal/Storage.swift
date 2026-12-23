import Foundation
import Security

/// Persistent SDK state. Identifiers live in UserDefaults; the user token (a credential) lives in the Keychain,
/// keyed by the anonymous id so a token left over from a previous install is never reused for a new identity.
protocol SnagStorage: AnyObject, Sendable {
    var anonymousId: String? { get set }
    var deviceId: String? { get set }
    var userId: String? { get set }
    var userHash: String? { get set }
    var pushToken: String? { get set }
    /// Dedupe keys (`"<snag user id>:<transaction id>"`) of purchases already reported, oldest first.
    var reportedPurchases: [String] { get set }
    /// Last remote config from `GET /v1/sdk/config` (kill switch, flush floor).
    var remoteConfig: SDKRemoteConfig? { get set }
    /// Apple Ads: the server accepted this install's attribution token; and when the SDK first tried to send one.
    /// Per install, so logout doesn't touch them.
    var appleAdsTokenSent: Bool { get set }
    var appleAdsFirstTry: Date? { get set }
    /// `setAttribution`: dedupe keys of payloads the server accepted (newest last), and payloads not yet accepted.
    /// Per install, so logout doesn't touch them.
    var attributionSent: [String] { get set }
    var attributionPending: [PendingAttribution] { get set }
    /// An `app_opened` was recorded on this install (so the next isn't `first_open`).
    var appOpenedBefore: Bool { get set }
    /// Ad attribution (backend docs/AD_ATTRIBUTION.md §1, §3.2): the first launch the SDK saw on this install and a
    /// lowercase UUID for the install. Per install, so logout (`clearIdentity`) never touches them.
    var installTime: Date? { get set }
    var installId: String? { get set }
    /// The install predates ad attribution (an earlier SDK version ran here first), so its windows are unknown and
    /// the conversion-value engine stays off.
    var attributionIneligible: Bool { get set }
    /// SKAN install registration succeeded once.
    var installRegistered: Bool { get set }
    /// Conversion-value engine state.
    var conversionState: ConversionState? { get set }
    /// The last `GET /v1/sdk/flags` response, served at launch before the first fetch. Cleared on a user change.
    var flags: FlagsSnapshot? { get set }
    func userToken(for anonymousId: String) -> String?
    func setUserToken(_ token: String?, for anonymousId: String)
    func clearIdentity()
}

final class DefaultStorage: SnagStorage, @unchecked Sendable {
    private let defaults: UserDefaults
    private let service: String
    private let prefix: String

    /// `namespace` is the app key, so two Snag apps in one binary (rare) don't share state.
    init(namespace: String, defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: "cx.snag.sdk") ?? .standard
        self.service = "cx.snag.sdk"
        self.prefix = "snag.\(namespace.suffix(12))."
    }

    private func str(_ k: String) -> String? { defaults.string(forKey: prefix + k) }
    private func put(_ k: String, _ v: String?) {
        if let v { defaults.set(v, forKey: prefix + k) } else { defaults.removeObject(forKey: prefix + k) }
    }

    var anonymousId: String? { get { str("anonymous_id") } set { put("anonymous_id", newValue) } }
    var deviceId: String? { get { str("device_id") } set { put("device_id", newValue) } }
    var userId: String? { get { str("user_id") } set { put("user_id", newValue) } }
    var userHash: String? { get { str("user_hash") } set { put("user_hash", newValue) } }
    var pushToken: String? { get { str("push_token") } set { put("push_token", newValue) } }
    var reportedPurchases: [String] {
        get { defaults.stringArray(forKey: prefix + "reported_purchases") ?? [] }
        set { defaults.set(newValue, forKey: prefix + "reported_purchases") }
    }
    var remoteConfig: SDKRemoteConfig? {
        get { defaults.data(forKey: prefix + "remote_config").flatMap { try? JSONDecoder().decode(SDKRemoteConfig.self, from: $0) } }
        set {
            if let v = newValue, let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: prefix + "remote_config") }
            else { defaults.removeObject(forKey: prefix + "remote_config") }
        }
    }

    var appleAdsTokenSent: Bool {
        get { defaults.bool(forKey: prefix + "apple_ads_sent") }
        set { defaults.set(newValue, forKey: prefix + "apple_ads_sent") }
    }
    var appleAdsFirstTry: Date? {
        get { defaults.object(forKey: prefix + "apple_ads_first_try") as? Date }
        set { defaults.set(newValue, forKey: prefix + "apple_ads_first_try") }
    }
    var attributionSent: [String] {
        get { defaults.stringArray(forKey: prefix + "attribution_sent") ?? [] }
        set { defaults.set(newValue, forKey: prefix + "attribution_sent") }
    }
    var attributionPending: [PendingAttribution] {
        get {
            defaults.data(forKey: prefix + "attribution_pending")
                .flatMap { try? JSONDecoder().decode([PendingAttribution].self, from: $0) } ?? []
        }
        set {
            if !newValue.isEmpty, let d = try? JSONEncoder().encode(newValue) { defaults.set(d, forKey: prefix + "attribution_pending") }
            else { defaults.removeObject(forKey: prefix + "attribution_pending") }
        }
    }
    var appOpenedBefore: Bool {
        get { defaults.bool(forKey: prefix + "app_opened") }
        set { defaults.set(newValue, forKey: prefix + "app_opened") }
    }
    var installTime: Date? {
        get { defaults.object(forKey: prefix + "install_time") as? Date }
        set { defaults.set(newValue, forKey: prefix + "install_time") }
    }
    var installId: String? { get { str("install_id") } set { put("install_id", newValue) } }
    var attributionIneligible: Bool {
        get { defaults.bool(forKey: prefix + "attribution_ineligible") }
        set { defaults.set(newValue, forKey: prefix + "attribution_ineligible") }
    }
    var installRegistered: Bool {
        get { defaults.bool(forKey: prefix + "install_registered") }
        set { defaults.set(newValue, forKey: prefix + "install_registered") }
    }
    var conversionState: ConversionState? {
        get { defaults.data(forKey: prefix + "skan_state").flatMap { try? JSONDecoder().decode(ConversionState.self, from: $0) } }
        set {
            if let v = newValue, let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: prefix + "skan_state") }
            else { defaults.removeObject(forKey: prefix + "skan_state") }
        }
    }
    var flags: FlagsSnapshot? {
        get { defaults.data(forKey: prefix + "flags").flatMap { try? JSONDecoder().decode(FlagsSnapshot.self, from: $0) } }
        set {
            if let v = newValue, let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: prefix + "flags") }
            else { defaults.removeObject(forKey: prefix + "flags") }
        }
    }

    func userToken(for anonymousId: String) -> String? {
        var q = keychainQuery(anonymousId)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setUserToken(_ token: String?, for anonymousId: String) {
        let q = keychainQuery(anonymousId)
        SecItemDelete(q as CFDictionary)
        guard let token, let data = token.data(using: .utf8) else { return }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess { Log.warning("Keychain write failed (\(status)); the session token won't persist") }
    }

    func clearIdentity() {
        if let a = anonymousId { setUserToken(nil, for: a) }
        anonymousId = nil; deviceId = nil; userId = nil; userHash = nil
    }

    private func keychainQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: prefix + account]
    }
}

/// In-memory storage for tests.
final class MemoryStorage: SnagStorage, @unchecked Sendable {
    var anonymousId: String?
    var deviceId: String?
    var userId: String?
    var userHash: String?
    var pushToken: String?
    var reportedPurchases: [String] = []
    var remoteConfig: SDKRemoteConfig?
    var appleAdsTokenSent = false
    var appleAdsFirstTry: Date?
    var attributionSent: [String] = []
    var attributionPending: [PendingAttribution] = []
    var appOpenedBefore = false
    var installTime: Date?
    var installId: String?
    var attributionIneligible = false
    var installRegistered = false
    var conversionState: ConversionState?
    var flags: FlagsSnapshot?
    var tokens: [String: String] = [:]
    func userToken(for a: String) -> String? { tokens[a] }
    func setUserToken(_ t: String?, for a: String) { tokens[a] = t }
    func clearIdentity() {
        if let a = anonymousId { tokens[a] = nil }
        anonymousId = nil; deviceId = nil; userId = nil; userHash = nil
    }
}
