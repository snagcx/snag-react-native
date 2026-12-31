import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: Models (GET /v1/sdk/referrals, POST /v1/sdk/referrals/claim)

/// One side of the referral program's reward, e.g. `kind: "offer_code", label: "1 month free"`.
public struct SnagReferralRewardSummary: Decodable, Equatable, Sendable {
    /// `none`, `offer_code`, `offer` or `custom` (unknown values are kept as is).
    public let kind: String
    /// What the reward is, e.g. "1 month free". Empty when `kind` is `none`.
    public let label: String

    enum CodingKeys: String, CodingKey { case kind, label }

    init(kind: String, label: String) { self.kind = kind; self.label = label }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "none"
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
    }

    static let none = SnagReferralRewardSummary(kind: "none", label: "")
}

/// A reward the user earned: for joining with an invite (`role == "invitee"`) or for inviting a friend
/// (`role == "referrer"`). Pass it to ``SnagReferrals/redeem(_:from:)`` to hand it over.
public struct SnagReferralReward: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    /// `invitee` or `referrer`.
    public let role: String
    /// `offer_code`, `offer` or `custom`.
    public let kind: String
    /// What the reward is, e.g. "1 month free".
    public let label: String
    /// `waiting_for_code`, `ready`, `delivered` or `redeemed`.
    public let status: String
    /// The App Store offer code (`offer_code`).
    public let code: String?
    /// Opens the App Store's redeem page with `code` filled in (`offer_code`).
    public let redeemURL: URL?
    /// The Snag offer to redeem (`offer`).
    public let offerId: String?
    /// The value you set in the dashboard, passed as is (`custom`).
    public let value: String?
    public let createdAt: Date

    /// Ready or shown, but not redeemed yet.
    public var isRedeemable: Bool { status == "ready" || status == "delivered" }

    enum CodingKeys: String, CodingKey {
        case id, role, kind, label, status, payload
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = (try? c.decodeIfPresent(String.self, forKey: .role)) ?? ""
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
        let payload = (try? c.decodeIfPresent(JSONValue.self, forKey: .payload)) ?? .null
        func text(_ key: String) -> String? { payload[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        code = text("code")
        redeemURL = text("redeem_url").flatMap(URL.init(string:))
        offerId = text("offer_id")
        value = text("value")
        createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)).flatMap(ISO8601.parse) ?? Date(timeIntervalSince1970: 0)
    }
}

/// The user's referral link, counts and rewards.
public struct SnagReferralInfo: Decodable, Equatable, Sendable {
    /// False when the app has no referral program or it's switched off; `code` and `url` are nil then.
    public let enabled: Bool
    public let code: String?
    /// `https://snag.cx/r/{code}`.
    public let url: URL?
    /// The message to share, with the link already in it. Empty when the program is off.
    public let shareText: String
    /// What a friend gets for joining with this user's code.
    public let inviteeReward: SnagReferralRewardSummary
    /// What this user gets for each friend who qualifies.
    public let referrerReward: SnagReferralRewardSummary
    /// Friends who claimed this user's code.
    public let invited: Int
    /// Friends who qualified (e.g. started paying).
    public let qualified: Int
    /// The code this user joined with, if any.
    public let referredBy: String?
    public let rewards: [SnagReferralReward]

    enum CodingKeys: String, CodingKey {
        case enabled, code, url, invited, qualified, rewards
        case shareText = "share_text", inviteeReward = "invitee_reward", referrerReward = "referrer_reward"
        case referredBy = "referred_by"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        code = nonEmpty(try? c.decodeIfPresent(String.self, forKey: .code))
        url = nonEmpty(try? c.decodeIfPresent(String.self, forKey: .url)).flatMap(URL.init(string:))
        shareText = (try? c.decodeIfPresent(String.self, forKey: .shareText)) ?? ""
        inviteeReward = (try? c.decodeIfPresent(SnagReferralRewardSummary.self, forKey: .inviteeReward)) ?? .none
        referrerReward = (try? c.decodeIfPresent(SnagReferralRewardSummary.self, forKey: .referrerReward)) ?? .none
        invited = (try? c.decodeIfPresent(Int.self, forKey: .invited)) ?? 0
        qualified = (try? c.decodeIfPresent(Int.self, forKey: .qualified)) ?? 0
        referredBy = nonEmpty(try? c.decodeIfPresent(String.self, forKey: .referredBy))
        // Skip rewards that don't decode rather than failing the whole response.
        rewards = ((try? c.decodeIfPresent([Lenient<SnagReferralReward>].self, forKey: .rewards)) ?? []).compactMap(\.value)
    }

