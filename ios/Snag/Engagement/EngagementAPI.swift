import Foundation

private struct InAppEventBody: Encodable { let type: String; let button_index: Int? }
private struct CancelReasonBody: Encodable { let reason: String; let comment: String }
private struct OutcomeBody: Encodable { let outcome: String }
private struct SignatureBody: Encodable { let application_username: String }
private struct FeedbackBody: Encodable { let helpful: Bool }

/// Signed promotional offer from the backend (POST /sdk/offers/{id}/signature).
public struct SnagOfferSignature: Decodable, Equatable, Sendable {
    public let keyId: String
    public let nonce: UUID
    public let timestamp: Int
    /// Base64 DER ECDSA signature.
    public let signature: String
    public let offerId: String
    public let productId: String
    enum CodingKeys: String, CodingKey {
        case nonce, timestamp, signature
        case keyId = "key_id", offerId = "offer_id", productId = "product_id"
    }
}

struct EngagementAPI: Sendable {
    let api: APIClient
    let session: SessionManager

    func pendingInApp() async throws -> [SnagInAppMessage] {
        try await session.ready()
        let r: [String: JSONValue] = try await api.send("GET", "sdk/inapp")
        guard case .array(let rows)? = r["data"] else { return [] }
        return rows.compactMap { if case .object(let o) = $0 { return SnagInAppMessage(o) }; return nil }
    }

    func report(_ messageId: String, _ type: String, buttonIndex: Int? = nil) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/inapp/\(messageId.pathSegment)/events", body: InAppEventBody(type: type, button_index: buttonIndex))
    }

    func offer(_ id: String) async throws -> SnagOffer {
        try await session.ready()
        let c: [String: JSONValue] = try await api.send("GET", "sdk/offers/\(id.pathSegment)")
        return SnagOffer(c)
    }

    func signature(offerId: String, appAccountToken: UUID?) async throws -> SnagOfferSignature {
        try await session.ready()
        return try await api.send("POST", "sdk/offers/\(offerId.pathSegment)/signature",
                                  body: SignatureBody(application_username: appAccountToken?.uuidString.lowercased() ?? ""))
    }

    func redeemed(offerId: String) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/offers/\(offerId.pathSegment)/redeemed")
    }

    func cancelFlow() async throws -> SnagCancelFlow {
        try await session.ready()
        let c: [String: JSONValue] = try await api.send("GET", "sdk/cancel-flow")
        let reasons: [SnagCancelFlow.Reason] = {
            guard case .array(let a)? = c["reasons"] else { return [] }
            return a.compactMap { r in
                guard let k = r["key"]?.stringValue, let l = r["label"]?.stringValue else { return nil }
                return .init(key: k, label: l)
            }
        }()
        return SnagCancelFlow(enabled: c["enabled"]?.boolValue ?? true, title: c["title"]?.stringValue ?? "Before you go",
                              subtitle: c["subtitle"]?.stringValue ?? "", reasons: reasons)
    }

    func submitCancelReason(_ key: String, comment: String) async throws -> (responseId: Int?, response: SnagCancelResponse) {
        try await session.ready()
        let r: [String: JSONValue] = try await api.send("POST", "sdk/cancel-flow/responses", body: CancelReasonBody(reason: key, comment: comment))
        let resp = r["response"]
        let response: SnagCancelResponse
        switch resp?["kind"]?.stringValue {
        case "offer":
            if case .object(let o)? = resp?["offer"] { response = .offer(SnagOffer(o)) } else { response = .none }
        case "pause": response = .pause
        case "chat": response = .chat(conversationId: resp?["conversation_id"]?.stringValue)
        case "article": response = .article(id: resp?["article"]?.stringValue ?? resp?["article_id"]?.stringValue)
        default: response = .none
        }
        return (r["response_id"]?.intValue, response)
    }

    func cancelOutcome(responseId: Int, accepted: Bool) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/cancel-flow/responses/\(responseId)/outcome", body: OutcomeBody(outcome: accepted ? "accepted" : "declined"))
    }

    func helpHome() async throws -> HelpHome {
        try await session.ready()
        return try await api.send("GET", "sdk/help")
    }

    func searchArticles(_ q: String) async throws -> [SnagArticleSummary] {
        try await session.ready()
        let r: ArticleList = try await api.send("GET", "sdk/help/articles?q=\(q.queryValue)")
        return r.data
    }

    func articles(inCollection id: String) async throws -> [SnagArticleSummary] {
        try await session.ready()
        let r: ArticleList = try await api.send("GET", "sdk/help/articles?collection_id=\(id.queryValue)")
        return r.data
    }

    func article(_ id: String) async throws -> SnagArticle {
        try await session.ready()
        return try await api.send("GET", "sdk/help/articles/\(id.pathSegment)")
    }

    func articleFeedback(_ id: String, helpful: Bool) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/help/articles/\(id.pathSegment)/feedback", body: FeedbackBody(helpful: helpful))
    }
}
