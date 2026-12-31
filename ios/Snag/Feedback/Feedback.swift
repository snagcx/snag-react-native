import Foundation
import Combine

// MARK: Models (GET /v1/sdk/feedback and friends; backend docs/FEEDBACK.md)

/// An idea users vote on (`kind == "idea"`) or a known issue users can say they have too (`kind == "issue"`).
struct FeedbackItem: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    var kind: String
    var title: String
    var body: String
    /// Ideas: `pending`, `open`, `planned`, `in_progress`, `shipped`. Issues: `investigating`, `fix_coming`.
    /// Unknown values are kept as is.
    var status: String
    /// A short text from the team, shown beside the status.
    var note: String
    /// Nil when the app hides vote counts.
    var votes: Int?
    var voted: Bool
    var mine: Bool
    var createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, body, status, note, votes, voted, mine
        case createdAt = "created_at"
    }

    init(id: String, kind: String = "idea", title: String, body: String = "", status: String = "open", note: String = "",
         votes: Int? = 0, voted: Bool = false, mine: Bool = false, createdAt: Date? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.body = body; self.status = status; self.note = note
        self.votes = votes; self.voted = voted; self.mine = mine; self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "idea"
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        body = (try? c.decodeIfPresent(String.self, forKey: .body)) ?? ""
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
        note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? ""
        votes = (try? c.decodeIfPresent(Int.self, forKey: .votes)) ?? nil
        voted = (try? c.decodeIfPresent(Bool.self, forKey: .voted)) ?? false
        mine = (try? c.decodeIfPresent(Bool.self, forKey: .mine)) ?? false
        createdAt = ((try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? nil).flatMap(ISO8601.parse)
    }

    /// The user's own idea, waiting for the team to approve it. Only its author sees it.
    var isPending: Bool { status == "pending" }
}

struct FeedbackBoard: Decodable, Equatable, Sendable {
    /// False: every feedback entry point stays hidden.
    let enabled: Bool
    let showVotes: Bool
    /// Most-voted first, as the server sent them.
    let ideas: [FeedbackItem]
    let issues: [FeedbackItem]

    enum CodingKeys: String, CodingKey {
        case enabled, ideas, issues
        case showVotes = "show_votes"
    }

    init(enabled: Bool, showVotes: Bool = true, ideas: [FeedbackItem] = [], issues: [FeedbackItem] = []) {
        self.enabled = enabled; self.showVotes = showVotes; self.ideas = ideas; self.issues = issues
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        showVotes = (try? c.decodeIfPresent(Bool.self, forKey: .showVotes)) ?? true
        // A malformed row is skipped, not fatal.
        ideas = ((try? c.decodeIfPresent([LenientItem].self, forKey: .ideas)) ?? nil)?.compactMap(\.value) ?? []
        issues = ((try? c.decodeIfPresent([LenientItem].self, forKey: .issues)) ?? nil)?.compactMap(\.value) ?? []
    }
}

private struct LenientItem: Decodable {
    let value: FeedbackItem?
    init(from decoder: Decoder) throws { value = try? FeedbackItem(from: decoder) }
}

/// Answer to a vote or an unvote.
struct FeedbackVote: Decodable, Equatable, Sendable {
    let id: String
    let votes: Int?
    let voted: Bool

    enum CodingKeys: String, CodingKey { case id, votes, voted }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        votes = (try? c.decodeIfPresent(Int.self, forKey: .votes)) ?? nil
        voted = try c.decode(Bool.self, forKey: .voted)
    }
}

struct FeedbackProblemResult: Decodable, Equatable, Sendable {
    let conversationId: String
    enum CodingKeys: String, CodingKey { case conversationId = "conversation_id" }
}

/// Sent with a problem report. The server keeps these five keys only.
struct FeedbackContext: Encodable, Equatable, Sendable {
    var appVersion: String
    var os: String
    var device: String
    /// Left out when the SDK doesn't know which screen the user was on.
    var screen: String?
    var locale: String

    enum CodingKeys: String, CodingKey {
        case os, device, screen, locale
        case appVersion = "app_version"
    }

    static func current() -> FeedbackContext {
        let d = DeviceInfo.current(deviceId: nil)
        return FeedbackContext(appVersion: d.appVersion, os: d.osVersion, device: d.model, screen: nil, locale: d.locale)
    }
}

// MARK: API