    /// What `share(from:)` shares: the share text, or the link when there's no text.
    var shareMessage: String? {
        if !shareText.isEmpty { return shareText }
        return url?.absoluteString
    }
}

/// The result of claiming an invite code.
public struct SnagReferralClaimResult: Decodable, Equatable, Sendable {
    /// `claimed`, `qualified` or `rejected`.
    public let status: String
    /// Why the claim was rejected: `program_off`, `unknown_code`, `self`, `already_referred` or `not_new`.
    /// nil unless `status` is `rejected`.
    public let rejectReason: String?
    /// The invitee's reward, if the program has one. Nothing is shown automatically: pass it to
    /// ``SnagReferrals/redeem(_:from:)``.
    public let reward: SnagReferralReward?

    enum CodingKeys: String, CodingKey { case status, reward, rejectReason = "reject_reason" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
        rejectReason = nonEmpty(try? c.decodeIfPresent(String.self, forKey: .rejectReason))
        reward = try? c.decodeIfPresent(SnagReferralReward.self, forKey: .reward)
    }
}

/// Where an invite code came from.
public enum SnagReferralClaimSource: String, Sendable {
    /// The user typed it.
    case manual
    /// The app opened a link carrying it.
    case link
    /// The Play Install Referrer (Android only; listed for parity).
    case installReferrer = "install_referrer"
}

private func nonEmpty(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }

private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

// MARK: Namespace

extension Snag {
    /// Referrals: the user's invite link, invite codes and rewards (dashboard: Acquire → Referrals).
    public static let referrals = SnagReferrals()
}

/// Reached through `Snag.referrals`.
///
/// ```swift
/// let info = try await Snag.referrals.info()
/// Snag.referrals.presentSheet()                  // link, Share/Copy, rewards, "Have an invite code?"
/// .onOpenURL { Snag.referrals.handle(url: $0) }  // https://snag.cx/r/CODE, ?snag_ref=CODE, snag://referrals
/// ```
public final class SnagReferrals: @unchecked Sendable {
    private let customRewardBox = Locked<(@MainActor @Sendable (SnagReferralReward) -> Bool)?>(nil)
    private let customRewardAsyncBox = Locked<(@MainActor @Sendable (SnagReferralReward) async -> Bool)?>(nil)

    init() {}

    /// Grants `custom` rewards (the value you set in the dashboard is in `reward.value`). Return true when granted;
    /// Snag then reports the reward as redeemed.
    ///
    /// Snag reserves the reward on its servers before calling this, so it runs once per reward however often Redeem
    /// is tapped and on however many devices. If your app is killed mid-grant the reward can be tried again a couple
    /// of minutes later, so key what you grant on `reward.id`.
    public var onCustomReward: (@MainActor @Sendable (SnagReferralReward) -> Bool)? {
        get { customRewardBox.get() }
        set { customRewardBox.set(newValue) }
    }

    /// ``onCustomReward`` for a grant that has to wait on something (your server, usually). Used instead of
    /// ``onCustomReward`` when both are set.
    public var onCustomRewardAsync: (@MainActor @Sendable (SnagReferralReward) async -> Bool)? {
        get { customRewardAsyncBox.get() }
        set { customRewardAsyncBox.set(newValue) }
    }

    /// The user's link, counts and rewards. Snag creates the user's code the first time this is called while the
    /// program is on.
    public func info() async throws -> SnagReferralInfo {
        guard let c = Snag.current else { throw SnagError.notConfigured }
        return try await c.engagement.referralInfo()
    }

    /// Claims an invite code for the current user. The code is trimmed and uppercased. A claimed result with a reward
    /// presents nothing by itself: call ``redeem(_:from:)``.
    public func claim(code: String, source: SnagReferralClaimSource = .manual) async throws -> SnagReferralClaimResult {
        guard let c = Snag.current else { throw SnagError.notConfigured }
        let normalized = Self.normalize(code)
        guard !normalized.isEmpty else {
            throw SnagError.api(status: 400, code: "invalid_code", message: "Enter an invite code")
        }
        let result = try await c.engagement.claimReferral(code: normalized, source: source)
        if result.status == "rejected" {
            Log.info("Invite code \(normalized) was rejected: \(result.rejectReason ?? "unknown")")
        }
        return result
    }

