import Foundation

/// The current end user as Snag knows them.
public struct SnagUser: Codable, Equatable, Sendable {
    /// Snag's id (`eu_…`).
    public let id: String
    /// Your user id, once `identify()` has been called.
    public let userId: String?
    public let anonymous: Bool
    public let email: String?
    public let name: String?
    public let avatarUrl: String?
    public let attributes: [String: JSONValue]
    /// Stable per-user token for StoreKit's `Product.PurchaseOption.appAccountToken(_:)`, so App Store purchases
    /// link to this user. nil if the backend didn't send one.
    public let appAccountToken: UUID?

    enum CodingKeys: String, CodingKey {
        case id, anonymous, email, name, attributes
        case userId = "user_id", avatarUrl = "avatar_url", appAccountToken = "app_account_token"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        userId = try c.decodeIfPresent(String.self, forKey: .userId)
        anonymous = try c.decodeIfPresent(Bool.self, forKey: .anonymous) ?? (userId == nil)
        email = try c.decodeIfPresent(String.self, forKey: .email).flatMap { $0.isEmpty ? nil : $0 }
        name = try c.decodeIfPresent(String.self, forKey: .name).flatMap { $0.isEmpty ? nil : $0 }
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl).flatMap { $0.isEmpty ? nil : $0 }
        attributes = try c.decodeIfPresent([String: JSONValue].self, forKey: .attributes) ?? [:]
        // Lenient: a malformed token must never break session decoding.
        appAccountToken = (try? c.decodeIfPresent(String.self, forKey: .appAccountToken)).flatMap { $0.flatMap(UUID.init(uuidString:)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(userId, forKey: .userId)
        try c.encode(anonymous, forKey: .anonymous)
        try c.encodeIfPresent(email, forKey: .email)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(avatarUrl, forKey: .avatarUrl)
        try c.encode(attributes, forKey: .attributes)
        try c.encodeIfPresent(appAccountToken?.uuidString.lowercased(), forKey: .appAccountToken)
    }
}

/// Profile fields you can set with `identify(userId:traits:)` or `setTraits(_:)`.
public struct SnagTraits: Codable, Equatable, Sendable {
    public var email: String?
    public var name: String?
    public var phone: String?
    public var avatarUrl: String?
    /// Custom attributes used in segments and message personalization, e.g. `["plan": "annual", "streak": 41]`.
    public var attributes: [String: JSONValue]?

    public init(email: String? = nil, name: String? = nil, phone: String? = nil, avatarUrl: String? = nil,
                attributes: [String: JSONValue]? = nil) {
        self.email = email; self.name = name; self.phone = phone; self.avatarUrl = avatarUrl; self.attributes = attributes
    }

    enum CodingKeys: String, CodingKey { case email, name, phone, attributes, avatarUrl = "avatar_url" }

    /// Non-finite numbers in `attributes` become null (see `JSONValue.sanitized()`).
    var sanitized: SnagTraits {
        guard let a = attributes else { return self }
        var t = self
        t.attributes = JSONValue.sanitized(a, what: "User attributes")
        return t
    }

    var isEmpty: Bool { email == nil && name == nil && phone == nil && avatarUrl == nil && (attributes ?? [:]).isEmpty }
}

/// Settings configured in the dashboard (Settings → Messenger) and sent with every session.
public struct SnagRemoteSettings: Equatable, Sendable {
    public let raw: [String: JSONValue]
    public var greeting: String? { raw["greeting"]?.stringValue }
    public var teamName: String? { raw["team_name"]?.stringValue }
    public var replyTime: String? { raw["reply_time"]?.stringValue }
    public var requireEmailForAnonymous: Bool { raw["require_email_for_anonymous"]?.boolValue ?? false }
    public var theme: [String: JSONValue] { if case .object(let o)? = raw["theme"] { return o }; return [:] }
}

/// Errors surfaced by async APIs.
public enum SnagError: Error, Equatable, LocalizedError {
    case notConfigured
    case invalidEventName(String)
    case api(status: Int, code: String, message: String)
    case network(String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Snag.configure(appKey:) has not been called"
        case .invalidEventName(let n): return "Invalid event name '\(n)'. Use letters, digits, _ . : - and spaces (max 100), not starting with 'snag_'."
        case .api(let status, let code, let message): return "Snag API \(status) \(code): \(message)"
        case .network(let m): return "Network error: \(m)"
        case .decoding(let m): return "Unexpected response: \(m)"
        }
    }
}