private struct IdeaBody: Encodable { let title: String; let body: String }
private struct ProblemBody: Encodable {
    let body: String
    let attachment_ids: [String]
    let client_id: String
    let context: FeedbackContext
}

extension EngagementAPI {
    /// `generation` (here and below): the identity the call is made for. After a logout or user switch the request
    /// is not sent, so one user's vote or report never goes out under the next one's session.
    func feedbackBoard(generation: Int? = nil) async throws -> FeedbackBoard {
        try await session.ready()
        return try await api.send("GET", "sdk/feedback", generation: generation)
    }

    func submitIdea(title: String, body: String, generation: Int? = nil) async throws -> FeedbackItem {
        try await session.ready()
        return try await api.send("POST", "sdk/feedback/ideas", body: IdeaBody(title: title, body: body), generation: generation)
    }

    /// Votes (`POST`) or takes the vote back (`DELETE`). Also "I have this too" on a known issue. Idempotent.
    func setFeedbackVote(_ id: String, voted: Bool, generation: Int? = nil) async throws -> FeedbackVote {
        try await session.ready()
        return try await api.send(voted ? "POST" : "DELETE", "sdk/feedback/\(id.pathSegment)/vote", generation: generation)
    }

    /// `clientId` makes a retry return the same conversation instead of opening a second one.
    func reportProblem(body: String, attachmentIds: [String], clientId: String, context: FeedbackContext,
                       generation: Int? = nil) async throws -> FeedbackProblemResult {
        try await session.ready()
        return try await api.send("POST", "sdk/feedback/problems",
                                  body: ProblemBody(body: body, attachment_ids: attachmentIds, client_id: clientId, context: context),
                                  generation: generation)
    }
}

// MARK: Screen state

/// The chips above the ideas list.
enum FeedbackFilter: String, CaseIterable, Identifiable, Sendable {
    case top, new, planned, inProgress, shipped, myVotes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .top: return "Top"
        case .new: return "New"
        case .planned: return "Planned"
        case .inProgress: return "In progress"
        case .shipped: return "Shipped"
        case .myVotes: return "My votes"
        }
    }
}

/// Everything the Feedback screen shows and does. The views only draw it.
@MainActor
final class FeedbackModel: ObservableObject {
    enum Tab: Hashable { case ideas, problems }
    enum LoadState: Equatable { case loading, loaded, failed, off }

    @Published private(set) var state: LoadState = .loading
    @Published private(set) var ideas: [FeedbackItem] = []
    @Published private(set) var issues: [FeedbackItem] = []
    @Published private(set) var showVotes = true
    @Published var tab: Tab = .ideas
    @Published var search = ""
    @Published var filter: FeedbackFilter = .top
    /// Set when a vote didn't reach the server and was put back.
    @Published private(set) var voteError: String?

    // Suggest a feature
    @Published var ideaTitle = ""
    @Published var ideaDetails = ""
    @Published private(set) var sendingIdea = false
    @Published private(set) var ideaError: String?
    /// The confirmation shown after an idea was sent.
    @Published private(set) var ideaSent: String?

    // Report a problem
    @Published var problemText = ""
    @Published var screenshot: DraftAttachment? { didSet { if screenshot != oldValue { uploadedScreenshot = nil } } }
    @Published private(set) var sendingProblem = false
    @Published private(set) var problemError: String?
    @Published private(set) var problemSent: String?

    let context: FeedbackContext

    static let titleLength = 5...140
    static let detailsLimit = 2000
    static let problemLength = 10...4000
    static let voteFailed = "Your vote wasn’t saved. Try again."

    private let core: SnagCore
    /// The identity the board on screen was loaded for; every vote and form goes out under it or not at all.
    private var generation: Int
    /// Votes on their way to the server: item id → the vote being saved.
    private var voting: [String: Bool] = [:]
    /// One id per report, kept across retries so a retry lands in the same conversation.
    private var problemClientId = UUID().uuidString.lowercased()
    /// The screenshot's attachment id once uploaded, so a retry doesn't upload it again.
    private var uploadedScreenshot: String?
    private var cancellables = Set<AnyCancellable>()

