import Foundation

struct SessionResponse: Decodable {
    let token: String
    let deviceId: String
    let user: SnagUser
    let settings: [String: JSONValue]
    let unreadCount: Int
    enum CodingKeys: String, CodingKey { case token, user, settings, deviceId = "device_id", unreadCount = "unread_count" }
}

private struct SessionRequest: Encodable {
    let anonymousId: String
    let userId: String?
    let userHash: String?
    let traits: SnagTraits?
    let device: DeviceInfo
    enum CodingKeys: String, CodingKey {
        case traits, device, anonymousId = "anonymous_id", userId = "user_id", userHash = "user_hash"
    }
}

private struct IdentifyRequest: Encodable {
    let userId: String
    let userHash: String?
    let traits: SnagTraits?
    enum CodingKeys: String, CodingKey { case traits, userId = "user_id", userHash = "user_hash" }
}

/// Owns the end-user identity: anonymous id, user token, identify/logout. Every API call that needs a user waits
/// on `ready()`, so calls made right after `configure()` are safe.
actor SessionManager {
    private let api: APIClient
    private let storage: SnagStorage
    private var opening: Task<SessionResponse, Error>?
    private(set) var user: SnagUser?
    private(set) var settings = SnagRemoteSettings(raw: [:])
    private(set) var unreadCount = 0
    /// `afterReset` is true for the fresh anonymous session opened by `reset()` (logout, or a user switch).
    private var listeners: [(SessionResponse, _ afterReset: Bool) -> Void] = []

    init(api: APIClient, storage: SnagStorage) {
        self.api = api
        self.storage = storage
    }

    func onSession(_ fn: @escaping (SessionResponse, _ afterReset: Bool) -> Void) { listeners.append(fn) }

    var anonymousId: String {
        if let a = storage.anonymousId { return a }
        let a = "anon_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        storage.anonymousId = a
        return a
    }

    /// Opens a session if there isn't one (or the token was rejected). Concurrent callers share one request.
    @discardableResult
    func ready() async throws -> String {
        if let t = api.userToken { return t }
        // A token saved by a previous launch lets queued calls go out while the launch session is refreshing.
        if let saved = storage.userToken(for: anonymousId) { api.setUserToken(saved); return saved }
        return try await open(traits: nil).token
    }

    /// POST /sdk/session. Called on launch and whenever the token is rejected.
    @discardableResult
    func open(traits: SnagTraits?) async throws -> SessionResponse {
        try await open(traits: traits, afterReset: false)
    }

    private func open(traits: SnagTraits?, afterReset: Bool) async throws -> SessionResponse {
        if let opening { return try await opening.value }
        let req = SessionRequest(anonymousId: anonymousId, userId: storage.userId, userHash: storage.userHash,
                                 traits: traits?.isEmpty == false ? traits : nil,
                                 device: DeviceInfo.current(deviceId: storage.deviceId))
        let api = self.api
        // Set the token inside the shared task: a concurrent caller awaiting `opening` can resume before this one
        // reaches apply(), and must not send its request without the token.
        let task = Task {
            let r = try await api.send("POST", "sdk/session", body: req, authenticated: false, as: SessionResponse.self)
            api.setUserToken(r.token)
            return r
        }
        opening = task
        defer { opening = nil }
        let r = try await task.value
        apply(r, afterReset: afterReset)
        return r
    }

    /// Invalidate the current token and open a fresh session (the APIClient calls this on 401).
    func reauthenticate() async throws -> String {
        if opening == nil { api.setUserToken(nil) }
        return try await open(traits: nil).token
    }

    var currentUserId: String? { storage.userId }

    func identify(userId: String, userHash: String?, traits: SnagTraits?) async throws -> SnagUser {
        // Switching from one identified user to another starts from a clean anonymous identity, so the second
        // user never inherits the first one's conversations.
        if let current = storage.userId, current != userId { _ = try await reset() }
        try await ready()
        let r = try await api.send("POST", "sdk/identify",
                                   body: IdentifyRequest(userId: userId, userHash: userHash, traits: traits?.isEmpty == false ? traits : nil),
                                   as: SessionResponse.self)
        storage.userId = userId
        storage.userHash = userHash
        apply(r)
        return r.user
    }

    func setTraits(_ traits: SnagTraits) async throws -> SnagUser {
        try await ready()
        let u: SnagUser = try await api.send("PATCH", "sdk/user", body: traits)
        user = u
        return u
    }

    /// Forget the user: new anonymous id, new session.
    func reset() async throws -> SessionResponse {
        storage.clearIdentity()
        api.setUserToken(nil)
        user = nil
        return try await open(traits: nil, afterReset: true)
    }

    func setUnreadCount(_ n: Int) { unreadCount = n }

    private func apply(_ r: SessionResponse, afterReset: Bool = false) {
        api.setUserToken(r.token)
        storage.setUserToken(r.token, for: anonymousId)
        storage.deviceId = r.deviceId
        user = r.user
        settings = SnagRemoteSettings(raw: r.settings)
        unreadCount = r.unreadCount
        listeners.forEach { $0(r, afterReset) }
    }
}
