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

/// Owns the end-user session: anonymous id, user token, identify. Every API call that needs a user waits on
/// `ready()`, so calls made right after `configure()` are safe.
///
/// Identity changes (logout, a user switch) happen synchronously in `SnagCore.retireIdentity()`, which bumps the
/// API client's generation. Everything here captures the generation when it starts and applies a response only if
/// it's still current, so a late response can never bring back an earlier user (docs/IDENTITY_LIFECYCLE.md).
actor SessionManager {
    private let api: APIClient
    private let storage: SnagStorage
    private var opening: (generation: Int, task: Task<SessionResponse, Error>)?
    private(set) var user: SnagUser?
    private(set) var settings = SnagRemoteSettings(raw: [:])
    private(set) var unreadCount = 0
    /// `afterReset` is true for the fresh anonymous session opened after logout or a user switch.
    private var listeners: [(SessionResponse, _ afterReset: Bool, _ generation: Int) -> Void] = []

    init(api: APIClient, storage: SnagStorage) {
        self.api = api
        self.storage = storage
    }

    func onSession(_ fn: @escaping (SessionResponse, _ afterReset: Bool, _ generation: Int) -> Void) { listeners.append(fn) }

    var anonymousId: String { storage.ensureAnonymousId() }

    /// Opens a session if there isn't one (or the token was rejected). Concurrent callers for the same identity
    /// share one request; a caller whose identity changed meanwhile tries again for the new one.
    @discardableResult
    func ready() async throws -> String {
        for _ in 0..<3 {
            let g = api.generation
            if let t = api.userToken { return t }
            // A token saved by a previous launch lets queued calls go out while the launch session is refreshing.
            // The saved token belongs to one anonymous id: use it only if that id is still the current one once
            // it's installed, so a logout or user switch in between can't hand the previous user's token to the
            // next identity.
            let anon = anonymousId
            if let saved = storage.userToken(for: anon), api.setUserToken(saved, generation: g) {
                if storage.anonymousId == anon, api.generation == g { return saved }
                api.dropUserToken(saved, generation: g)
                continue
            }
            do { return try await open(traits: nil).token } catch is IdentityChanged { continue }
        }
        throw IdentityChanged()
    }

    /// POST /sdk/session. Called on launch and whenever the token is rejected.
    @discardableResult
    func open(traits: SnagTraits?) async throws -> SessionResponse {
        try await open(traits: traits, afterReset: false)
    }

    func openAfterReset() async throws -> SessionResponse {
        user = nil
        return try await open(traits: nil, afterReset: true)
    }

    private func open(traits: SnagTraits?, afterReset: Bool) async throws -> SessionResponse {
        let g = api.generation
        // Only join a request made for this same identity: one started before a logout belongs to the old user.
        if let opening, opening.generation == g { return try await opening.task.value }
        let anon = anonymousId
        let pending = storage.pendingIdentify
        let userId = storage.userId
        let sendTraits = traits?.isEmpty == false ? traits : (pending?.userId == userId ? pending?.traits : nil)
        let req = SessionRequest(anonymousId: anon, userId: userId, userHash: storage.userHash,
                                 traits: sendTraits?.isEmpty == false ? sendTraits : nil,
                                 device: DeviceInfo.current(deviceId: storage.deviceId))
        let api = self.api
        // Set the token inside the shared task: a concurrent caller awaiting `opening` can resume before this one
        // reaches apply(), and must not send its request without the token. Only for this generation.
        let task = Task {
            let r = try await api.send("POST", "sdk/session", body: req, authenticated: false, as: SessionResponse.self)
            guard api.setUserToken(r.token, generation: g) else { throw IdentityChanged() }
            return r
        }
        opening = (g, task)
        defer { if opening?.generation == g { opening = nil } }
        let r: SessionResponse
        do { r = try await task.value } catch let SnagError.api(status, code, _) where userId != nil
            && (status == 401 || status == 403) && code == "identity_verification_failed" {
            // A saved login the server refuses (wrong user hash): drop it rather than never opening a session.
            Log.error("Snag rejected the saved user's hash; continuing anonymously. Call identify() with a valid hash.")
            if api.generation == g, storage.userId == userId {
                storage.userId = nil; storage.userHash = nil; storage.pendingIdentify = nil
            }
            return try await open(traits: traits, afterReset: afterReset)
        }
        try apply(r, generation: g, anonymousId: anon, afterReset: afterReset)
        if let userId, storage.pendingIdentify?.userId == userId { storage.pendingIdentify = nil }
        return r
    }

    /// Invalidate the rejected token and open a fresh session, for the identity that sent the request only.
    func reauthenticate(generation g: Int, rejected: String?) async throws -> String {
        guard api.generation == g else { throw IdentityChanged() }
        // Someone else already replaced the rejected token for this identity: use theirs.
        if let t = api.userToken, t != rejected { return t }
        if opening?.generation != g {
            api.setUserToken(nil, generation: g)
            storage.setUserToken(nil, for: anonymousId)
        }
        let r = try await open(traits: nil)
        guard api.generation == g else { throw IdentityChanged() }
        return r.token
    }

    var currentUserId: String? { storage.userId }

    /// Identify on the current session. `SnagCore` has already stored the user id and hash (and retired the
    /// previous identity on a switch), so if this fails offline the next session opens as this user anyway.
    /// `generation` is the identity when identify() was called; if another identity call came after it, this one
    /// gives up rather than identify the newer session as the older user.
    func identify(userId: String, userHash: String?, traits: SnagTraits?, generation: Int? = nil) async throws -> SnagUser {
        let g = generation ?? api.generation
        guard api.generation == g, storage.userId == userId else { throw IdentityChanged() }
        let anon = anonymousId
        let token = try await ready()
        guard api.generation == g, storage.userId == userId else { throw IdentityChanged() }
        let r: SessionResponse
        do {
            r = try await api.send("POST", "sdk/identify",
                                   body: IdentifyRequest(userId: userId, userHash: userHash, traits: traits?.isEmpty == false ? traits : nil),
                                   generation: g, as: SessionResponse.self)
        } catch let SnagError.api(status, _, _) where (400..<500).contains(status) && ![401, 408, 429].contains(status) {
            if api.generation == g, storage.userId == userId { storage.userId = nil; storage.userHash = nil; storage.pendingIdentify = nil }
            throw SnagError.api(status: status, code: "identify_rejected", message: "Snag rejected identify(userId:)")
        } catch let SnagError.api(401, code, message) where code == "identity_verification_failed" {
            if api.generation == g, storage.userId == userId { storage.userId = nil; storage.userHash = nil; storage.pendingIdentify = nil }
            throw SnagError.api(status: 401, code: code, message: message)
        }
        _ = token
        guard api.setUserToken(r.token, generation: g) else { throw IdentityChanged() }
        try apply(r, generation: g, anonymousId: anon)
        if storage.pendingIdentify?.userId == userId { storage.pendingIdentify = nil }
        return r.user
    }

    /// A login saved while offline whose session was already open: send it now (on foreground, before a flush).
    func resumePendingIdentify() async {
        guard let p = storage.pendingIdentify, p.userId == storage.userId, api.userToken != nil else { return }
        _ = try? await identify(userId: p.userId, userHash: storage.userHash, traits: p.traits)
    }

    func setTraits(_ traits: SnagTraits, generation: Int? = nil) async throws -> SnagUser {
        let g = generation ?? api.generation
        guard api.generation == g else { throw IdentityChanged() }
        try await ready()
        let u: SnagUser = try await api.send("PATCH", "sdk/user", body: traits, generation: g)
        guard api.generation == g else { throw IdentityChanged() }
        user = u
        return u
    }

    func setUnreadCount(_ n: Int) { unreadCount = n }

    private func apply(_ r: SessionResponse, generation g: Int, anonymousId anon: String, afterReset: Bool = false) throws {
        guard api.generation == g else { throw IdentityChanged() }
        // Saved under the anonymous id the request was made for, never whichever id is current now.
        storage.setUserToken(r.token, for: anon)
        if storage.anonymousId == anon { storage.deviceId = r.deviceId }
        user = r.user
        settings = SnagRemoteSettings(raw: r.settings)
        unreadCount = r.unreadCount
        listeners.forEach { $0(r, afterReset, g) }
    }
}
