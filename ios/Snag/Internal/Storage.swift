import Foundation
import Security

/// An earlier identity (after logout or a user switch). Its session token stays in the Keychain only until the
/// events it queued are sent, or `EventQueue.retiredLimit` passes (docs/IDENTITY_LIFECYCLE.md).
struct RetiredIdentity: Codable, Equatable, Sendable {
    let anonymousId: String
    let retiredAt: Date
}

/// An identify that hasn't been confirmed by the server yet (offline login). The user id and hash are already in
/// `userId`/`userHash`, so the next session opens as this user; the traits are kept here until then.
struct PendingIdentify: Codable, Equatable, Sendable {
    let userId: String
    let traits: SnagTraits?
}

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
    /// The user's answer from `Snag.setAnalyticsEnabled`; nil until the app has called it. Per install, like the
    /// install time: logout doesn't reset it.
    var analyticsChoice: Bool? { get set }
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
    /// Game levels: attempts so far and the level being played. Cleared on a user change.
    var levelState: LevelState? { get set }
    /// The last `GET /v1/sdk/flags` response, served at launch before the first fetch. Cleared on a user change.
    var flags: FlagsSnapshot? { get set }
    /// Identities retired by logout or a user switch whose queued events haven't been sent yet.
    var retiredIdentities: [RetiredIdentity] { get set }
    var pendingIdentify: PendingIdentify? { get set }
    func userToken(for anonymousId: String) -> String?
    func setUserToken(_ token: String?, for anonymousId: String)
    func clearIdentity()
}

extension SnagStorage {
    /// Logout or a user switch: forget the user locally, but keep the old session token until its queued events
    /// are sent with it. A fresh anonymous id is created right away, so events tracked from now on belong to it.
    func retireIdentity(now: Date = Date()) {
        if let a = anonymousId {
            if userToken(for: a) != nil { retiredIdentities.append(RetiredIdentity(anonymousId: a, retiredAt: now)) }
        }
        anonymousId = nil; deviceId = nil; userId = nil; userHash = nil; pendingIdentify = nil
        anonymousId = Self.newAnonymousId()
    }

    /// The current anonymous id, created if there's none yet.
    func ensureAnonymousId() -> String {
        if let a = anonymousId { return a }
        let a = Self.newAnonymousId()
        anonymousId = a
        return a
    }

    static func newAnonymousId() -> String {
        "anon_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }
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
    /// The identity-verification hash proves who the user is, so it lives in the Keychain (this device only). Older
    /// versions kept it in UserDefaults: it moves on first read. If the Keychain refuses the write it stays in
    /// UserDefaults rather than silently signing the user out.
    var userHash: String? {
        get {
            if let v = keychainRead(Self.hashAccount) { return v }
            guard let legacy = str("user_hash") else { return nil }
            if keychainWrite(legacy, Self.hashAccount) { put("user_hash", nil) }
            return legacy
        }
        set {
            guard let newValue else { keychainWrite(nil, Self.hashAccount); put("user_hash", nil); return }
            if keychainWrite(newValue, Self.hashAccount) { put("user_hash", nil) }
            else { put("user_hash", newValue) }
        }
    }
    /// Not a valid anonymous id, so it can't collide with a session token's account.
    static let hashAccount = "~user_hash"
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
    var analyticsChoice: Bool? {
        get { defaults.object(forKey: prefix + "analytics_choice") as? Bool }
        set {
            if let v = newValue { defaults.set(v, forKey: prefix + "analytics_choice") }
            else { defaults.removeObject(forKey: prefix + "analytics_choice") }
        }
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
    var levelState: LevelState? {
        get { defaults.data(forKey: prefix + "levels").flatMap { try? JSONDecoder().decode(LevelState.self, from: $0) } }
        set {
            if let v = newValue, let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: prefix + "levels") }
            else { defaults.removeObject(forKey: prefix + "levels") }
        }
    }
    var flags: FlagsSnapshot? {
        get { defaults.data(forKey: prefix + "flags").flatMap { try? JSONDecoder().decode(FlagsSnapshot.self, from: $0) } }
        set {
            if let v = newValue, let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: prefix + "flags") }
            else { defaults.removeObject(forKey: prefix + "flags") }
        }
    }
    var retiredIdentities: [RetiredIdentity] {
        get { defaults.data(forKey: prefix + "retired").flatMap { try? JSONDecoder().decode([RetiredIdentity].self, from: $0) } ?? [] }
        set {
            if !newValue.isEmpty, let d = try? JSONEncoder().encode(newValue) { defaults.set(d, forKey: prefix + "retired") }
            else { defaults.removeObject(forKey: prefix + "retired") }
        }
    }
    var pendingIdentify: PendingIdentify? {
        get { defaults.data(forKey: prefix + "pending_identify").flatMap { try? JSONDecoder().decode(PendingIdentify.self, from: $0) } }
        set {
            if let v = newValue, let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: prefix + "pending_identify") }
            else { defaults.removeObject(forKey: prefix + "pending_identify") }
        }
    }

    func userToken(for anonymousId: String) -> String? { keychainRead(anonymousId) }

    func setUserToken(_ token: String?, for anonymousId: String) {
        if !keychainWrite(token, anonymousId), token != nil {
            Log.warning("Keychain write failed; the session token won't persist")
        }
    }

    private func keychainRead(_ account: String) -> String? {
        var q = keychainQuery(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Replaces (or with nil deletes) the item; false if the Keychain refused the write.
    @discardableResult
    private func keychainWrite(_ value: String?, _ account: String) -> Bool {
        let q = keychainQuery(account)
        SecItemDelete(q as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return true }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess { Log.warning("Keychain write failed (\(status))") }
        return status == errSecSuccess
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
    var analyticsChoice: Bool?
    var installTime: Date?
    var installId: String?
    var attributionIneligible = false
    var installRegistered = false
    var conversionState: ConversionState?
    var levelState: LevelState?
    var flags: FlagsSnapshot?
    /// Runs once, in the middle of `retireIdentity()`: after the old identity is recorded, before the anonymous id changes.
    var onRetire: (() -> Void)?
    var retiredIdentities: [RetiredIdentity] = [] { didSet { let f = onRetire; onRetire = nil; f?() } }
    var pendingIdentify: PendingIdentify?
    var tokens: [String: String] = [:]
    func userToken(for a: String) -> String? { tokens[a] }
    func setUserToken(_ t: String?, for a: String) { tokens[a] = t }
    func clearIdentity() {
        if let a = anonymousId { tokens[a] = nil }
        anonymousId = nil; deviceId = nil; userId = nil; userHash = nil
    }
}
