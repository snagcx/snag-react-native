import Foundation

/// HTTP transport for /v1/sdk/*. Adds the app key and user token, decodes the error envelope, and on a 401
/// asks the session to re-authenticate once before giving up.
final class APIClient: @unchecked Sendable {
    let baseURL: URL
    let appKey: String
    private let session: URLSession
    /// Kill switch and Retry-After back-off, checked before every request.
    let gate: ServiceGate
    /// The user token and the identity generation it belongs to, under one lock: logout and user switches bump the
    /// generation and clear the token together, and a response for an older generation can never set it again
    /// (docs/IDENTITY_LIFECYCLE.md).
    private let identity = Locked<(generation: Int, token: String?)>((0, nil))
    /// Re-opens the session after the user token was rejected, for the given generation only; returns the new
    /// token. Throws `IdentityChanged` if the identity moved on since the rejected request was sent.
    var reauthenticate: (@Sendable (_ generation: Int, _ rejected: String?) async throws -> String)?

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let date = ISO8601.parse(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "Bad date \(s)"))
        }
        return d
    }()
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(ISO8601.string(date))
        }
        return e
    }()

    init(baseURL: URL, appKey: String, session: URLSession = .shared, gate: ServiceGate = ServiceGate()) {
        self.baseURL = baseURL
        self.appKey = appKey
        self.session = session
        self.gate = gate
    }

    var userToken: String? { identity.get().token }
    var generation: Int { identity.get().generation }
    /// Sets the token only if the identity is still `generation`. Returns false for a stale response.
    @discardableResult
    func setUserToken(_ t: String?, generation g: Int) -> Bool {
        identity.update { s -> Bool in
            guard s.generation == g else { return false }
            s.token = t
            return true
        }
    }
    /// Logout or a user switch: a new generation with no token. Returns the new generation.
    /// `swap` replaces the stored identity (the anonymous id) and runs under the same lock as the bump, so nobody
    /// can read the new generation and still find the previous user's anonymous id, or the other way round.
    @discardableResult
    func newIdentity(_ swap: () -> Void = {}) -> Int {
        identity.update { s -> Int in swap(); s.generation += 1; s.token = nil; return s.generation }
    }
    /// Takes back a token installed by `setUserToken`, if it is still the one in place for `generation`.
    func dropUserToken(_ t: String, generation g: Int) {
        identity.update { s in if s.generation == g, s.token == t { s.token = nil } }
    }

    /// `generation`: the identity the caller made this request for. If a logout or user switch came since, the
    /// request is not sent at all (`IdentityChanged`), so it can't go out with the next user's token.
    func send<T: Decodable>(_ method: String, _ path: String, body: (any Encodable)? = nil,
                            authenticated: Bool = true, generation: Int? = nil, as: T.Type = T.self) async throws -> T {
        let data = try await raw(method, path, body: body, authenticated: authenticated, retryAuth: authenticated,
                                 expected: generation)
        return try decode(data, path)
    }

    /// Sends with a specific user token instead of the current one: a retired identity's queued events go out with
    /// that identity's own token, never re-authenticated (that would open a session for the current user).
    func send<T: Decodable>(_ method: String, _ path: String, body: (any Encodable)? = nil, token: String,
                            as: T.Type = T.self) async throws -> T {
        let data = try await raw(method, path, body: body, authenticated: true, retryAuth: false, pinned: token)
        return try decode(data, path)
    }

    private func decode<T: Decodable>(_ data: Data, _ path: String) throws -> T {
        if T.self == Empty.self { return Empty() as! T }
        do { return try Self.decoder.decode(T.self, from: data.isEmpty ? Data("{}".utf8) : data) }
        catch { throw SnagError.decoding("\(path): \(error)") }
    }

    func sendVoid(_ method: String, _ path: String, body: (any Encodable)? = nil, tracking: Bool = false) async throws {
        _ = try await raw(method, path, body: body, authenticated: true, retryAuth: true,
                          base: tracking ? trackingBaseURL : nil)
    }

    /// Host for requests that carry tracking data (SnagAds' ad context with device identifiers). It is listed in
    /// SnagAds' NSPrivacyTrackingDomains, so iOS blocks it until the user allows tracking, while api.snag.cx stays
    /// reachable for everything else. A custom `apiURL` (tests, self-hosting) is used for both.
    var trackingBaseURL: URL {
        guard baseURL.host == "api.snag.cx", var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return baseURL
        }
        c.host = "ads.snag.cx"
        return c.url ?? baseURL
    }

    /// Multipart upload (`file` field), e.g. chat attachments.
    func upload<T: Decodable>(_ path: String, data: Data, filename: String, mimeType: String,
                              generation: Int? = nil) async throws -> T {
        let boundary = "snag-\(UUID().uuidString)"
        var body = Data()
        let safeName = filename.replacingOccurrences(of: "\"", with: "")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let out = try await raw("POST", path, body: nil, authenticated: true, retryAuth: true,
                                rawBody: (body, "multipart/form-data; boundary=\(boundary)"), timeout: 120,
                                expected: generation)
        do { return try Self.decoder.decode(T.self, from: out) } catch { throw SnagError.decoding("\(path): \(error)") }
    }

    /// `path` is already encoded: ids go in through `String.pathSegment` and query values through `queryValue`.
    func url(_ path: String, base: URL? = nil) throws -> URL {
        // Paths may carry a query string, which appendingPathComponent would escape.
        guard let u = URL(string: (base ?? baseURL).absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1/" + path) else {
            throw SnagError.api(status: 0, code: "invalid_url", message: "Couldn't build a URL for this request")
        }
        return u
    }

    private func raw(_ method: String, _ path: String, body: (any Encodable)?, authenticated: Bool,
                     retryAuth: Bool, rawBody: (Data, String)? = nil, timeout: TimeInterval = 30,
                     pinned: String? = nil, base: URL? = nil, expected: Int? = nil) async throws -> Data {
        try gate.admit(path)
        // One read: the token used is the one that belongs to the generation checked.
        let (generation, current) = identity.get()
        if let expected, expected != generation { throw IdentityChanged() }
        let sent = pinned ?? current
        var req = URLRequest(url: try url(path, base: base))
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(appKey, forHTTPHeaderField: "X-Snag-App-Key")
        req.setValue("snag-ios/\(Snag.sdkVersion)", forHTTPHeaderField: "X-Snag-SDK")
        if authenticated, let t = sent { req.setValue(t, forHTTPHeaderField: "X-Snag-User-Token") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try Self.encoder.encode(AnyEncodable(body))
        } else if let (data, type) = rawBody {
            req.setValue(type, forHTTPHeaderField: "Content-Type")
            req.httpBody = data
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: req) }
        catch { throw SnagError.network(error.localizedDescription) }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        Log.debug("\(method) \(path) → \(status)")
        if (200..<300).contains(status) { return data }
        let env = try? Self.decoder.decode(ErrorEnvelope.self, from: data)
        gate.observe(status: status, retryAfter: http?.value(forHTTPHeaderField: "Retry-After"), errorCode: env?.error.code)
        if status == 401, retryAuth, let reauth = reauthenticate {
            Log.info("User token rejected; re-opening the session")
            // Bound to the identity that sent this request: if the user changed meanwhile, reauth throws and this
            // request is never replayed under the new user.
            let fresh = try await reauth(generation, sent)
            guard identity.get().generation == generation else { throw IdentityChanged() }
            return try await raw(method, path, body: body, authenticated: authenticated, retryAuth: false,
                                 rawBody: rawBody, timeout: timeout, pinned: fresh, base: base)
        }
        throw SnagError.api(status: status, code: env?.error.code ?? "http_\(status)",
                            message: env?.error.message ?? HTTPURLResponse.localizedString(forStatusCode: status))
    }
}

