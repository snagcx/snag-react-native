import Foundation
import Combine

/// A message the user sent that the server hasn't confirmed yet.
public struct PendingMessage: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case sending, failed(String) }
    public let id: String // client id
    public let body: String
    public let imageData: Data?
    public let fileName: String?
    public var state: State
    public let createdAt: Date
}

public enum ChatItem: Identifiable, Equatable {
    case message(SnagMessage)
    case pending(PendingMessage)
    public var id: String {
        switch self { case .message(let m): return m.id; case .pending(let p): return "pending-" + p.id }
    }
}

/// An attachment chosen in the composer, uploaded when the message is sent.
public struct DraftAttachment: Equatable, Sendable {
    public let data: Data
    public let filename: String
    public let mimeType: String
    public init(data: Data, filename: String, mimeType: String) { self.data = data; self.filename = filename; self.mimeType = mimeType }
}

/// Home screen state: remote settings and the user's conversations. Public so apps can build a custom UI.
@MainActor
public final class MessengerStore: ObservableObject {
    @Published public private(set) var conversations: [SnagConversation] = []
    @Published public private(set) var settings = SnagRemoteSettings(raw: [:])
    @Published public private(set) var user: SnagUser?
    @Published public private(set) var isLoading = false
    @Published public private(set) var error: String?
    @Published public private(set) var isConnected = false

    let core: SnagCore
    private var sub: UUID?
    private var cancellables = Set<AnyCancellable>()

    init(core: SnagCore) {
        self.core = core
        user = core.cachedUser.get()
        sub = core.bus.subscribe(identified: { [weak self] e, g in Task { @MainActor in self?.apply(e, generation: g) } })
        // Logout or a user switch: the previous user's conversations go at once, before any network call.
        NotificationCenter.default.publisher(for: SnagCore.identityRetired, object: core)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.clearForNewUser() }
            .store(in: &cancellables)
        // identify()/logout() can finish after the messenger opened: reload for the new user.
        NotificationCenter.default.publisher(for: SnagCore.sessionChanged, object: core)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.refresh() } }
            .store(in: &cancellables)
        Task { settings = await core.session.settings }
    }

    /// The store for the configured SDK, or nil before `Snag.configure`.
    public static func make() -> MessengerStore? { Snag.current.map { MessengerStore(core: $0) } }

    deinit {
        if let sub { core.bus.unsubscribe(sub) }
    }

    private func clearForNewUser() {
        conversations = []
        user = nil
        error = nil
    }

    public func refresh() async {
        isLoading = conversations.isEmpty
        defer { isLoading = false }
        let g = core.api.generation
        do {
            let list = try await core.chat.conversations()
            guard core.api.generation == g else { return } // a previous user's list
            conversations = list.sorted { ($0.lastMessageAt ?? $0.createdAt) > ($1.lastMessageAt ?? $1.createdAt) }
            settings = await core.session.settings
            user = core.cachedUser.get()
            isConnected = await core.realtime.isConnected
            error = nil
            core.setUnread(conversations.reduce(0) { $0 + $1.unreadCount })
        } catch {
            self.error = error.localizedDescription
        }
    }

    public func conversationStore(for id: String?) -> ConversationStore { ConversationStore(core: core, conversationId: id) }

    /// `g` is the identity whose connection delivered the event: one that arrives here after a logout or user
    /// switch belongs to the previous user and is dropped.
    private func apply(_ e: SnagRealtimeEvent, generation g: Int? = nil) {
        if let g, g != core.api.generation { return }
        switch e {
        case .connected:
            isConnected = true
            Task { await refresh() } // catch up after reconnecting
        case .disconnected: isConnected = false
        case .conversationUpdated(let c):
            if let i = conversations.firstIndex(where: { $0.id == c.id }) { conversations[i] = c } else { conversations.insert(c, at: 0) }
            conversations.sort { ($0.lastMessageAt ?? $0.createdAt) > ($1.lastMessageAt ?? $1.createdAt) }
        default: break
        }
    }
}

