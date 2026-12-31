import Foundation

/// Sent with every event (docs/PRODUCT_ANALYTICS.md): the app version and session it happened in.
struct EventContext: Codable, Equatable, Sendable {
    let appVersion: String
    let sessionId: String?
    enum CodingKeys: String, CodingKey { case appVersion = "app_version", sessionId = "session_id" }
}

struct QueuedEvent: Codable, Equatable {
    let id: String
    let name: String
    let properties: [String: JSONValue]
    let timestamp: Date
    /// Optional: queues persisted by older SDK versions have none.
    var context: EventContext?
    /// The anonymous id of the identity that tracked it, captured when `track()` was called. It's sent only with
    /// that identity's token. Queues saved by older versions have none: they're given the identity stored at launch.
    var owner: String?
}

/// What goes over the wire: everything but the owner, which only decides which token sends it.
private struct WireEvent: Encodable {
    let id: String
    let name: String
    let properties: [String: JSONValue]
    let timestamp: Date
    let context: EventContext?
    init(_ e: QueuedEvent) { id = e.id; name = e.name; properties = e.properties; timestamp = e.timestamp; context = e.context }
}

private struct EventBatch: Encodable {
    let events: [WireEvent]
    init(_ events: [QueuedEvent]) { self.events = events.map(WireEvent.init) }
}