    /// Handles a referral link from your URL or universal-link handler. Returns true when `url` is a Snag referral
    /// link, and then:
    /// - `https://snag.cx/r/{code}`, any URL with a `snag_ref={code}` query item, or `snag://referrals?code={code}`
    ///   claims the code (source `link`) in the background; failures are logged, not thrown;
    /// - `snag://referrals` presents the referral sheet.
    @MainActor
    @discardableResult
    public func handle(url: URL) -> Bool {
        guard let action = Self.action(for: url) else { return false }
        switch action {
        case .claim(let code):
            Task {
                do {
                    let r = try await claim(code: code, source: .link)
                    Log.info("Invite link claimed: \(r.status)")
                } catch {
                    Log.warning("Couldn't claim invite code \(code): \(error.localizedDescription)")
                }
            }
        case .presentSheet:
            #if canImport(UIKit)
            presentSheet()
            #else
            Log.info("The referral sheet is only available on iOS")
            #endif
        }
        return true
    }

    /// Reports that the user saw `reward` (the referral sheet does this when it shows one).
    public func markShown(_ reward: SnagReferralReward) {
        guard reward.status == "ready", let c = Snag.current else { return }
        let api = c.engagement
        Task {
            do { try await api.markReward(reward.id, "delivered") }
            catch { Log.info("Couldn't report reward \(reward.id) as shown: \(error.localizedDescription)") }
        }
    }

    /// `redeem(_:from:)` without UIKit (so it's testable on macOS). Same offer path as `Snag.redeemOffer`.
    @MainActor
    func perform(_ reward: SnagReferralReward) async throws -> Bool {
        guard let c = Snag.current else { throw SnagError.notConfigured }
        guard reward.isRedeemable else {
            Log.info("Reward \(reward.id) is \(reward.status); nothing to redeem")
            return false
        }
        let granted: Bool
        switch reward.kind {
        case "offer_code":
            guard let url = reward.redeemURL else {
                Log.warning("Reward \(reward.id) has no redeem link yet")
                return false
            }
            Platform.open(url)
            granted = true
        case "offer":
            guard let id = reward.offerId else {
                Log.warning("Reward \(reward.id) has no offer id")
                return false
            }
            let offer = try await c.engagement.offer(id)
            granted = try await c.redeem(offer, appAccountToken: nil)
        case "custom":
            let waiting = onCustomRewardAsync
            let immediate = onCustomReward
            guard waiting != nil || immediate != nil else {
                Log.warning("A custom referral reward arrived, but Snag.referrals.onCustomReward isn't set")
                return false
            }
            // Reserved on the server first: a second tap, call or device gets "not yours" and grants nothing.
            let claim = try await c.engagement.claimReward(reward.id)
            guard claim.claimed else {
                Log.info("Reward \(reward.id) is \(claim.status == "redeemed" ? "already redeemed" : "being granted elsewhere"); nothing to redeem")
                return false
            }
            if let waiting { granted = await waiting(reward) } else { granted = immediate?(reward) ?? false }
            if !granted {
                let api = c.engagement
                Task {
                    do { try await api.releaseReward(reward.id) }
                    catch { Log.warning("Couldn't release reward \(reward.id): \(error.localizedDescription)") }
                }
            }
        default:
            Log.warning("Unknown referral reward kind '\(reward.kind)'; update the Snag SDK")
            return false
        }
        if granted {
            let api = c.engagement
            Task {
                do { try await api.markReward(reward.id, "redeemed") }
                catch { Log.warning("Couldn't report reward \(reward.id) as redeemed: \(error.localizedDescription)") }
            }
        }
        return granted
    }

    // MARK: Parsing

    enum Action: Equatable { case claim(String), presentSheet }

    static let linkHosts: Set<String> = ["snag.cx", "www.snag.cx"]

