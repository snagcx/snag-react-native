import Foundation
import CryptoKit

/// The attribution provider whose result you pass to `Snag.setAttribution(_:provider:)`.
public enum SnagAttributionProvider: String, Sendable, CaseIterable {
    case appsFlyer = "appsflyer"
    case adjust
    case branch
    /// Your own data: `network` (e.g. `"meta"`, `"tiktok"`, `"google"`, `"organic"`) plus optional `campaign_id`,
    /// `campaign_name`, `ad_group_id`, `ad_group_name`, `ad_id`, `ad_name`, `country`.
    case custom
}

extension Snag {
    /// Passes your attribution provider's answer to Snag, so the dashboard can tell which network and campaign brought
    /// this user (backend docs/AD_NETWORKS.md). Give it the provider's payload as is:
    ///
    /// ```swift
    /// // AppsFlyerLibDelegate
    /// func onConversionDataSuccess(_ data: [AnyHashable: Any]) { Snag.setAttribution(data, provider: .appsFlyer) }
    /// // Adjust
    /// func adjustAttributionChanged(_ attribution: ADJAttribution?) {
    ///     if let a = attribution?.dictionary() { Snag.setAttribution(a, provider: .adjust) }
    /// }
    /// ```
    ///
    /// Each distinct payload is sent once per install, so calling this on every launch (as AppsFlyer and Adjust do) is
    /// fine. It can be called before `configure` or before the session opens; if sending fails it's retried on a later
    /// launch. Values that aren't JSON (dates, URLs, objects) are sent as strings; payloads over 16 KB are dropped.
    public static func setAttribution(_ data: [AnyHashable: Any], provider: SnagAttributionProvider) {
        // Converting a provider payload is cheap; the encoding, hashing and network work happen off the caller's thread.
        let value = AttributionReporter.json(data)
        guard let c = current else {
            AttributionReporter.holdUntilConfigured(provider: provider.rawValue, data: value)
            return
        }
        let reporter = c.attribution
        Task.detached(priority: .utility) { await reporter.submit(provider: provider.rawValue, data: value) }
    }
}

/// An attribution payload the server hasn't accepted yet. Persisted, so it survives an app restart.
struct PendingAttribution: Codable, Equatable, Sendable {
    /// Dedupe key: SHA-256 of the provider and the payload's canonical JSON.
    let key: String
    let provider: String
    let data: JSONValue
}