struct Empty: Codable {}

extension String {
    private static let unreserved = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// One URL path segment: everything but ASCII letters, digits and `-._~` is percent-encoded, so an id with a
    /// space, `/`, `?`, `#` or non-ASCII characters stays one segment and never fails to make a URL.
    var pathSegment: String { addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? "" }
    /// A query value: same rule, so `&`, `+` and `=` survive (`billing & refunds`, `c++`).
    var queryValue: String { pathSegment }
}

/// The identity changed (logout or another user) while this call was in flight; its result was discarded.
struct IdentityChanged: Error, LocalizedError {
    var errorDescription: String? { "The user changed while this request was in flight; its result was discarded" }
}
private struct ErrorEnvelope: Decodable { struct E: Decodable { let code: String; let message: String }; let error: E }

struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ v: any Encodable) { value = v }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

enum ISO8601 {
    private final class Formatters: @unchecked Sendable {
        let lock = NSLock()
        let withFraction: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
        }()
        let plain = ISO8601DateFormatter()
    }
    private static let f = Formatters()
    static func string(_ d: Date) -> String { f.lock.lock(); defer { f.lock.unlock() }; return f.withFraction.string(from: d) }
    static func parse(_ s: String) -> Date? {
        f.lock.lock(); defer { f.lock.unlock() }
        return f.withFraction.date(from: s) ?? f.plain.date(from: s)
    }
}