    init(core: SnagCore, board: FeedbackBoard? = nil, context: FeedbackContext = .current()) {
        self.core = core
        self.context = context
        generation = core.api.generation
        if let board { apply(board) }
        // Logout or a user switch: the previous user's votes, ideas and drafts go at once.
        NotificationCenter.default.publisher(for: SnagCore.identityRetired, object: core)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.clearForNewUser() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: SnagCore.sessionChanged, object: core)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.load() } }
            .store(in: &cancellables)
    }

    private func clearForNewUser() {
        ideas = []; issues = []
        state = .loading
        voting = [:]
        voteError = nil
        ideaTitle = ""; ideaDetails = ""; ideaError = nil; ideaSent = nil
        problemText = ""; screenshot = nil; problemError = nil; problemSent = nil
        problemClientId = UUID().uuidString.lowercased()
    }

    private func apply(_ board: FeedbackBoard) {
        core.feedbackEnabled.set(board.enabled)
        showVotes = board.showVotes
        ideas = board.ideas
        issues = board.issues
        // A reload while a vote is on its way keeps showing that vote; its answer (or failure) settles the row.
        for (id, voted) in voting {
            update(id) { item in
                guard item.voted != voted else { return }
                item.voted = voted
                if let n = item.votes { item.votes = max(0, n + (voted ? 1 : -1)) }
            }
        }
        state = board.enabled ? .loaded : .off
    }

    func load() async {
        let g = core.api.generation
        do {
            let board = try await core.engagement.feedbackBoard(generation: g)
            guard core.api.generation == g else { return } // a previous user's board
            generation = g
            apply(board)
        } catch {
            Log.warning("Couldn't load feedback:", error: error)
            if state != .loaded { state = .failed }
        }
    }

    // MARK: Lists

    var visibleIdeas: [FeedbackItem] { Self.ideas(ideas, filter: filter, search: search) }

    /// Existing ideas that look like the one being typed ("Already requested? Vote instead").
    var suggestions: [FeedbackItem] { Self.similarIdeas(to: ideaTitle, in: ideas) }

    /// The ideas a chip shows, narrowed by the search text. `ideas` is in the server's order (most-voted first), and
    /// rows that tie keep that order.
    nonisolated static func ideas(_ ideas: [FeedbackItem], filter: FeedbackFilter, search: String = "") -> [FeedbackItem] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows = Array(ideas.enumerated())
        if !q.isEmpty {
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            rows = rows.filter { $0.element.title.range(of: q, options: options) != nil || $0.element.body.range(of: q, options: options) != nil }
        }
        switch filter {
        case .top:
            rows = rows.filter { $0.element.status != "shipped" }
                .sorted { a, b in
                    // The user's own ideas still waiting for review come first, so they can see theirs was received.
                    let (p, q) = (a.element.status == "pending", b.element.status == "pending")
                    if p != q { return p }
                    let (x, y) = (a.element.votes ?? 0, b.element.votes ?? 0)
                    return x != y ? x > y : a.offset < b.offset
                }
        case .new:
            rows = rows.sorted { a, b in
                let (x, y) = (a.element.createdAt ?? .distantPast, b.element.createdAt ?? .distantPast)
                return x != y ? x > y : a.offset < b.offset
            }
        case .planned: rows = rows.filter { $0.element.status == "planned" }
        case .inProgress: rows = rows.filter { $0.element.status == "in_progress" }
        case .shipped: rows = rows.filter { $0.element.status == "shipped" }
        case .myVotes: rows = rows.filter { $0.element.voted }
        }
        return rows.map(\.element)
    }

    /// Words of four letters or more, lowercased.
    nonisolated static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 4 })
    }

    /// Up to `limit` ideas whose title shares a word of 4+ letters with `title`: most shared words first, then the
    /// board's order. Ideas nobody can vote on any more (shipped) or yet (the user's own, waiting for review) are left out.
    nonisolated static func similarIdeas(to title: String, in ideas: [FeedbackItem], limit: Int = 3) -> [FeedbackItem] {
        let typed = words(title)
        guard !typed.isEmpty else { return [] }
        let scored = ideas.enumerated().compactMap { i, idea -> (score: Int, offset: Int, idea: FeedbackItem)? in
            guard idea.status != "shipped", !idea.isPending else { return nil }
            let shared = typed.intersection(words(idea.title)).count
            return shared > 0 ? (shared, i, idea) : nil
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.offset < $1.offset }.prefix(limit).map(\.idea)
    }

    // MARK: Votes

    /// Flips the user's vote on an idea, or "I have this too" on a known issue.
    func toggleVote(_ id: String) async {
        guard let item = item(id) else { return }
        await setVote(id, to: !item.voted)
    }

    /// Shows the new vote at once, then tells the server. If that fails the row goes back to what it was.
    func setVote(_ id: String, to voted: Bool) async {
        guard let before = item(id), before.voted != voted, voting[id] == nil else { return }
        voting[id] = voted
        defer { voting[id] = nil }
        voteError = nil
        update(id) { $0.voted = voted; if let n = $0.votes { $0.votes = max(0, n + (voted ? 1 : -1)) } }
        let g = generation
        do {
            let r = try await core.engagement.setFeedbackVote(id, voted: voted, generation: g)
            guard core.api.generation == g else { return }
            // A count the board hides (nil) stays hidden.
            update(id) { $0.voted = r.voted; if $0.votes != nil { $0.votes = r.votes ?? $0.votes } }
        } catch {
            Log.warning("Couldn't save a feedback vote:", error: error)
            guard core.api.generation == g else { return }
            update(id) { $0.voted = before.voted; $0.votes = before.votes }
            voteError = Self.voteFailed
        }
    }

    func isVoting(_ id: String) -> Bool { voting[id] != nil }

    private func item(_ id: String) -> FeedbackItem? { ideas.first { $0.id == id } ?? issues.first { $0.id == id } }

    private func update(_ id: String, _ change: (inout FeedbackItem) -> Void) {
        if let i = ideas.firstIndex(where: { $0.id == id }) { change(&ideas[i]) }
        if let i = issues.firstIndex(where: { $0.id == id }) { change(&issues[i]) }
    }

    // MARK: Suggest a feature

    private var trimmedTitle: String { ideaTitle.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedDetails: String { ideaDetails.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSendIdea: Bool {
        !sendingIdea && Self.titleLength.contains(trimmedTitle.count) && trimmedDetails.count <= Self.detailsLimit
    }

    func sendIdea() async {
        guard canSendIdea else { return }
        sendingIdea = true
        defer { sendingIdea = false }
        ideaError = nil
        let g = generation
        do {
            let idea = try await core.engagement.submitIdea(title: trimmedTitle, body: trimmedDetails, generation: g)
            guard core.api.generation == g else { return }
            ideas.removeAll { $0.id == idea.id }
            ideas.insert(idea, at: 0)
            ideaTitle = ""; ideaDetails = ""
            ideaSent = idea.isPending ? "Sent. It appears for everyone once it is reviewed." : "Sent."
        } catch {
            Log.warning("Couldn't send an idea:", error: error)
            if case SnagError.api(_, "too_many_pending", _) = error {
                ideaError = "You already have 5 ideas waiting for review. Try again once they are reviewed."
            } else {
                ideaError = "That didn’t work. Try again."
            }
        }
    }

    /// Call when the suggest form closes, so the next one starts clean.
    func resetIdeaForm() { ideaSent = nil; ideaError = nil }

    // MARK: Report a problem

    private var trimmedProblem: String { problemText.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSendProblem: Bool { !sendingProblem && Self.problemLength.contains(trimmedProblem.count) }

    func sendProblem() async {
        guard canSendProblem else { return }
        sendingProblem = true
        defer { sendingProblem = false }
        problemError = nil
        let g = generation
        do {
            var attachmentIds: [String] = []
            if let shot = screenshot {
                if uploadedScreenshot == nil {
                    // The same upload call chat uses.
                    let id = try await core.chat.upload(data: shot.data, filename: shot.filename, mimeType: shot.mimeType,
                                                        generation: g).id
                    guard core.api.generation == g, screenshot == shot else { return }
                    uploadedScreenshot = id
                }
                attachmentIds = uploadedScreenshot.map { [$0] } ?? []
            }
            _ = try await core.engagement.reportProblem(body: trimmedProblem, attachmentIds: attachmentIds,
                                                        clientId: problemClientId, context: context, generation: g)
            guard core.api.generation == g else { return }
            problemText = ""
            screenshot = nil
            problemClientId = UUID().uuidString.lowercased()
            problemSent = "Report sent. We'll reply in Messages."
        } catch {
            Log.warning("Couldn't send a problem report:", error: error)
            problemError = "That didn’t work. Try again."
        }
    }

    func resetProblemForm() { problemSent = nil; problemError = nil }
}