/// One conversation thread (or a new one, when `conversationId` is nil until the first message is sent).
@MainActor
public final class ConversationStore: ObservableObject {
    @Published public private(set) var conversation: SnagConversation?
    @Published public private(set) var items: [ChatItem] = []
    @Published public private(set) var hasMore = false
    @Published public private(set) var isLoading = false
    @Published public private(set) var agentTyping: String?
    @Published public private(set) var error: String?
    @Published public private(set) var readByAgentAt: Date?
    @Published public var draft = "" { didSet { draftChanged() } }

    public private(set) var conversationId: String?
    let core: SnagCore
    private var messages: [SnagMessage] = []
    private var pending: [PendingMessage] = []
    private var drafts: [String: DraftAttachment] = [:] // client id → attachment, kept for retry
    private var sub: UUID?
    private var isVisible = false
    private var typingSent = false
    private var typingStopTask: Task<Void, Never>?
    private var agentTypingClear: Task<Void, Never>?
    /// The request creating this conversation, while it runs: messages sent meanwhile wait for it and go into the
    /// same conversation instead of each starting a new one.
    private var creating: Task<String, Error>?
    /// The identity this thread belongs to; after logout or a user switch it shows nothing and sends nothing.
    private let generation: Int
    private var cancellables = Set<AnyCancellable>()