/// Sends attribution payloads to `POST /v1/sdk/attribution`, each distinct one once per install. A payload is
/// persisted as pending before it's sent; after a 2xx its key is remembered and identical later calls are skipped.
/// Network errors, 408, 429 and 5xx leave it pending for the next session open; any other 4xx drops it.
actor AttributionReporter {
    static let path = "sdk/attribution"
    static let maxBodyBytes = 16 * 1024
    /// How many accepted payload keys to remember.
    static let maxRemembered = 50

    private let api: APIClient
    private let session: SessionManager
    private let storage: SnagStorage
    private var sending = false
    private var again = false

    /// False while the user has analytics switched off: nothing is stored or sent.
    private let allowed: @Sendable () -> Bool

    init(api: APIClient, session: SessionManager, storage: SnagStorage, allowed: @escaping @Sendable () -> Bool = { true }) {
        self.api = api; self.session = session; self.storage = storage; self.allowed = allowed
    }

    private struct Body: Encodable { let provider: String; let data: JSONValue }

    private static let canonicalEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static func key(provider: String, canonicalData: Data) -> String {
        var bytes = Data(provider.utf8)
        bytes.append(0x0A)
        bytes.append(canonicalData)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func submit(provider: String, data: JSONValue) async {
        guard allowed() else {
            Log.info("Snag.setAttribution ignored: analytics is switched off (Snag.setAnalyticsEnabled)")
            return
        }
        let canonical: Data, body: Data
        do {
            canonical = try Self.canonicalEncoder.encode(data)
            body = try Self.canonicalEncoder.encode(Body(provider: provider, data: data))
        } catch {
            Log.warning("Snag.setAttribution: couldn't encode the \(provider) payload (\(error)); ignoring it")
            return
        }
        guard body.count <= Self.maxBodyBytes else {
            Log.warning("Snag.setAttribution: the \(provider) payload is \(body.count) bytes encoded, over the 16 KB limit; ignoring it")
            return
        }
        let key = Self.key(provider: provider, canonicalData: canonical)
        if storage.attributionSent.contains(key) {
            Log.debug("Snag already has this \(provider) attribution; not sending it again")
            return
        }
        var pending = storage.attributionPending
        if pending.contains(where: { $0.key == key }) {
            await sendPending()
            return
        }
        // A newer answer from the same provider replaces one that hasn't gone out yet.
        pending.removeAll { $0.provider == provider }
        pending.append(PendingAttribution(key: key, provider: provider, data: data))
        storage.attributionPending = pending
        await sendPending()
    }

    /// Sends whatever is pending. Called after each session opens and after each `setAttribution`.
    func sendPending() async {
        guard allowed() else { return }
        if sending { again = true; return }
        sending = true
        defer { sending = false }
        var failed = Set<String>()
        repeat {
            again = false
            for p in storage.attributionPending where !failed.contains(p.key) {
                if await !send(p) { failed.insert(p.key) }
            }
        } while again
    }

    /// False if the payload stays pending for a later try.
    private func send(_ p: PendingAttribution) async -> Bool {
        do { try await session.ready() } catch {
            Log.info("Couldn't send the \(p.provider) attribution yet (no session: \(error.localizedDescription)). Will retry.")
            return false
        }
        do {
            try await api.sendVoid("POST", Self.path, body: Body(provider: p.provider, data: p.data))
            var sent = storage.attributionSent.filter { $0 != p.key }
            sent.append(p.key)
            storage.attributionSent = Array(sent.suffix(Self.maxRemembered))
            removePending(p.key)
            Log.debug("Sent \(p.provider) attribution")
            return true
        } catch SnagError.api(let status, let code, let message) where Self.isPermanent(status) {
            removePending(p.key)
            Log.warning("Snag rejected the \(p.provider) attribution (\(status) \(code)); not retrying it:", serverMessage: message)
            return true
        } catch {
            Log.info("Couldn't send the \(p.provider) attribution: \(error.localizedDescription). Will retry next launch.")
            return false
        }
    }

    /// 4xx other than timeouts and rate limits: the payload itself was refused, so retrying won't help.
    static func isPermanent(_ status: Int) -> Bool { (400..<500).contains(status) && status != 408 && status != 429 }

    private func removePending(_ key: String) {
        storage.attributionPending = storage.attributionPending.filter { $0.key != key }
    }

    // MARK: Before configure

    private static let early = Locked<[(provider: String, data: JSONValue)]>([])

    static func holdUntilConfigured(provider: String, data: JSONValue) {
        early.update { list in
            list.removeAll { $0.provider == provider }
            list.append((provider, data))
        }
        Log.info("Snag.setAttribution called before Snag.configure; it will be sent once Snag is configured")
    }

    /// Hands payloads set before `configure` to the new instance.
    static func drainEarly(into reporter: AttributionReporter) {
        let list = early.update { l -> [(provider: String, data: JSONValue)] in let v = l; l = []; return v }
        guard !list.isEmpty else { return }
        Task.detached(priority: .utility) {
            for item in list { await reporter.submit(provider: item.provider, data: item.data) }
        }
    }

    // MARK: Converting provider payloads to JSON

    /// Turns a loosely typed payload (Objective-C dictionaries from AppsFlyer/Adjust/Branch) into JSON. Booleans stay
    /// booleans (NSNumber-safe), dates become ISO-8601 strings, NSNull becomes null, anything else its description.
    static func json(_ value: Any?) -> JSONValue {
        guard let value else { return .null }
        switch value {
        case is NSNull: return .null
        case let v as JSONValue: return v
        case let v as String: return .string(v)
        case let v as NSNumber:
            if CFGetTypeID(v) == CFBooleanGetTypeID() { return .bool(v.boolValue) }
            if CFNumberIsFloatType(v) {
                let d = v.doubleValue
                return d.isFinite ? .number(d) : .string(String(describing: d))
            }
            return .int(v.intValue)
        case let v as Date: return .string(ISO8601.string(v))
        case let v as URL: return .string(v.absoluteString)
        case let v as UUID: return .string(v.uuidString)
        case let v as Data: return .string(v.base64EncodedString())
        case let v as [AnyHashable: Any]:
            var out: [String: JSONValue] = [:]
            for (k, item) in v { out[(k.base as? String) ?? String(describing: k.base)] = json(item) }
            return .object(out)
        case let v as [Any]: return .array(v.map { json($0) })
        default:
            if let opt = value as? OptionalProtocol { return opt.isNil ? .null : json(opt.unwrapped) }
            return .string(String(describing: value))
        }
    }
}

/// Lets `json(_:)` see through `Optional`s nested inside `Any` (e.g. `["campaign": campaignName as Any]`).
private protocol OptionalProtocol {
    var isNil: Bool { get }
    var unwrapped: Any { get }
}

extension Optional: OptionalProtocol {
    var isNil: Bool { self == nil }
    var unwrapped: Any { self! }
}
