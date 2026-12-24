import Foundation

// MARK: Public API (backend docs/FEATURE_FLAGS.md, "SDK public API")

/// A type ``Snag/config(_:default:)`` can return: `String`, `Int`, `Double` or `Bool`.
public protocol SnagConfigValue: Sendable {
    /// The flag's value as this type, or nil when its JSON type doesn't match (the caller's default is used).
    init?(flagValue: JSONValue)
}

extension Bool: SnagConfigValue {
    public init?(flagValue: JSONValue) {
        guard case .bool(let b) = flagValue else { return nil }
        self = b
    }
}

extension String: SnagConfigValue {
    public init?(flagValue: JSONValue) {
        guard case .string(let s) = flagValue else { return nil }
        self = s
    }
}

extension Int: SnagConfigValue {
    /// Integral JSON numbers only: `3` and `3.0` match, `3.5` doesn't.
    public init?(flagValue: JSONValue) {
        switch flagValue {
        case .int(let i): self = i
        case .number(let d): guard let i = Int(exactly: d) else { return nil }; self = i
        default: return nil
        }
    }
}

extension Double: SnagConfigValue {
    /// Any JSON number.
    public init?(flagValue: JSONValue) {
        switch flagValue {
        case .int(let i): self = Double(i)
        case .number(let d): self = d
        default: return nil
        }
    }
}

/// Returned by ``Snag/onFlagsChanged(_:)``. Call ``cancel()`` to stop receiving changes.
public final class SnagFlagsListener: Sendable {
    let id = UUID()
    init() {}

    /// Stops calling the handler. Safe to call more than once.
    public func cancel() { _ = Snag.flagListeners.update { $0.removeValue(forKey: id) } }
}

extension Snag {
    /// A feature flag: the cached value when it's a boolean, else `default`. Never blocks and never throws; before the
    /// first fetch ever completes, and for unknown keys, it returns `default`.
    ///
    /// ```swift
    /// if Snag.flag("new_onboarding", default: false) { showNewOnboarding() }
    /// ```
    public static func flag(_ key: String, default defaultValue: Bool) -> Bool {
        config(key, default: defaultValue)
    }

    /// A remote config value: the cached value when its JSON type matches `default`'s, else `default`.
    /// Integral JSON numbers convert to `Int`; any JSON number converts to `Double`.
    ///
    /// ```swift
    /// let title = Snag.config("paywall_copy", default: "Start your free trial")
    /// let freeLessons = Snag.config("free_lessons", default: 3)
    /// ```
    public static func config<T: SnagConfigValue>(_ key: String, default defaultValue: T) -> T {
        current?.flags.read(key) { T(flagValue: $0.value) } ?? defaultValue
    }

    /// A JSON remote config value (any JSON type), or nil when the key isn't in the cache.
    ///
    /// ```swift
    /// if case .object(let plans)? = Snag.config("paywall_plans") { … }
    /// ```
    public static func config(_ key: String) -> JSONValue? {
        current?.flags.read(key) { $0.value }
    }

    /// The variant the user was served for `key` (e.g. `"on"`, `"v2"`, `"override"`), or nil when it isn't cached.
    public static func flagVariant(_ key: String) -> String? {
        current?.flags.read(key) { $0.variant }
    }

    /// Every cached flag and config value by key. Reading this doesn't record exposures.
    public static var flags: [String: JSONValue] { current?.flags.values ?? [:] }

    /// Fetches flags now. Snag also fetches when a session opens, after `identify` and `logout`, and when the app comes
    /// to the foreground once the server's refresh interval has passed. The completion gets every value, on the main
    /// queue; on failure the cached values stay in place.
    public static func refreshFlags(completion: (@MainActor @Sendable (Result<[String: JSONValue], Error>) -> Void)? = nil) {
        run(completion) { try await $0.flags.refresh() }
    }