    init(core: SnagCore, conversationId: String?) {
        self.core = core
        self.conversationId = conversationId
        generation = core.api.generation
        sub = core.bus.subscribe(identified: { [weak self] e, g in Task { @MainActor in self?.apply(e, generation: g) } })
        NotificationCenter.default.publisher(for: SnagCore.identityRetired, object: core)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.clearForNewUser() }
            .store(in: &cancellables)
    }

    private var isCurrent: Bool { core.api.generation == generation }

    private func clearForNewUser() {
        conversation = nil
        messages = []
        pending = []
        drafts = [:]
        creating?.cancel()
        creating = nil
        typingStopTask?.cancel()
        typingSent = false
        agentTyping = nil
        readByAgentAt = nil
        hasMore = false
        rebuild()
    }

    deinit { if let sub { core.bus.unsubscribe(sub) } }

    public var isNew: Bool { conversationId == nil }

    public func load() async {
        guard isCurrent, let id = conversationId else { return }
        isLoading = messages.isEmpty
        defer { isLoading = false }
        do {
            async let conv = core.chat.conversation(id)
            async let page = core.chat.messages(id)
            let (c, p) = try await (conv, page)
            guard isCurrent else { return }
            conversation = c
            hasMore = p.hasMore
            merge(p.data)
            error = nil
            if isVisible { markRead() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    public func loadOlder() async {
        guard let id = conversationId, hasMore, let oldest = messages.first?.id else { return }
        do {
            let p = try await core.chat.messages(id, before: oldest)
            guard isCurrent else { return }
            hasMore = p.hasMore
            merge(p.data)
        } catch { self.error = error.localizedDescription }
    }

    /// Call when the thread is on screen (marks agent replies read) or leaves it.
    public func setVisible(_ visible: Bool) {
        isVisible = visible
        if visible { markRead() } else { stopTyping() }
    }

    public func send(attachment: DraftAttachment? = nil) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || attachment != nil, isCurrent else { return }
        draft = ""
        stopTyping()
        let p = PendingMessage(id: UUID().uuidString.lowercased(), body: text,
                               imageData: attachment?.mimeType.hasPrefix("image/") == true ? attachment?.data : nil,
                               fileName: attachment?.filename, state: .sending, createdAt: Date())
        if let attachment { drafts[p.id] = attachment }
        pending.append(p)
        rebuild()
        Task { await deliver(p) }
    }

    public func retry(_ clientId: String) {
        guard let i = pending.firstIndex(where: { $0.id == clientId }) else { return }
        pending[i].state = .sending
        rebuild()
        let p = pending[i]
        Task { await deliver(p) }
    }

    public func discard(_ clientId: String) {
        pending.removeAll { $0.id == clientId }
        drafts[clientId] = nil
        rebuild()
    }

    public func rate(_ rating: Int, comment: String = "") async {
        guard let id = conversationId else { return }
        do {
            try await core.chat.rate(id, rating: rating, comment: comment)
            conversation?.csatRating = rating
        } catch { self.error = error.localizedDescription }
    }

    // MARK: - Internals

    private func deliver(_ p: PendingMessage) async {
        do {
            var attachmentIds: [String] = []
            // Every request carries this thread's identity: after a logout or user switch none of them is sent.
            let g = generation
            guard isCurrent else { return }
            if let a = drafts[p.id] {
                attachmentIds = [try await core.chat.upload(data: a.data, filename: a.filename, mimeType: a.mimeType,
                                                            generation: g).id]
            }
            guard isCurrent else { return }
            let message: SnagMessage
            if conversationId == nil, let creating {
                // Another message is creating the conversation: wait for it (a failure there lets this one start it).
                _ = try? await creating.value
            }
            guard isCurrent else { return }
            if let id = conversationId {
                message = try await core.chat.send(id, body: p.body, attachmentIds: attachmentIds, clientId: p.id,
                                                   generation: g)
            } else {
                let core = self.core
                let start = Task { @MainActor [weak self] () throws -> String in
                    let created = try await core.chat.start(body: p.body, attachmentIds: attachmentIds, clientId: p.id,
                                                            generation: g)
                    if let self, self.isCurrent {
                        self.conversationId = created.conversation.id
                        self.conversation = created.conversation
                        self.drafts[p.id] = nil
                        self.merge([created.message])
                    }
                    return created.conversation.id
                }
                creating = start
                defer { if creating == start { creating = nil } }
                _ = try await start.value
                return
            }
            guard isCurrent else { return }
            drafts[p.id] = nil
            merge([message])
        } catch {
            if let i = pending.firstIndex(where: { $0.id == p.id }) {
                pending[i].state = .failed(error.localizedDescription)
                rebuild()
            }
        }
    }

    private func merge(_ incoming: [SnagMessage]) {
        guard !incoming.isEmpty else { return }
        var byId = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        for m in incoming { byId[m.id] = m }
        messages = byId.values.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        let confirmed = Set(messages.map(\.clientId).filter { !$0.isEmpty })
        pending.removeAll { confirmed.contains($0.id) }
        readByAgentAt = messages.compactMap(\.readByAgentAt).max() ?? readByAgentAt
        rebuild()
    }

    private func rebuild() {
        items = messages.map { .message($0) } + pending.map { .pending($0) }
    }

    private func markRead() {
        guard let id = conversationId, messages.contains(where: { !$0.isFromUser }) else { return }
        Task { try? await core.chat.markRead(id) }
        if conversation?.unreadCount ?? 0 > 0 { conversation?.unreadCount = 0 }
    }

    /// Only events delivered for this thread's own identity are applied (see `MessengerStore.apply`).
    private func apply(_ e: SnagRealtimeEvent, generation g: Int? = nil) {
        if let g, g != generation { return }
        switch e {
        case .messageCreated(let m) where m.conversationId == conversationId:
            if !m.isFromUser { agentTyping = nil }
            merge([m])
            if !m.isFromUser, isVisible { markRead() }
        case .conversationUpdated(let c) where c.id == conversationId:
            conversation = c
        case .conversationRead(let id, let at) where id == conversationId:
            readByAgentAt = at ?? Date()
        case .typing(let id, let typing, let name) where id == conversationId:
            agentTyping = typing ? (name ?? "") : nil
            agentTypingClear?.cancel()
            if typing {
                // The server doesn't guarantee a stop event (e.g. the agent closed the tab).
                agentTypingClear = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    if !Task.isCancelled { self?.agentTyping = nil }
                }
            }
        case .connected:
            // Catch up on anything missed while disconnected.
            if conversationId != nil { Task { await load() } }
        default: break
        }
    }

    private func draftChanged() {
        guard let id = conversationId else { return }
        if draft.isEmpty { stopTyping(); return }
        if !typingSent {
            typingSent = true
            Task { await core.realtime.sendTyping(conversationId: id, typing: true) }
        }
        typingStopTask?.cancel()
        typingStopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { self?.stopTyping() }
        }
    }

    private func stopTyping() {
        typingStopTask?.cancel()
        guard typingSent, let id = conversationId else { return }
        typingSent = false
        Task { await core.realtime.sendTyping(conversationId: id, typing: false) }
    }
}