/// Durable track() queue: events are appended to a JSON file, sent in batches of up to 100, and kept across
/// launches while offline. Each event carries a client id, so a retried batch is de-duplicated by the server.
actor EventQueue {
    static let nameRegex = try! NSRegularExpression(pattern: "^[A-Za-z0-9_.:\\- ]{1,100}$")

    /// How long a retired identity's token is kept for its unsent events. After that they're dropped.
    static let retiredLimit: TimeInterval = 7 * 24 * 3600

    /// False while the user has analytics switched off (`Snag.setAnalyticsEnabled`).
    private let allowed: @Sendable () -> Bool
    private let api: APIClient
    private let session: SessionManager
    private let storage: SnagStorage?
    private let fileURL: URL?
    private let flushAt: Int
    private let maxEvents: Int
    private var events: [QueuedEvent] = []
    /// Events handed over by `track()`, synchronously and in call order. The actor drains it before anything else,
    /// so an explicit flush right after track() includes the event.
    private nonisolated let inbox = Locked<[QueuedEvent]>([])
    private var flushing = false
    /// Callers waiting on a flush already running get its result.
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    private var failures = 0
    private var retryAfter: Date?
    private var lastUpload: Date?
    /// Server-set floor between uploads (`min_flush_interval_seconds`), for load shedding.
    private var minFlushInterval: TimeInterval = 0
    /// Multiplier in 0.5...1.0 applied to each backoff so devices that failed together don't retry together.
    private let jitter: @Sendable () -> Double

    init(api: APIClient, session: SessionManager, storage: SnagStorage? = nil, fileURL: URL?, flushAt: Int, maxEvents: Int,
         jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.5...1.0) },
         allowed: @escaping @Sendable () -> Bool = { true }) {
        self.jitter = jitter
        self.allowed = allowed
        self.api = api
        self.session = session
        self.storage = storage
        self.fileURL = fileURL
        self.flushAt = flushAt
        self.maxEvents = maxEvents
        // Older versions saved no owner: the identity stored at launch is the best answer (that's whose token they
        // would have gone out with). Read now, before anything can change it; the file itself loads off this thread.
        legacyOwner = storage?.anonymousId
        Task { await self.loadSaved() }
    }

    private let legacyOwner: String?
    private var loaded = false

    /// Reads the saved queue on the actor, not in configure() (decoding 1,000 events took ~37 ms on an M4; see
    /// docs/PERFORMANCE_BENCHMARKS.md). Runs before anything else touches `events`, so nothing is overwritten.
    private func loadSaved() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        guard let saved = try? APIClient.decoder.decode([QueuedEvent].self, from: data) else {
            Log.warning("The saved event queue couldn't be read and was discarded")
            return
        }
        let legacy = legacyOwner
        let restored = saved.map { e in var e = e; if e.owner == nil { e.owner = legacy }; return e }
        let newer = events
        events = restored
        for e in newer { insert(e) }
        trim()
    }

    static func validate(_ name: String) -> Bool {
        !name.hasPrefix("snag_") &&
            nameRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    var count: Int { drainInbox(); return events.count }

    /// Called synchronously from `track()`: the event joins the queue in call order.
    nonisolated func submit(_ name: String, properties: [String: JSONValue], at date: Date, context: EventContext?, owner: String?) {
        let e = QueuedEvent(id: UUID().uuidString.lowercased(), name: name, properties: properties, timestamp: date,
                            context: context, owner: owner)
        inbox.update { $0.append(e) }
        Task { await self.drainInbox() }
    }

    private func drainInbox() {
        loadSaved()
        let new = inbox.update { v -> [QueuedEvent] in let out = v; v = []; return out }
        guard !new.isEmpty else { return }
        for e in new { insert(e) }
        trim()
        persist()
        if events.count >= flushAt, !flushing { Task { await self.flush() } }
    }

    private func insert(_ event: QueuedEvent) {
        // Keep the queue sorted by the time track() was called (events are almost always appended at the end).
        let at = events.lastIndex { $0.timestamp <= event.timestamp }.map { $0 + 1 } ?? 0
        events.insert(event, at: at)
    }

    private func trim() {
        if events.count > maxEvents {
            Log.warning("Event queue full; dropping \(events.count - maxEvents) oldest event(s)")
            events.removeFirst(events.count - maxEvents)
        }
    }

    func setMinFlushInterval(_ seconds: TimeInterval) { minFlushInterval = max(0, seconds) }

    /// Forget past failures (the SDK was just switched back on, so retry right away).
    func resetBackoff() { failures = 0; retryAfter = nil }

    /// Seconds to wait after the `failures`-th consecutive failure: min(5·2^n, 600) × jitter.
    static func backoff(failures: Int, jitter: Double) -> TimeInterval {
        min(pow(2, Double(failures)) * 5, 600) * min(max(jitter, 0.5), 1.0)
    }

    func enqueue(_ name: String, properties: [String: JSONValue], at date: Date = Date(), context: EventContext? = nil,
                 owner: String? = nil) {
        // track() hands events over on separate tasks, so they can arrive out of order: keep the queue sorted by
        // the time track() was called (events are almost always appended at the end).
        drainInbox()
        let event = QueuedEvent(id: UUID().uuidString.lowercased(), name: name, properties: properties, timestamp: date,
                                context: context, owner: owner ?? storage?.anonymousId)
        insert(event)
        trim()
        persist()
        if events.count >= flushAt { Task { await self.flush() } }
    }

    /// Send everything queued. Each batch holds one owner's events and goes out with that owner's token: the
    /// current identity's (re-authenticating if needed), or a retired identity's saved token, never another
    /// user's. Network and server errors keep events for later, with backoff.
    /// Returns true when the queue is empty afterwards. `force` (an explicit `Snag.flush()`) skips the client's own
    /// backoff and flush floor, but never the server's Retry-After pause or the kill switch. A caller arriving while
    /// a flush runs waits for it and gets its result.
    @discardableResult
    /// The user switched analytics off: nothing queued may be sent, whoever asks. Returns true if it was off.
    private func discardIfNotAllowed() -> Bool {
        guard !allowed() else { return false }
        if !events.isEmpty { events.removeAll(); persist() }
        return true
    }

    /// Analytics was switched off: drop what is queued and the signed-out users' saved tokens. Sends nothing, and
    /// does nothing if analytics is back on by the time it runs.
    func discardWhileOff() {
        drainInbox()
        if discardIfNotAllowed() { pruneRetired() }
    }

    func flush(force: Bool = false) async -> Bool {
        drainInbox()
        // Analytics off: nothing is left to send for anyone, so signed-out users' saved tokens go too.
        if discardIfNotAllowed() { pruneRetired(); return true }
        pruneRetired()
        if flushing {
            return await withCheckedContinuation { waiters.append($0) }
        }
        if events.isEmpty { return true }
        let now = api.gate.now()
        // Dormant: keep events on disk, don't grow the backoff. Paused: wait for the server's Retry-After.
        if api.gate.isDormant || api.gate.pausedUntil != nil { return false }
        if !force {
            if let r = retryAfter, r > now { return false }
            if let last = lastUpload, minFlushInterval > 0, now.timeIntervalSince(last) < minFlushInterval { return false }
        }
        flushing = true
        let ok = await sendAll(force: force)
        flushing = false
        pruneRetired()
        let w = waiters
        waiters = []
        w.forEach { $0.resume(returning: ok) }
        return ok
    }

    private func sendAll(force: Bool) async -> Bool {
        await session.resumePendingIdentify()
        while let first = events.first {
            // Switched off while this flush was running: stop before the next batch.
            if discardIfNotAllowed() { return true }
            // The server asked for uploads to be spaced out: one batch per interval, the rest on a later flush.
            // An explicit `Snag.flush()` sends everything, as it ignores the client's own backoff.
            if !force, minFlushInterval > 0, let last = lastUpload,
               api.gate.now().timeIntervalSince(last) < minFlushInterval { return false }
            let owner = first.owner
            let batch = Array(events.prefix { $0.owner == owner }.prefix(100))
            do {
                let current = storage?.anonymousId
                if owner == nil || owner == current {
                    let g = api.generation
                    try await session.ready()
                    // The identity changed while the session opened: these events now belong to a retired owner.
                    guard api.generation == g, storage?.anonymousId == current else { continue }
                    var budget = Self.splitBudget
                    try await deliver(batch, token: nil, generation: g, budget: &budget)
                } else if let owner, let token = storage?.userToken(for: owner) {
                    do {
                        var budget = Self.splitBudget
                        try await deliver(batch, token: token, budget: &budget)
                    } catch SnagError.api(let status, _, _) where status == 401 || status == 403 {
                        Log.warning("Dropping \(batch.count) event(s) from a signed-out user: their session is no longer valid")
                        removeAll(owner: owner)
                        continue
                    }
                } else {
                    Log.warning("Dropping \(batch.count) event(s) from a signed-out user: their session isn't available")
                    removeAll(owner: owner)
                    continue
                }
                failures = 0
                retryAfter = nil
            } catch is IdentityChanged {
                continue
            } catch SnagError.api(let status, let code, let message) where Self.isPermanent(status) {
                Log.error("Dropping \(batch.count) event(s) rejected by the API (\(code), \(status)):", serverMessage: message)
                remove(batch)
            } catch {
                if api.gate.isDormant { return false }
                failures += 1
                let delay = Self.backoff(failures: failures, jitter: jitter())
                var next = api.gate.now().addingTimeInterval(delay)
                if let paused = api.gate.pausedUntil, paused > next { next = paused }
                retryAfter = next
                Log.info("Event flush failed (\(error.localizedDescription)); retrying in \(Int(next.timeIntervalSince(api.gate.now())))s")
                return false
            }
        }
        return true
    }

    /// Extra requests one flush may spend isolating bad events by splitting batches.
    static let splitBudget = 16

    /// 4xx that won't change on retry, other than the ones a split can narrow down. 401 re-authenticates, and
    /// 408 (timeout) and 429 (rate limit) are temporary.
    static func isPermanent(_ status: Int) -> Bool {
        (400..<500).contains(status) && ![401, 408, 429].contains(status) && !isSplittable(status)
    }

    /// The server rejected something in the batch (400, 422) or its size (413): halving narrows it down.
    static func isSplittable(_ status: Int) -> Bool { status == 400 || status == 413 || status == 422 }

    /// Send a batch; on a 400/413/422, split it until the bad event is alone and drop only that one. Events that
    /// can't be encoded are dropped before sending. Network, 5xx, 408 and 429 errors are thrown for backoff.
    /// `generation` is the identity the batch was checked against (the current user's events): every request for it,
    /// the re-sent halves included, is refused once that identity is gone, and the events wait for their owner's turn.
    private func deliver(_ batch: [QueuedEvent], token: String?, generation: Int? = nil, budget: inout Int) async throws {
        let encodable = batch.filter { (try? APIClient.encoder.encode(WireEvent($0))) != nil }
        if encodable.count < batch.count {
            Log.error("Dropping \(batch.count - encodable.count) event(s) that can't be encoded as JSON")
            remove(batch.filter { e in !encodable.contains { $0.id == e.id } })
        }
        guard !encodable.isEmpty else { return }
        do {
            lastUpload = api.gate.now()
            if let token {
                let _: Empty = try await api.send("POST", "sdk/events", body: EventBatch(encodable), token: token)
            } else {
                let _: Empty = try await api.send("POST", "sdk/events", body: EventBatch(encodable), generation: generation)
            }
            remove(encodable)
        } catch SnagError.api(let status, let code, let message) where Self.isSplittable(status) {
            if encodable.count == 1 || budget <= 0 {
                Log.error("Dropping \(encodable.count) event(s) rejected by the API (\(code), \(status)):", serverMessage: message)
                remove(encodable)
                return
            }
            budget -= 2
            let mid = encodable.count / 2
            try await deliver(Array(encodable[..<mid]), token: token, generation: generation, budget: &budget)
            try await deliver(Array(encodable[mid...]), token: token, generation: generation, budget: &budget)
        }
    }

    /// Forget retired identities whose events are all sent (or too old to send), and delete their tokens.
    private func pruneRetired() {
        guard let storage, !storage.retiredIdentities.isEmpty else { return }
        let now = api.gate.now()
        var keep: [RetiredIdentity] = []
        for r in storage.retiredIdentities {
            let expired = now.timeIntervalSince(r.retiredAt) > Self.retiredLimit
            let hasEvents = events.contains { $0.owner == r.anonymousId }
            if expired && hasEvents {
                Log.warning("Dropping events from a user who signed out over 7 days ago without a connection")
                removeAll(owner: r.anonymousId)
            }
            if expired || !hasEvents {
                storage.setUserToken(nil, for: r.anonymousId)
            } else {
                keep.append(r)
            }
        }
        if keep != storage.retiredIdentities { storage.retiredIdentities = keep }
    }

    /// Drop every queued event of one user (`deleteUser`: they were erased, so nothing of theirs is sent).
    func clear(owner: String?) {
        drainInbox()
        removeAll(owner: owner)
    }

    private func removeAll(owner: String?) {
        events.removeAll { $0.owner == owner }
        persist()
    }

    private func remove(_ batch: [QueuedEvent]) {
        let ids = Set(batch.map(\.id))
        events.removeAll { ids.contains($0.id) }
        persist()
    }

    private func persist() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try APIClient.encoder.encode(events).write(to: fileURL, options: [.atomic])
        } catch {
            Log.warning("Couldn't persist the event queue: \(error.localizedDescription)")
        }
    }

    static func defaultFileURL(namespace: String) -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Snag", isDirectory: true)
            .appendingPathComponent("events-\(namespace.suffix(12)).json")
    }
}
