import Foundation

public struct SnagConversation: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case open, snoozed, closed }
    public let id: String
    public var subject: String
    public var status: Status
    public var lastMessageAt: Date?
    public var lastMessagePreview: String
    public var lastMessageAuthor: String
    public var unreadCount: Int
    public var csatRating: Int?
    public let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, subject, status
        case lastMessageAt = "last_message_at", lastMessagePreview = "last_message_preview"
        case lastMessageAuthor = "last_message_author", unreadCount = "unread_count", csatRating = "csat_rating"
        case createdAt = "created_at"
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
        status = (try? c.decode(Status.self, forKey: .status)) ?? .open
        lastMessageAt = try c.decodeIfPresent(Date.self, forKey: .lastMessageAt)
        lastMessagePreview = try c.decodeIfPresent(String.self, forKey: .lastMessagePreview) ?? ""
        lastMessageAuthor = try c.decodeIfPresent(String.self, forKey: .lastMessageAuthor) ?? ""
        unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
        csatRating = try c.decodeIfPresent(Int.self, forKey: .csatRating)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

public struct SnagAttachment: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let filename: String
    public let contentType: String
    public let size: Int
    public let width: Int?
    public let height: Int?
    /// Signed, expiring download URL. Nil when the server sent anything but a web (http or https) address.
    public let url: URL?

    public var isImage: Bool { contentType.hasPrefix("image/") }

    enum CodingKeys: String, CodingKey {
        case id, filename, size, width, height, url
        case contentType = "content_type"
    }
}

extension SnagAttachment {
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        filename = try c.decode(String.self, forKey: .filename)
        contentType = try c.decode(String.self, forKey: .contentType)
        size = try c.decode(Int.self, forKey: .size)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        // The UI loads and opens this address: a web address only, never another app's scheme.
        url = WebLink.url((try? c.decodeIfPresent(String.self, forKey: .url)) ?? nil)
    }
}

/// Addresses that arrive in server content (attachments, avatars, links in message text) are fetched and opened by
/// the SDK's UI, so only web addresses are let through: `tel:`, `itms-services:` or an app's own scheme never are.
enum WebLink {
    static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return url.host?.isEmpty == false
    }

    static func url(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string), isAllowed(url) else { return nil }
        return url
    }

    /// A message body as the UI shows it: inline Markdown, where a link stays tappable only if it is a web address
    /// and its text doesn't name a different site than the one it opens.
    static func markdown(_ body: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard var text = try? AttributedString(markdown: body, options: options) else { return AttributedString(body) }
        let unsafe = text.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let link = run.link else { return nil }
            return isAllowed(link) && !disguises(String(text[run.range].characters), link) ? nil : run.range
        }
        for range in unsafe { text[range].link = nil }
        return text
    }

    /// The link's text is itself a web address, for another host than the link opens.
    private static func disguises(_ label: String, _ link: URL) -> Bool {
        let shown = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let address = shown.hasPrefix("http://") || shown.hasPrefix("https://") ? shown
            : (shown.hasPrefix("www.") ? "https://" + shown : nil)
        guard let address else { return false }
        guard let host = URL(string: address)?.host else { return true }
        func bare(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        return bare(host) != bare(link.host?.lowercased() ?? "")
    }
}

public struct SnagMessage: Codable, Identifiable, Equatable, Sendable {
    public struct Author: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case user, agent, ai, bot, system }
        public let type: Kind
        public let id: String?
        public let name: String
        public let avatarUrl: String?
        enum CodingKeys: String, CodingKey { case type, id, name, avatarUrl = "avatar_url" }

        public init(type: Kind, id: String?, name: String, avatarUrl: String?) {
            self.type = type; self.id = id; self.name = name; self.avatarUrl = avatarUrl
        }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            type = Kind(rawValue: (try? c.decode(String.self, forKey: .type)) ?? "") ?? .system
            id = try c.decodeIfPresent(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            // Shown as soon as the message is: a web address or nothing.
            avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl).flatMap { WebLink.url($0) == nil ? nil : $0 }
        }
    }

    /// `text`, `event` (system line), `csat_request`, `card`; unknown kinds render as text.
    public enum Kind: String, Codable, Sendable { case text, event, csatRequest = "csat_request", card, offer, note, unknown }

    public let id: String
    public let conversationId: String
    public let author: Author
    public let kind: Kind
    public let body: String
    public let payload: [String: JSONValue]
    public let attachments: [SnagAttachment]
    public let clientId: String
    public var readByAgentAt: Date?
    public let createdAt: Date

    /// Help-center articles the AI agent cited for this answer.
    public var sources: [(id: String, title: String)] {
        guard case .array(let items)? = payload["sources"] else { return [] }
        return items.compactMap { s in
            // Only help-center articles; anything else isn't meant for the end user.
            guard s["type"]?.stringValue ?? "article" == "article",
                  let id = s["id"]?.stringValue, let title = s["title"]?.stringValue else { return nil }
            return (id, title)
        }
    }
    public var isFromUser: Bool { author.type == .user }

    enum CodingKeys: String, CodingKey {
        case id, author, kind, body, payload, attachments
        case conversationId = "conversation_id", clientId = "client_id", readByAgentAt = "read_by_agent_at"
        case createdAt = "created_at"
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        conversationId = try c.decodeIfPresent(String.self, forKey: .conversationId) ?? ""
        author = try c.decode(Author.self, forKey: .author)
        kind = Kind(rawValue: (try? c.decode(String.self, forKey: .kind)) ?? "") ?? .unknown
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        payload = try c.decodeIfPresent([String: JSONValue].self, forKey: .payload) ?? [:]
        attachments = try c.decodeIfPresent([SnagAttachment].self, forKey: .attachments) ?? []
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId) ?? ""
        readByAgentAt = try c.decodeIfPresent(Date.self, forKey: .readByAgentAt)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    public static func == (a: SnagMessage, b: SnagMessage) -> Bool {
        a.id == b.id && a.body == b.body && a.readByAgentAt == b.readByAgentAt && a.attachments == b.attachments
    }
}

struct MessagePage: Decodable { let data: [SnagMessage]; let hasMore: Bool
    enum CodingKeys: String, CodingKey { case data, hasMore = "has_more" } }
struct ConversationPage: Decodable { let data: [SnagConversation]; let nextCursor: String?
    enum CodingKeys: String, CodingKey { case data, nextCursor = "next_cursor" } }

/// A conversation created together with its first message.
struct CreatedConversation: Decodable {
    let conversation: SnagConversation
    let message: SnagMessage
    init(from d: Decoder) throws {
        conversation = try SnagConversation(from: d)
        message = try d.container(keyedBy: K.self).decode(SnagMessage.self, forKey: .message)
    }
    enum K: String, CodingKey { case message }
}
