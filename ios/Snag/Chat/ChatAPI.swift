import Foundation

private struct SendBody: Encodable {
    let body: String
    let attachment_ids: [String]
    let client_id: String
    let subject: String?
}
private struct CSATBody: Encodable { let rating: Int; let comment: String }

/// REST calls for the messenger. All wait for a session first.
struct ChatAPI: Sendable {
    let api: APIClient
    let session: SessionManager

    func conversations() async throws -> [SnagConversation] {
        try await session.ready()
        let p: ConversationPage = try await api.send("GET", "sdk/conversations")
        return p.data
    }

    func conversation(_ id: String) async throws -> SnagConversation {
        try await session.ready()
        return try await api.send("GET", "sdk/conversations/\(id.pathSegment)")
    }

    func messages(_ conversationId: String, before: String? = nil, limit: Int = 50) async throws -> MessagePage {
        try await session.ready()
        var path = "sdk/conversations/\(conversationId.pathSegment)/messages?limit=\(limit)"
        if let before { path += "&before=\(before.queryValue)" }
        return try await api.send("GET", path)
    }

    func start(body: String, attachmentIds: [String], clientId: String, subject: String? = nil) async throws -> CreatedConversation {
        try await session.ready()
        return try await api.send("POST", "sdk/conversations",
                                  body: SendBody(body: body, attachment_ids: attachmentIds, client_id: clientId, subject: subject))
    }

    func send(_ conversationId: String, body: String, attachmentIds: [String], clientId: String) async throws -> SnagMessage {
        try await session.ready()
        return try await api.send("POST", "sdk/conversations/\(conversationId.pathSegment)/messages",
                                  body: SendBody(body: body, attachment_ids: attachmentIds, client_id: clientId, subject: nil))
    }

    func markRead(_ conversationId: String) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/conversations/\(conversationId.pathSegment)/read")
    }

    func rate(_ conversationId: String, rating: Int, comment: String) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/conversations/\(conversationId.pathSegment)/csat", body: CSATBody(rating: rating, comment: comment))
    }

    func upload(data: Data, filename: String, mimeType: String) async throws -> SnagAttachment {
        try await session.ready()
        return try await api.upload("sdk/attachments", data: data, filename: filename, mimeType: mimeType)
    }
}
