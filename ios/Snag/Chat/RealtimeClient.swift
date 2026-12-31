import Foundation

/// Server → SDK realtime events (schema v1, see backend docs/REALTIME.md).
public enum SnagRealtimeEvent: Sendable {
    case connected
    case disconnected
    case messageCreated(SnagMessage)
    case conversationUpdated(SnagConversation)
    /// The team read the conversation up to `at`.
    case conversationRead(conversationId: String, at: Date?)
    case typing(conversationId: String, isTyping: Bool, authorName: String?)
    /// In-app message pushed while the app is open (rendered by the engagement layer).
    case inAppMessage([String: JSONValue])
}

/// Fan-out of realtime events to any number of observers (messenger store, unread badge, in-app layer).
final class RealtimeBus: @unchecked Sendable {
    typealias Handler = @Sendable (SnagRealtimeEvent) -> Void
    /// Also gets the identity generation of the connection that delivered the event (nil for connection state).
    /// An observer that applies the event later, on another thread, compares it with the generation current then.
    typealias IdentifiedHandler = @Sendable (SnagRealtimeEvent, _ generation: Int?) -> Void
    private let handlers = Locked<[UUID: IdentifiedHandler]>([:])

    @discardableResult
    func subscribe(_ h: @escaping Handler) -> UUID { subscribe(identified: { e, _ in h(e) }) }

    @discardableResult
    func subscribe(identified h: @escaping IdentifiedHandler) -> UUID {
        let id = UUID()
        handlers.update { $0[id] = h }
        return id
    }
    func unsubscribe(_ id: UUID) { handlers.update { $0[id] = nil } }
    func emit(_ e: SnagRealtimeEvent, generation: Int? = nil) { handlers.get().values.forEach { $0(e, generation) } }
}

private struct Frame: Decodable {
    let type: String
    let data: JSONValue?
}

