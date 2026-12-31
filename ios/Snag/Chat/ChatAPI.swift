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

    /// `generation` (here and in `send` and `upload`): the identity the message was written under. After a logout
    /// or user switch the request is not sent, so one user's words never post under the next one's session.
    func start(body: String, attachmentIds: [String], clientId: String, subject: String? = nil,
               generation: Int? = nil) async throws -> CreatedConversation {
        try await session.ready()
        return try await api.send("POST", "sdk/conversations",
                                  body: SendBody(body: body, attachment_ids: attachmentIds, client_id: clientId, subject: subject),
                                  generation: generation)
    }

    func send(_ conversationId: String, body: String, attachmentIds: [String], clientId: String,
              generation: Int? = nil) async throws -> SnagMessage {
        try await session.ready()
        return try await api.send("POST", "sdk/conversations/\(conversationId.pathSegment)/messages",
                                  body: SendBody(body: body, attachment_ids: attachmentIds, client_id: clientId, subject: nil),
                                  generation: generation)
    }

    func markRead(_ conversationId: String) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/conversations/\(conversationId.pathSegment)/read")
    }

    func rate(_ conversationId: String, rating: Int, comment: String) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/conversations/\(conversationId.pathSegment)/csat", body: CSATBody(rating: rating, comment: comment))
    }

    func upload(data: Data, filename: String, mimeType: String, generation: Int? = nil) async throws -> SnagAttachment {
        try await session.ready()
        return try await api.upload("sdk/attachments", data: data, filename: filename, mimeType: mimeType,
                                    generation: generation)
    }
}