    /// What `handle(url:)` does with `url`, or nil when it isn't a Snag referral link.
    static func action(for url: URL) -> Action? {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = parts?.queryItems ?? []
        func item(_ name: String) -> String? {
            items.first { $0.name == name }?.value.map(normalize).flatMap { $0.isEmpty ? nil : $0 }
        }
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let path = url.path.split(separator: "/").map(String.init)
        if scheme == "snag" {
            // snag://referrals and snag:referrals / snag:///referrals.
            let target = host.isEmpty ? path.first?.lowercased() : host
            guard target == "referrals" else { return nil }
            if let code = item("code") ?? item("snag_ref") { return .claim(code) }
            return .presentSheet
        }
        if scheme == "https" || scheme == "http", linkHosts.contains(host), path.count == 2, path[0] == "r" {
            let code = normalize(path[1])
            if !code.isEmpty { return .claim(code) }
        }
        if let code = item("snag_ref") { return .claim(code) }
        return nil
    }

    /// Codes are uppercase letters and digits (like the server: spaces and dashes are dropped, 16 characters max).
    static func normalize(_ code: String) -> String {
        String(code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .unicodeScalars.filter { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
            .map(Character.init).prefix(16))
    }

    /// A short, plain explanation of a rejected claim.
    static func message(forRejectReason reason: String?) -> String {
        switch reason {
        case "program_off": return "Invites aren’t available right now."
        case "unknown_code": return "We couldn’t find that code. Check it and try again."
        case "self": return "You can’t use your own code."
        case "already_referred": return "You’ve already used an invite code."
        case "not_new": return "Invite codes are for new accounts."
        default: return "That code didn’t work."
        }
    }
}

#if canImport(UIKit)
extension SnagReferrals {
    /// Hands a reward over and reports it as redeemed:
    /// - `offer_code`: opens `redeemURL` (the App Store fills in the code);
    /// - `offer`: runs the offer purchase (as ``Snag/redeemOffer(_:appAccountToken:completion:)``), reported on success;
    /// - `custom`: calls ``onCustomReward``, reported if it returns true;
    /// - `waiting_for_code` (or already redeemed): does nothing.
    ///
    /// Returns true when the reward was handed over. Throws when the offer purchase fails.
    @MainActor
    @discardableResult
    public func redeem(_ reward: SnagReferralReward, from presenter: UIViewController? = nil) async throws -> Bool {
        try await perform(reward)
    }

    /// Fetches the user's link and opens the share sheet with the share text (or the link). Does nothing, with a log
    /// line, when the program is off.
    @MainActor
    public func share(from presenter: UIViewController? = nil) {
        Task { @MainActor in
            do {
                let info = try await info()
                guard info.enabled, let message = info.shareMessage else {
                    Log.warning("Referrals are off for this app, so there's nothing to share")
                    return
                }
                Self.presentShareSheet(message, from: presenter)
            } catch {
                Log.warning("Couldn't load the referral link: \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    static func presentShareSheet(_ text: String, from presenter: UIViewController?) {
        guard let host = presenter ?? Snag.topViewController() else { Log.error("No view controller to present the share sheet from"); return }
        let vc = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.sourceView = host.view
            pop.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        host.present(vc, animated: true)
    }
}
#endif

// MARK: API

private struct ReferralClaimBody: Encodable { let code: String; let source: String }

struct RewardClaim: Decodable, Sendable {
    let claimed: Bool
    let status: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        claimed = (try? c.decode(Bool.self, forKey: .claimed)) ?? false
        status = (try? c.decode(String.self, forKey: .status)) ?? ""
    }
    private enum CodingKeys: String, CodingKey { case claimed, status }
}

extension EngagementAPI {
    func referralInfo() async throws -> SnagReferralInfo {
        try await session.ready()
        return try await api.send("GET", "sdk/referrals")
    }

    func claimReferral(code: String, source: SnagReferralClaimSource) async throws -> SnagReferralClaimResult {
        try await session.ready()
        return try await api.send("POST", "sdk/referrals/claim", body: ReferralClaimBody(code: code, source: source.rawValue))
    }

    /// Reserves a reward for one grant (`claimed` is true for one caller only). Held until it is marked redeemed,
    /// released, or two minutes pass.
    func claimReward(_ id: String) async throws -> RewardClaim {
        try await session.ready()
        return try await api.send("POST", "sdk/referrals/rewards/\(id.pathSegment)/claim")
    }

    func releaseReward(_ id: String) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/referrals/rewards/\(id.pathSegment)/release")
    }

    /// `status`: `delivered` or `redeemed`.
    func markReward(_ id: String, _ status: String) async throws {
        try await session.ready()
        try await api.sendVoid("POST", "sdk/referrals/rewards/\(id.pathSegment)/\(status)")
    }
}
