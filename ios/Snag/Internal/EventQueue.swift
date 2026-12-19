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
}

private struct EventBatch: Encodable { let events: [QueuedEvent] }

/// Durable track() queue: events are appended to a JSON file, sent in batches of up to 100, and kept across
/// launches while offline. Each event carries a client id, so a retried batch is de-duplicated by the server.
actor EventQueue {
    static let nameRegex = try! NSRegularExpression(pattern: "^[A-Za-z0-9_.:\\- ]{1,100}$")

    private let api: APIClient
    private let session: SessionManager
    private let fileURL: URL?
    private let flushAt: Int
    private let maxEvents: Int
    private var events: [QueuedEvent] = []
    private var flushing = false
    private var failures = 0
    private var retryAfter: Date?
    private var lastUpload: Date?
    /// Server-set floor between uploads (`min_flush_interval_seconds`), for load shedding.
    private var minFlushInterval: TimeInterval = 0
    /// Multiplier in 0.5...1.0 applied to each backoff so devices that failed together don't retry together.
    private let jitter: @Sendable () -> Double

    init(api: APIClient, session: SessionManager, fileURL: URL?, flushAt: Int, maxEvents: Int,
         jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.5...1.0) }) {
        self.jitter = jitter
        self.api = api
        self.session = session
        self.fileURL = fileURL
        self.flushAt = flushAt
        self.maxEvents = maxEvents
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? APIClient.decoder.decode([QueuedEvent].self, from: data) {
            events = saved
        }
    }

    static func validate(_ name: String) -> Bool {
        !name.hasPrefix("snag_") &&
            nameRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    var count: Int { events.count }

    func setMinFlushInterval(_ seconds: TimeInterval) { minFlushInterval = max(0, seconds) }

    /// Forget past failures (the SDK was just switched back on, so retry right away).
    func resetBackoff() { failures = 0; retryAfter = nil }

    /// Seconds to wait after the `failures`-th consecutive failure: min(5·2^n, 600) × jitter.
    static func backoff(failures: Int, jitter: Double) -> TimeInterval {
        min(pow(2, Double(failures)) * 5, 600) * min(max(jitter, 0.5), 1.0)
    }

    func enqueue(_ name: String, properties: [String: JSONValue], at date: Date = Date(), context: EventContext? = nil) {
        // track() hands events over on separate tasks, so they can arrive out of order: keep the queue sorted by
        // the time track() was called (events are almost always appended at the end).
        let event = QueuedEvent(id: UUID().uuidString.lowercased(), name: name, properties: properties, timestamp: date,
                                context: context)
        let at = events.lastIndex { $0.timestamp <= date }.map { $0 + 1 } ?? 0
        events.insert(event, at: at)
        if events.count > maxEvents {
            Log.warning("Event queue full; dropping \(events.count - maxEvents) oldest event(s)")
            events.removeFirst(events.count - maxEvents)
        }
        persist()
        if events.count >= flushAt { Task { await self.flush() } }
    }

    /// Send everything queued. Network/server errors keep events for later (with backoff); a 4xx other than
    /// 401/429 drops the batch, since resending it would fail the same way.
    @discardableResult
    func flush() async -> Bool {
        if flushing || events.isEmpty { return events.isEmpty }
        let now = api.gate.now()
        // Dormant: keep events on disk, don't grow the backoff. Paused: wait for the server's Retry-After.
        if api.gate.isDormant || api.gate.pausedUntil != nil { return false }
        if let r = retryAfter, r > now { return false }
        if let last = lastUpload, minFlushInterval > 0, now.timeIntervalSince(last) < minFlushInterval { return false }
        flushing = true
        defer { flushing = false }
        while !events.isEmpty {
            let batch = Array(events.prefix(100))
            do {
                try await session.ready()
                lastUpload = api.gate.now()
                let _: Empty = try await api.send("POST", "sdk/events", body: EventBatch(events: batch))
                remove(batch)
                failures = 0
                retryAfter = nil
            } catch SnagError.api(let status, let code, let message) where (400..<500).contains(status) && status != 401 && status != 429 {
                Log.error("Dropping \(batch.count) event(s) rejected by the API (\(code)): \(message)")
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