/// WebSocket connection to /v1/realtime. Runs while the app is in the foreground: pings every 30 s (which also keeps
/// the user "online", so replies arrive here instead of as pushes), reconnects with backoff, and re-authenticates
/// when the server closes with 4401.
actor RealtimeClient {
    static let closeUnauthorized = 4401
    /// The server's kill switch is on: stop reconnecting until config says otherwise.
    static let closeSDKDisabled = 4503

    private let api: APIClient
    private let session: SessionManager
    let bus: RealtimeBus
    private let urlSession: URLSession
    private var task: URLSessionWebSocketTask?
    private var running = false
    private var attempt = 0
    private var loop: Task<Void, Never>?
    /// Bumped by every start and stop. A loop only touches shared state while its own number is current, so a
    /// loop that finishes late can't clear a newer connection's socket or connected state.
    private var connection = 0
    private(set) var isConnected = false

    init(api: APIClient, session: SessionManager, bus: RealtimeBus, urlSession: URLSession = .shared) {
        self.api = api
        self.session = session
        self.bus = bus
        self.urlSession = urlSession
    }

    func start() {
        guard !running, !api.gate.isDormant else { return }
        running = true
        connection += 1
        let id = connection
        loop = Task { await self.run(id) }
    }

    func stop() {
        running = false
        connection += 1
        loop?.cancel()
        loop = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        setConnected(false)
    }

    /// Reconnect with the current token (after identify/logout changed the user).
    func restart() {
        guard running else { return }
        stop()
        start()
    }

    func sendTyping(conversationId: String, typing: Bool) async {
        await send(["v": 1, "type": typing ? "typing.start" : "typing.stop", "data": ["conversation_id": .string(conversationId)]])
    }

    private func send(_ frame: JSONValue) async {
        guard let task, isConnected, let data = try? JSONEncoder().encode(frame),
              let text = String(data: data, encoding: .utf8) else { return }
        try? await task.send(.string(text))
    }

    static func socketURL(base: URL, appKey: String, token: String) -> URL? {
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        c.scheme = c.scheme == "http" ? "ws" : "wss"
        c.path = (c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path) + "/v1/realtime"
        c.queryItems = [URLQueryItem(name: "app_key", value: appKey), URLQueryItem(name: "user_token", value: token)]
        return c.url
    }

    private func run(_ id: Int) async {
        func current() -> Bool { id == connection && running && !Task.isCancelled }
        while current() {
            if api.gate.isDormant { running = false; return }
            var closeCode: Int?
            var socket: URLSessionWebSocketTask?
            let generation = api.generation
            do {
                let token = try await session.ready()
                // stop(), a restart or a user change happened while the session opened.
                guard current(), api.generation == generation else { return }
                guard let url = Self.socketURL(base: api.baseURL, appKey: api.appKey, token: token) else { return }
                let t = urlSession.webSocketTask(with: url)
                socket = t
                task = t
                t.resume()
                let pinger = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 30_000_000_000)
                        await self?.send(["v": 1, "type": "ping", "data": [:]])
                    }
                }
                defer { pinger.cancel() }
                try await receive(t, id: id, generation: generation)
            } catch {
                closeCode = socket?.closeCode.rawValue // this loop's own socket, not a newer one
                Log.debug("Realtime disconnected: \(error.localizedDescription) (close \(closeCode ?? 0))")
            }
            socket?.cancel(with: .goingAway, reason: nil)
            guard current() else { return }
            task = nil
            setConnected(false)
            if closeCode == Self.closeSDKDisabled {
                api.gate.observe(status: 503, retryAfter: nil, errorCode: "sdk_disabled")
                running = false
                return
            }
            if closeCode == Self.closeUnauthorized {
                _ = try? await session.reauthenticate(generation: generation, rejected: api.userToken)
            }
            guard current() else { return }
            attempt += 1
            let delay = min(pow(2, Double(min(attempt, 5))), 30) * Double.random(in: 0.8...1.2)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }

    private func receive(_ t: URLSessionWebSocketTask, id: Int, generation: Int) async throws {
        while running && !Task.isCancelled {
            let msg = try await t.receive()
            // A retired connection, or one that belonged to a previous user: drop what it delivers.
            guard id == connection, api.generation == generation else { return }
            let data: Data
            switch msg {
            case .string(let s): data = Data(s.utf8)
            case .data(let d): data = d
            @unknown default: continue
            }
            handle(data, generation: generation)
        }
    }

    private func setConnected(_ v: Bool) {
        guard v != isConnected else { return }
        isConnected = v
        bus.emit(v ? .connected : .disconnected)
    }

    /// `generation`: the identity this frame's connection was opened for.
    func handle(_ data: Data, generation: Int? = nil) {
        guard let frame = try? JSONDecoder().decode(Frame.self, from: data) else { return }
        if let event = Self.decode(type: frame.type, data: frame.data) {
            if case .connected = event { attempt = 0; setConnected(true); return }
            bus.emit(event, generation: generation)
        }
    }

    static func decode(type: String, data: JSONValue?) -> SnagRealtimeEvent? {
        func model<T: Decodable>(_: T.Type) -> T? {
            guard let data, let raw = try? JSONEncoder().encode(data) else { return nil }
            return try? APIClient.decoder.decode(T.self, from: raw)
        }
        switch type {
        case "ready": return .connected
        case "message.created": return model(SnagMessage.self).map { .messageCreated($0) }
        case "conversation.updated": return model(SnagConversation.self).map { .conversationUpdated($0) }
        case "conversation.read":
            guard let id = data?["conversation_id"]?.stringValue else { return nil }
            return .conversationRead(conversationId: id, at: data?["at"]?.stringValue.flatMap(ISO8601.parse))
        case "typing":
            guard let id = data?["conversation_id"]?.stringValue else { return nil }
            return .typing(conversationId: id, isTyping: data?["typing"]?.boolValue ?? false,
                           authorName: data?["author"]?["name"]?.stringValue)
        case "inapp.message":
            if case .object(let o)? = data { return .inAppMessage(o) }
            return nil
        default: return nil
        }
    }
}