    /// Calls `handler` on the main queue with every value whenever a fetch changes them. Not called for the values
    /// loaded from the device at launch. Keep the returned listener and call ``SnagFlagsListener/cancel()`` to stop.
    ///
    /// ```swift
    /// flagsListener = Snag.onFlagsChanged { flags in self.reloadPaywall() }
    /// ```
    @discardableResult
    public static func onFlagsChanged(_ handler: @escaping @MainActor @Sendable ([String: JSONValue]) -> Void) -> SnagFlagsListener {
        let listener = SnagFlagsListener()
        flagListeners.update { $0[listener.id] = handler }
        return listener
    }

    /// Global so listeners survive a re-`configure()` and can be added before it.
    static let flagListeners = Locked<[UUID: @MainActor @Sendable ([String: JSONValue]) -> Void]>([:])

    static func notifyFlagListeners(_ values: [String: JSONValue]) {
        let handlers = Array(flagListeners.get().values)
        guard !handlers.isEmpty else { return }
        Task { @MainActor in handlers.forEach { $0(values) } }
    }
}

// MARK: Cache and fetch

/// The last `GET /v1/sdk/flags` response, persisted per app key so reads work at launch before any fetch.
struct FlagsSnapshot: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var value: JSONValue
        var variant: String?

        init(value: JSONValue, variant: String?) { self.value = value; self.variant = variant }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            value = try c.decodeIfPresent(JSONValue.self, forKey: .value) ?? .null
            variant = try c.decodeIfPresent(String.self, forKey: .variant)
        }
    }

    var flags: [String: Entry]
    var etag: String
    /// The last successful fetch, and how long until the next foreground may fetch again.
    var fetchedAt: Date
    var checkAgainIn: TimeInterval
    /// Whose values these are: the app's user id, else the anonymous id. A snapshot for anyone else is never served.
    var owner: String?
}

private struct FlagsResponse: Decodable {
    let flags: [String: FlagsSnapshot.Entry]
    let checkAgainIn: Double?
    let etag: String?
    enum CodingKeys: String, CodingKey { case flags, etag, checkAgainIn = "check_again_in" }
}

/// Feature flags and remote config for one SDK instance. Reads are synchronous and come from the cache; fetches
/// coalesce, and a fetch that finishes after the user changed is thrown away.
final class FeatureFlags: @unchecked Sendable {
    static let exposureEvent = "snag_flag_exposed"
    static let defaultCheckAgainIn: TimeInterval = 300

    private struct State {
        var snapshot: FlagsSnapshot?
        /// Bumped on every user change; a fetch started under an older generation is discarded.
        var generation = 0
        /// User changes (identify to someone else, logout) in progress: nothing is fetched or applied meanwhile.
        var changingUser = 0
        var fetching: (generation: Int, task: Task<[String: JSONValue], Error>)?
        /// Keys already exposed in `exposureSession`.
        var exposureSession: String?
        var exposed: Set<String> = []
    }

    private let state: Locked<State>
    private let api: APIClient
    private let session: SessionManager
    private let storage: SnagStorage
    private let now: @Sendable () -> Date
    /// Set once by the core right after init: the analytics session id, the event recorder and the change hook.
    var sessionId: @Sendable () -> String? = { nil }
    var record: @Sendable (String, [String: JSONValue]) -> Void = { _, _ in }
    var onChange: @Sendable ([String: JSONValue]) -> Void = { _ in }

    init(api: APIClient, session: SessionManager, storage: SnagStorage, now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api
        self.session = session
        self.storage = storage
        self.now = now
        var cached = storage.flags
        if let c = cached, !Self.ownsCache(c.owner, storage) {
            cached = nil
            storage.flags = nil
        }
        state = Locked(State(snapshot: cached))
    }

    static func owner(_ storage: SnagStorage) -> String? { storage.userId ?? storage.anonymousId }

    /// The cache belongs to the current user: saved for them, or for this device's anonymous profile, which merged into
    /// them at the first identify (the refetch then re-saves it under the user id). A logout or user switch replaces the
    /// anonymous id, so another user's cache never matches.
    static func ownsCache(_ owner: String?, _ storage: SnagStorage) -> Bool {
        guard let owner else { return false }
        return owner == storage.userId || owner == storage.anonymousId
    }

    var values: [String: JSONValue] { state.get().snapshot?.flags.mapValues(\.value) ?? [:] }

