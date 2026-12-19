import Foundation

/// A retention offer configured in the dashboard (Offers & retention).
public struct SnagOffer: Equatable, Sendable {
    public let id: String
    public let key: String
    public let title: String
    public let body: String
    public let cta: String
    /// Display price, e.g. "$34.99/yr".
    public let price: String
    /// Struck-through price, e.g. "$69.99".
    public let was: String
    public let productId: String
    /// App Store Connect promotional offer id; empty for plain products.
    public let iosOfferId: String
    public let offerType: String

    init(_ c: [String: JSONValue]) {
        id = c["offer_id"]?.stringValue ?? c["id"]?.stringValue ?? ""
        key = c["key"]?.stringValue ?? ""
        title = c["title"]?.stringValue ?? ""
        body = c["body"]?.stringValue ?? ""
        cta = c["cta"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "Redeem offer"
        price = c["price"]?.stringValue ?? ""
        was = c["was"]?.stringValue ?? ""
        productId = c["product_id"]?.stringValue ?? ""
        iosOfferId = c["ios_offer_id"]?.stringValue ?? ""
        offerType = c["offer_type"]?.stringValue ?? "promotional"
    }
}

/// An in-app message sent by a workflow or broadcast.
public struct SnagInAppMessage: Identifiable, Equatable, Sendable {
    public enum Format: String, Sendable { case modal, banner, card, fullscreen, offer, reviewPrompt = "review_prompt", survey, image }

    public struct Button: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case deepLink(URL?)
            /// Open your paywall (handled by `Snag.onPaywallRequested`), with the placement configured in Snag.
            case paywall(String?)
            case openChat
            case dismiss
        }
        public let label: String
        public let action: Action
    }

    public struct Survey: Equatable, Sendable {
        public enum Kind: String, Sendable { case nps, rating, choice }
        public let kind: Kind
        public let question: String
        public let options: [String]
        public let lowLabel: String
        public let highLabel: String
    }

    public let id: String
    public let format: Format
    public let title: String
    public let body: String
    public let imageURL: URL?
    /// Pixel size of the image when the dashboard knows it, so space is reserved before it loads.
    public let imageSize: CGSize?
    public let buttons: [Button]
    public let offer: SnagOffer?
    public let survey: Survey?
    public let source: String
    public let expiresAt: Date?
    /// The raw content, for custom rendering.
    public let content: [String: JSONValue]

    init?(_ o: [String: JSONValue]) {
        guard let id = o["id"]?.stringValue else { return nil }
        self.id = id
        format = Format(rawValue: o["format"]?.stringValue ?? "") ?? .modal
        let c: [String: JSONValue] = { if case .object(let x)? = o["content"] { return x }; return [:] }()
        content = c
        title = c["title"]?.stringValue ?? ""
        body = c["body"]?.stringValue ?? ""
        imageURL = (c["image_url"]?.stringValue ?? c["image"]?.stringValue).flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil }
        if let w = c["image_width"]?.intValue, let h = c["image_height"]?.intValue, w > 0, h > 0 {
            imageSize = CGSize(width: w, height: h)
        } else {
            imageSize = nil
        }
        source = o["source"]?.stringValue ?? ""
        expiresAt = o["expires_at"]?.stringValue.flatMap(ISO8601.parse)
        var buttons: [Button] = []
        if case .array(let raw)? = c["buttons"] {
            for b in raw {
                let label = b["label"]?.stringValue ?? ""
                let link = b["link"]?.stringValue ?? ""
                let action: Button.Action
                switch (b["action"]?.stringValue ?? "").lowercased() {
                case "deep link", "deep_link", "link", "url": action = .deepLink(URL(string: link))
                case "open paywall", "paywall": action = .paywall(b["paywall"]?.stringValue ?? (link.isEmpty ? nil : link))
                case "open chat", "chat": action = .openChat
                default: action = link.isEmpty ? .dismiss : .deepLink(URL(string: link))
                }
                if !label.isEmpty || action != .dismiss { buttons.append(Button(label: label, action: action)) }
            }
        }
        self.buttons = buttons
        offer = (format == .offer || c["offer_id"] != nil) ? SnagOffer(c) : nil
        if format == .survey {
            let kind = Survey.Kind(rawValue: c["question_type"]?.stringValue ?? "") ?? (c["options"] != nil ? .choice : .nps)
            let options: [String] = { if case .array(let a)? = c["options"] { return a.compactMap(\.stringValue) }; return [] }()
            survey = Survey(kind: kind, question: c["question"]?.stringValue ?? c["title"]?.stringValue ?? "",
                            options: options, lowLabel: c["low_label"]?.stringValue ?? "Not likely",
                            highLabel: c["high_label"]?.stringValue ?? "Very likely")
        } else {
            survey = nil
        }
    }
}

public struct SnagHelpCollection: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let icon: String?
    public let articleCount: Int
    enum CodingKeys: String, CodingKey { case id, name, icon, articleCount = "article_count" }
}

public struct SnagArticleSummary: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let collectionId: String?
    public let title: String
    public let excerpt: String
    enum CodingKeys: String, CodingKey { case id, title, excerpt, collectionId = "collection_id" }
}

public struct SnagArticle: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let collectionId: String?
    public let title: String
    /// Markdown.
    public let body: String
    public let updatedAt: Date?
    enum CodingKeys: String, CodingKey { case id, title, body, collectionId = "collection_id", updatedAt = "updated_at" }
}

struct HelpHome: Decodable { let collections: [SnagHelpCollection]; let popular: [SnagArticleSummary] }
struct ArticleList: Decodable { let data: [SnagArticleSummary] }

/// Cancel-intent survey configured in the dashboard.
public struct SnagCancelFlow: Equatable, Sendable {
    public struct Reason: Equatable, Sendable, Identifiable { public let key: String; public let label: String; public var id: String { key } }
    public let enabled: Bool
    public let title: String
    public let subtitle: String
    public let reasons: [Reason]
}

/// What the cancel flow should show after the user picks a reason.
public enum SnagCancelResponse: Equatable, Sendable {
    case offer(SnagOffer)
    case pause
    case chat(conversationId: String?)
    case article(id: String?)
    case none
}

/// How a cancel flow ended.
public enum SnagCancelFlowResult: Equatable, Sendable {
    /// The user redeemed the retention offer.
    case saved
    /// The user chose to pause (call your own pause handling).
    case paused
    /// The user went to talk to the team.
    case chatting
    /// The user still wants to cancel; Snag opened the App Store subscription settings.
    case proceededToCancel
    /// The user closed the flow without choosing.
    case dismissed
}

// MARK: - Image format rules (docs/inapp-image.md §3)

extension SnagInAppMessage {
    /// The button an image tap runs: the first one that isn't Dismiss. nil = tapping the image does nothing.
    var imageTapButtonIndex: Int? { buttons.firstIndex { $0.action != .dismiss } }
    /// The button drawn in the primary colour: the last one that isn't Dismiss.
    var imagePrimaryButtonIndex: Int? { buttons.lastIndex { $0.action != .dismiss } }
    /// The close X is shown only when no button already closes the popup.
    var imageShowsCloseButton: Bool { !buttons.contains { $0.action == .dismiss } }
}