    /// Reads `key` through `use` (nil = the caller falls back to its default). Records `snag_flag_exposed` the first
    /// time this session a read returns a cached value; a missing key or a type mismatch records nothing.
    func read<R>(_ key: String, _ use: (FlagsSnapshot.Entry) -> R?) -> R? {
        guard let entry = state.get().snapshot?.flags[key], let result = use(entry) else { return nil }
        let sid = sessionId()
        let firstRead = state.update { s -> Bool in
            if s.exposureSession != sid { s.exposureSession = sid; s.exposed = [] }
            return s.exposed.insert(key).inserted
        }
        if firstRead {
            record(Self.exposureEvent, ["flag": .string(key), "variant": entry.variant.map { .string($0) } ?? .null])
        }
        return result
    }

    /// The user is changing: forget the old user's values (in memory and on disk) right away. Until the matching
    /// `endUserChange()`, reads return defaults and no fetch is applied, so one user's values never reach another.
    func beginUserChange() {
        state.update { s in
            s.snapshot = nil
            s.generation += 1
            s.changingUser += 1
            s.exposed = []
            storage.flags = nil
        }
    }

    /// The new user's session is in place (or the change failed); the next `refresh()` fetches their values.
    func endUserChange() {
        state.update { s in
            s.generation += 1
            s.changingUser = max(0, s.changingUser - 1)
        }
    }

    /// The anonymous user is being identified: keep the cached values (the anonymous profile merges into the user),
    /// but discard any fetch already in flight, so an anonymous response can't land after identify and the next
    /// `refresh()` makes a fresh request.
    func invalidateFetches() {
        state.update { s in s.generation += 1 }
    }

    /// Foreground: fetch once `check_again_in` has passed since the last successful fetch.
    var isDue: Bool {
        guard let s = state.get().snapshot else { return true }
        return now() >= s.fetchedAt.addingTimeInterval(s.checkAgainIn)
    }

    func refreshIfDue() async {
        guard isDue else { return }
        _ = try? await refresh()
    }

    /// Fetch now (joining a fetch already running for the same user). Returns every value for the current user.
    @discardableResult
    func refresh() async throws -> [String: JSONValue] {
        let task = state.update { s -> Task<[String: JSONValue], Error>? in
            if s.changingUser > 0 { return nil }
            if let f = s.fetching, f.generation == s.generation { return f.task }
            let gen = s.generation
            let t = Task { try await self.fetch(generation: gen) }
            s.fetching = (gen, t)
            return t
        }
        guard let task else { return values } // mid user change: the change's own refresh fetches
        return try await task.value
    }

    private func fetch(generation: Int) async throws -> [String: JSONValue] {
        defer { state.update { s in if s.fetching?.generation == generation { s.fetching = nil } } }
        // Kill switch: no request at all; reads keep serving the cache.
        if api.gate.isDormant { throw SnagError.api(status: 503, code: "sdk_disabled", message: "Snag is paused for this app") }
        try await session.ready()
        let owner = Self.owner(storage)
        let r: FlagsResponse = try await api.send("GET", "sdk/flags")
        let snapshot = FlagsSnapshot(flags: r.flags, etag: r.etag ?? "", fetchedAt: now(),
                                     checkAgainIn: max(0, r.checkAgainIn ?? Self.defaultCheckAgainIn), owner: owner)
        let outcome = state.update { s -> (applied: Bool, changed: Bool) in
            guard s.generation == generation, s.changingUser == 0 else { return (false, false) }
            // The etag is a hash of `flags`; compare the values themselves only when an etag is missing.
            let changed: Bool
            if let old = s.snapshot, !old.etag.isEmpty, !snapshot.etag.isEmpty {
                changed = old.etag != snapshot.etag
            } else {
                changed = s.snapshot?.flags != snapshot.flags
            }
            s.snapshot = snapshot
            storage.flags = snapshot
            return (true, changed)
        }
        // The user changed while this was in flight: these values were theirs. Fetch for the new user instead.
        guard outcome.applied else { return try await refresh() }
        let values = snapshot.flags.mapValues(\.value)
        if outcome.changed { onChange(values) }
        Log.debug("Fetched \(values.count) flags")
        return values
    }
}
