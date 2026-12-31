import ExpoModulesCore
import StoreKit
import SwiftUI
import UIKit

/// Bridges the JS `Snag` API to the native iOS SDK. The SDK's sources are compiled into this pod (see
/// `ios/Snag/` and `scripts/sync-native.sh`), so its types are used here without an import.
public final class SnagModule: Module {
    private let purchases = PendingPurchases()
    private let rewards = PendingRewards()
    private var handlers = (deepLink: false, paywall: false, notificationOpened: false, purchase: false,
                            customReward: false)
    /// The native flags listener, registered while JS listens to `onFlagsChanged`.
    private var flagsListener: SnagFlagsListener?

    public func definition() -> ModuleDefinition {
        Name("Snag")

        Events("onUserChange", "onUnreadCountChange", "onNotificationOpened", "onDeepLink", "onPaywallRequested",
               "onPurchaseRequested", "onCustomRewardRequested", "onFlagsChanged")

        OnDestroy {
            purchases.cancelAll()
            rewards.cancelAll()
            flagsListener?.cancel()
            flagsListener = nil
        }

        // One native listener while JS has any `onFlagsChanged` listener (the native SDK keeps it across configure).
        OnStartObserving("onFlagsChanged") {
            self.flagsListener?.cancel()
            self.flagsListener = Snag.onFlagsChanged { [weak self] flags in
                self?.sendEvent("onFlagsChanged", ["flags": flags.mapValues(\.plain)])
            }
        }

        OnStopObserving("onFlagsChanged") {
            self.flagsListener?.cancel()
            self.flagsListener = nil
        }

        // MARK: Setup

        AsyncFunction("configure") { (appKey: String, options: OptionsRecord) in
            guard let url = URL(string: options.apiUrl) else {
                throw SnagException(code: "invalid_api_url", message: "Invalid apiUrl '\(options.apiUrl)'")
            }
            Snag.configure(appKey: appKey, options: SnagOptions(
                apiURL: url,
                flushInterval: options.flushIntervalSeconds,
                flushAt: options.flushAt,
                maxQueuedEvents: options.maxQueuedEvents,
                apnsSandbox: options.apnsSandbox,
                logLevel: SnagLogLevel.named(options.logLevel),
                observePurchases: options.observePurchases,
                collectAppleAdsAttribution: options.collectAppleAdsAttribution,
                autoCapture: options.autoCapture,
                conversionValues: options.conversionValues,
                analyticsEnabled: options.analyticsEnabled
            ))
            // These live on the configured instance, so they're set after configure.
            Snag.onUserChange = { [weak self] user in self?.sendEvent("onUserChange", user.js) }
            Snag.onUnreadCountChange = { [weak self] n in self?.sendEvent("onUnreadCountChange", ["count": n]) }
            self.applyHandlers()
        }

        Function("isConfigured") { Snag.isConfigured }

        Function("nativeSdkVersion") { Snag.sdkVersion }

        // MARK: Identity

        AsyncFunction("identify") { (userId: String, userHash: String?, traits: TraitsRecord?) async throws -> [String: Any?] in
            let t = traits?.native
            return try await awaitNative { done in Snag.identify(userId: userId, userHash: userHash, traits: t, completion: done) }.js
        }

        AsyncFunction("setTraits") { (traits: TraitsRecord) async throws -> [String: Any?] in
            let t = traits.native
            return try await awaitNative { done in Snag.setTraits(t, completion: done) }.js
        }

        // SnagAds (backend docs/AD_ATTRIBUTION.md §9.3): compiled in only with the Expo plugin option `ads: true`.
        Function("trackingAuthorizationDidChange") { Snag.trackingAuthorizationDidChange() }
        Function("setAnalyticsEnabled") { (enabled: Bool) in Snag.setAnalyticsEnabled(enabled) }
        Function("isAnalyticsEnabled") { () -> Bool in Snag.isAnalyticsEnabled }

        AsyncFunction("adsEnable") { () throws in
            #if SNAG_ADS
            SnagAds.enable()
            #else
            throw adsNotEnabled()
            #endif
        }

        AsyncFunction("adsSetTrackingAllowed") { (allowed: Bool) throws in
            #if SNAG_ADS
            SnagAds.setTrackingAllowed(allowed)
            #else
            throw adsNotEnabled()
            #endif
        }

        AsyncFunction("adsIsTrackingAllowed") { () throws -> Bool in
            #if SNAG_ADS
            return SnagAds.isTrackingAllowed
            #else
            throw adsNotEnabled()
            #endif
        }

        AsyncFunction("logout") { () async throws in
            try await awaitNative { done in Snag.logout(completion: done) }
        }

        AsyncFunction("deleteUser") { () async throws in
            try await awaitNative { done in Snag.deleteUser(completion: done) }
        }

        Function("currentUser") { () -> [String: Any?]? in Snag.currentUser?.js }

        Function("appAccountToken") { () -> String? in Snag.appAccountToken?.uuidString.lowercased() }

        // MARK: Events

        Function("track") { (name: String, properties: [String: Any]) in
            Snag.track(name, properties: properties.mapValues(JSONValue.fromJS))
        }

        AsyncFunction("flush") { () async throws in
            try await awaitNative { done in Snag.flush(completion: done) }
        }

        // MARK: Product analytics

        Function("screen") { (name: String, properties: [String: Any]) in
            Snag.screen(name, properties: properties.mapValues(JSONValue.fromJS))
        }

        Function("onboardingStep") { (step: String, index: Int) in
            Snag.onboardingStep(step, index: index)
        }

        Function("onboardingCompleted") { Snag.onboardingCompleted() }

        Function("paywallViewed") { (paywall: String, placement: String?) in
            Snag.paywallViewed(paywall, placement: placement)
        }

        Function("paywallClosed") { (paywall: String, outcome: String, productId: String?, placement: String?) throws in
            guard let o = SnagPaywallOutcome(rawValue: outcome) else {
                throw SnagException(code: "invalid_outcome",
                                    message: "Unknown paywall outcome '\(outcome)': use purchased, dismissed or restored")
            }
            Snag.paywallClosed(paywall, outcome: o, productId: productId, placement: placement)
        }

        Function("purchaseRestored") { (productId: String?) in
            Snag.purchaseRestored(productId: productId)
        }

        // MARK: Games

        Function("levelStarted") { (level: Int) in Snag.levelStarted(level) }
        Function("levelCompleted") { (level: Int, score: Int?) in Snag.levelCompleted(level, score: score) }
        Function("levelFailed") { (level: Int, reason: String?) in Snag.levelFailed(level, reason: reason) }
        Function("levelQuit") { (level: Int) in Snag.levelQuit(level) }
        Function("levelPaused") { Snag.levelPaused() }
        Function("levelResumed") { Snag.levelResumed() }
        Function("tutorialCompleted") { (seconds: Double?) in Snag.tutorialCompleted(seconds: seconds) }

        // MARK: Ad revenue

        /// The JS side already checked `value` (a plain decimal string > 0) and `currency`; the native SDK queues the
        /// reserved `snag_ad_revenue` event.
        Function("trackAdRevenue") { (value: String, currency: String, precision: String, network: String, format: String,
                                      adUnitId: String?, placement: String?) in
            guard let amount = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) else {
                Log.warning("Snag.trackAdRevenue: couldn't read value '\(value)'; ignored")
                return
            }
            let p: AdRevenuePrecision
            switch precision {
            case "estimated": p = .estimated
            case "publisher_provided": p = .publisherProvided
            case "precise": p = .precise
            default: p = .unknown
            }
            Snag.trackAdRevenue(value: amount, currency: currency, precision: p, network: network, format: format,
                                adUnitId: adUnitId, placement: placement)
        }

        // MARK: Feature flags and remote config

        // Synchronous reads from the native cache; the native SDK records `snag_flag_exposed`. JS picks the typed
        // `config` call from its default's type; JS numbers are doubles, and an integral Double reaches JS as an
        // integer.

        Function("flag") { (key: String, defaultValue: Bool) -> Bool in
            Snag.flag(key, default: defaultValue)
        }

        Function("configString") { (key: String, defaultValue: String) -> String in
            Snag.config(key, default: defaultValue)
        }

        Function("configNumber") { (key: String, defaultValue: Double) -> Double in
            Snag.config(key, default: defaultValue)
        }

        Function("configBool") { (key: String, defaultValue: Bool) -> Bool in
            Snag.config(key, default: defaultValue)
        }

        /// The cached JSON value, or null when the key isn't cached.
        // Objects and arrays only, as on Android. The type is checked through `Snag.flags` first (it records no
        // exposure), so a value JS never gets records none.
        Function("configJson") { (key: String) -> Any? in
            switch Snag.flags[key] {
            case .object?, .array?: return Snag.config(key)?.plain
            default: return nil
            }
        }

        Function("flagVariant") { (key: String) -> String? in
            Snag.flagVariant(key)
        }

        Function("flags") { () -> [String: Any?] in
            Snag.flags.mapValues(\.plain)
        }

        AsyncFunction("refreshFlags") { () async throws -> [String: Any?] in
            try await awaitNative { done in Snag.refreshFlags(completion: done) }.mapValues(\.plain)
        }

        // MARK: Attribution

        /// The JS side already checked the provider and made `data` JSON-safe; the native SDK dedupes, persists
        /// and retries.
        Function("setAttribution") { (data: [String: Any], provider: String) in
            guard let p = SnagAttributionProvider(rawValue: provider) else {
                Log.warning("Snag.setAttribution: unknown provider '\(provider)'; ignored")
                return
            }
            var payload: [AnyHashable: Any] = [:]
            for (k, v) in data { payload[k] = JSONValue.fromJS(v).attributionValue }
            Snag.setAttribution(payload, provider: p)
        }

        // MARK: Push

        Function("setPushToken") { (token: String) throws in
            guard let data = Data(hex: token) else {
                throw SnagException(code: "invalid_token", message: "Expected the APNs device token as hex")
            }
            Snag.setPushToken(data)
        }

        AsyncFunction("handleNotification") { (data: [String: Any]) -> Bool in
            Snag.handleNotification(Self.userInfo(data))
        }.runOnQueue(.main)

        /// iOS shows notifications through your notification delegate; this only reports whether it's Snag's.
        AsyncFunction("handleRemoteMessage") { (data: [String: Any], _: String?, _: String?, _: String?) -> Bool in
            Snag.isSnagNotification(Self.userInfo(data))
        }

        Function("setOpensMessengerForReplies") { (value: Bool) in Snag.opensMessengerForReplies = value }

        // MARK: Messenger

        Function("unreadCount") { Snag.unreadCount }

        Function("setTheme") { (theme: ThemeRecord) in
            Snag.theme = SnagTheme(
                primary: theme.primary.map(Color.init(argb:)),
                onPrimary: Color(argb: theme.onPrimary),
                cornerRadius: theme.cornerRadius,
                colorScheme: theme.colorScheme == "dark" ? .dark : theme.colorScheme == "light" ? .light : nil
            )
        }

        AsyncFunction("presentMessenger") { (conversationId: String?, startNewConversation: Bool) in
            MainActor.assumeIsolated {
                Snag.presentMessenger(conversationId: conversationId, startNewConversation: startNewConversation)
            }
        }.runOnQueue(.main)

        AsyncFunction("presentHelpCenter") {
            MainActor.assumeIsolated { Snag.presentHelpCenter() }
        }.runOnQueue(.main)

        AsyncFunction("presentArticle") { (id: String) in
            MainActor.assumeIsolated { Snag.presentArticle(id: id) }
        }.runOnQueue(.main)

        AsyncFunction("presentFeedback") {
            MainActor.assumeIsolated { Snag.presentFeedback() }
        }.runOnQueue(.main)

        AsyncFunction("presentCancelFlow") { () async -> String in
            let result: SnagCancelFlowResult = await withCheckedContinuation { cont in
                Task { @MainActor in Snag.presentCancelFlow { cont.resume(returning: $0) } }
            }
            switch result {
            case .saved: return "saved"
            case .paused: return "paused"
            case .chatting: return "chatting"
            case .proceededToCancel: return "proceededToCancel"
            case .dismissed: return "dismissed"
            }
        }

        // MARK: In-app messages

        AsyncFunction("setInAppMessagesPaused") { (paused: Bool) in
            MainActor.assumeIsolated { Snag.inAppMessagesPaused = paused }
        }.runOnQueue(.main)

        AsyncFunction("checkForInAppMessages") {
            MainActor.assumeIsolated { Snag.checkForInAppMessages() }
        }.runOnQueue(.main)

        Function("setHandlers") { (deepLink: Bool, paywall: Bool, notificationOpened: Bool, purchase: Bool,
                                   customReward: Bool) in
            self.handlers = (deepLink, paywall, notificationOpened, purchase, customReward)
            self.applyHandlers()
        }

        Function("resolvePurchase") { (requestId: String, purchased: Bool, errorMessage: String?) in
            self.purchases.resolve(requestId, purchased: purchased, errorMessage: errorMessage)
        }

        // MARK: Retention

        AsyncFunction("redeemOffer") { (idOrKey: String) async throws -> Bool in
            try await awaitNative { done in Snag.redeemOffer(idOrKey, completion: done) }
        }

        AsyncFunction("syncPurchases") { () async throws in
            try await awaitNative { done in Snag.syncPurchases(completion: done) }
        }

        // The purchase token and order id are Google Play's; the App Store's latest transaction for the product is
        // the purchase the app just made.
        AsyncFunction("reportPurchase") { (productId: String, _: String?, _: String?) async throws in
            guard let transaction = await StoreKit.Transaction.latest(for: productId) else {
                throw SnagException(code: "no_transaction", message: "The App Store has no purchase of '\(productId)' on this device")
            }
            try await awaitNative { done in Snag.report(transaction: transaction, completion: done) }
        }

        // MARK: Referrals

        AsyncFunction("referralInfo") { () async throws -> [String: Any?] in
            do { return try await Snag.referrals.info().js } catch { throw snagException(error) }
        }

        AsyncFunction("claimReferral") { (code: String, source: String) async throws -> [String: Any?] in
            guard let s = SnagReferralClaimSource(rawValue: source) else {
                throw SnagException(code: "invalid_source",
                                    message: "Unknown claim source '\(source)': use manual, link or install_referrer")
            }
            do { return try await Snag.referrals.claim(code: code, source: s).js } catch { throw snagException(error) }
        }

        /// Synchronous like Android's: the URL is recognized here (pure parsing), then handled on the main actor.
        Function("handleReferralUrl") { (url: String) -> Bool in
            guard let u = URL(string: url), SnagReferrals.action(for: u) != nil else { return false }
            Task { @MainActor in Snag.referrals.handle(url: u) }
            return true
        }

        AsyncFunction("shareReferral") {
            MainActor.assumeIsolated { Snag.referrals.share() }
        }.runOnQueue(.main)

        AsyncFunction("presentReferralSheet") {
            MainActor.assumeIsolated { Snag.referrals.presentSheet() }
        }.runOnQueue(.main)

        AsyncFunction("redeemReferralReward") { (reward: [String: Any]) async throws -> Bool in
            let r = try SnagReferralReward.fromJS(reward)
            do { return try await Snag.referrals.redeem(r) } catch { throw snagException(error) }
        }

        Function("resolveCustomReward") { (requestId: String, granted: Bool) in
            self.rewards.resolve(requestId, granted: granted)
        }

        Function("markReferralRewardShown") { (reward: [String: Any]) throws in
            Snag.referrals.markShown(try SnagReferralReward.fromJS(reward))
        }
    }

    /// Some handlers are stored on the configured instance, so this runs again after configure.
    private func applyHandlers() {
        if handlers.deepLink {
            Snag.onDeepLink = { [weak self] url in
                self?.sendEvent("onDeepLink", ["url": url.absoluteString])
                return true
            }
        } else {
            Snag.onDeepLink = nil
        }
        if handlers.paywall {
            Snag.onPaywallRequested = { [weak self] (placement: String?) in
                self?.sendEvent("onPaywallRequested", ["placement": placement])
            }
        } else {
            Snag.onPaywallRequested = nil
        }
        if handlers.notificationOpened {
            Snag.onNotificationOpened = { [weak self] (n: SnagNotification) in
                self?.sendEvent("onNotificationOpened", n.js)
            }
        } else {
            Snag.onNotificationOpened = nil
        }
        if handlers.purchase {
            Snag.purchaseHandler = { [weak self] p in
                guard let self else { return false }
                return try await self.purchases.ask(p) { id in
                    self.sendEvent("onPurchaseRequested", ["requestId": id, "purchase": p.js])
                }
            }
        } else {
            Snag.purchaseHandler = nil
        }
        if handlers.customReward {
            // The native SDK reserves the reward on Snag's servers, then waits here for the JS handler's answer.
            Snag.referrals.onCustomReward = nil
            Snag.referrals.onCustomRewardAsync = { [weak self] reward in
                guard let self else { return false }
                return await self.rewards.ask { id in
                    self.sendEvent("onCustomRewardRequested", ["requestId": id, "reward": reward.js])
                }
            }
        } else {
            Snag.referrals.onCustomReward = nil
            Snag.referrals.onCustomRewardAsync = nil
        }
    }

    /// The native SDK reads `userInfo["snag"]` as a dictionary; FCM data messages carry it as a JSON string.
    static func userInfo(_ data: [String: Any]) -> [AnyHashable: Any] {
        var out: [AnyHashable: Any] = [:]
        for (k, v) in data where !(v is NSNull) { out[k] = v }
        if let s = out["snag"] as? String, let d = s.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            out["snag"] = obj
        }
        return out
    }
}

// MARK: - Purchase round trip

/// Purchases the native SDK asked JS to make, waiting for `resolvePurchase`.
private final class PendingPurchases: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [String: CheckedContinuation<Bool, Error>] = [:]

    func ask(_ purchase: SnagOfferPurchase, send: @escaping (String) -> Void) async throws -> Bool {
        let id = UUID().uuidString
        return try await withCheckedThrowingContinuation { cont in
            lock.withLock { waiting[id] = cont }
            send(id)
        }
    }

    func resolve(_ id: String, purchased: Bool, errorMessage: String?) {
        guard let cont = lock.withLock({ waiting.removeValue(forKey: id) }) else { return }
        if let errorMessage {
            cont.resume(throwing: SnagException(code: "purchase_failed", message: errorMessage))
        } else {
            cont.resume(returning: purchased)
        }
    }

    func cancelAll() {
        let all = lock.withLock { () -> [CheckedContinuation<Bool, Error>] in
            defer { waiting.removeAll() }
            return Array(waiting.values)
        }
        all.forEach { $0.resume(returning: false) }
    }
}

// MARK: - Resources

extension Bundle {
    /// SwiftPM's `Bundle.module` for the SDK sources compiled into this pod (e.g. the built-in SKAN schema): the
    /// podspec's SnagPrivacy resource bundle.
    static let module: Bundle = {
        let host = Bundle(for: SnagModule.self)
        if let url = host.url(forResource: "SnagPrivacy", withExtension: "bundle"), let bundle = Bundle(url: url) {
            return bundle
        }
        return host
    }()
}

// MARK: - Referral rewards JS granted

/// Custom referral rewards the native SDK asked JS to grant, waiting for `resolveCustomReward`.
private final class PendingRewards: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [String: CheckedContinuation<Bool, Never>] = [:]

    func ask(send: @escaping (String) -> Void) async -> Bool {
        let id = UUID().uuidString
        return await withCheckedContinuation { cont in
            lock.withLock { waiting[id] = cont }
            send(id)
        }
    }

    func resolve(_ id: String, granted: Bool) {
        lock.withLock { waiting.removeValue(forKey: id) }?.resume(returning: granted)
    }

    func cancelAll() {
        let all = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            defer { waiting.removeAll() }
            return Array(waiting.values)
        }
        all.forEach { $0.resume(returning: false) }
    }
}

// MARK: - Errors

private func adsNotEnabled() -> SnagException {
    SnagException(code: "ads_not_enabled", message: "SnagAds isn't in this build. Add the option to the config plugin: "
                  + "[\"@snag/react-native\", { \"ads\": true }], then rebuild the app (npx expo prebuild).")
}

final class SnagException: Exception, @unchecked Sendable {
    private let snagCode: String
    private let snagMessage: String

    init(code: String, message: String) {
        snagCode = code
        snagMessage = message
        super.init()
    }

    override var code: String { snagCode }
    override var reason: String { snagMessage }
}

/// Awaits a native completion handler; native errors become `SnagException`s with a stable code.
private func awaitNative<T: Sendable>(
    _ call: (@escaping @MainActor @Sendable (Result<T, Error>) -> Void) -> Void
) async throws -> T {
    try await withCheckedThrowingContinuation { cont in
        call { result in cont.resume(with: result.mapError(snagException)) }
    }
}

private func snagException(_ error: Error) -> Error {
    guard let e = error as? SnagError else { return error }
    switch e {
    case .notConfigured: return SnagException(code: "not_configured", message: e.localizedDescription)
    case .invalidEventName: return SnagException(code: "invalid_event_name", message: e.localizedDescription)
    case .api(_, let code, let message): return SnagException(code: code, message: message)
    case .network(let m): return SnagException(code: "network", message: m)
    case .decoding(let m): return SnagException(code: "decoding", message: m)
    }
}

// MARK: - Records (JS → native)

struct OptionsRecord: Record {
    @Field var apiUrl: String = "https://api.snag.cx"
    @Field var flushIntervalSeconds: Double = 15
    @Field var flushAt: Int = 20
    @Field var maxQueuedEvents: Int = 1000
    @Field var logLevel: String = "warning"
    @Field var observePurchases: Bool = true
    @Field var collectAppleAdsAttribution: Bool = true
    @Field var apnsSandbox: Bool? = nil
    @Field var autoCapture: Bool = true
    @Field var conversionValues: Bool = true
    @Field var analyticsEnabled: Bool = true
}

struct TraitsRecord: Record {
    @Field var email: String? = nil
    @Field var name: String? = nil
    @Field var phone: String? = nil
    @Field var avatarUrl: String? = nil
    @Field var attributes: [String: Any]? = nil

    var native: SnagTraits {
        SnagTraits(email: email, name: name, phone: phone, avatarUrl: avatarUrl,
                   attributes: attributes?.mapValues(JSONValue.fromJS))
    }
}

struct ThemeRecord: Record {
    @Field var primary: Double? = nil
    @Field var onPrimary: Double = 0xFFFF_FFFF
    @Field var cornerRadius: Double = 18
    @Field var colorScheme: String? = nil
}

// MARK: - Conversions (native → JS)

extension SnagLogLevel {
    static func named(_ name: String) -> SnagLogLevel {
        switch name {
        case "debug": return .debug
        case "info": return .info
        case "error": return .error
        case "none": return .none
        default: return .warning
        }
    }
}

extension SnagUser {
    var js: [String: Any?] {
        ["id": id, "userId": userId, "anonymous": anonymous, "email": email, "name": name, "avatarUrl": avatarUrl,
         "attributes": attributes.mapValues { $0.plain }, "appAccountToken": appAccountToken?.uuidString.lowercased()]
    }
}

extension SnagNotification {
    var js: [String: Any?] {
        ["kind": kind.rawValue, "deliveryId": deliveryId, "conversationId": conversationId, "messageId": messageId,
         "link": link?.absoluteString, "sourceId": sourceId]
    }
}

extension SnagOfferPurchase {
    var js: [String: Any?] {
        let o = offer
        return [
            "offer": [
                "id": o.id, "key": o.key, "title": o.title, "body": o.body, "cta": o.cta, "price": o.price,
                "was": o.was, "productId": o.productId, "iosOfferId": o.iosOfferId, "androidOfferId": "",
                "androidBasePlanId": "", "offerType": o.offerType,
            ],
            "accountToken": appAccountToken?.uuidString.lowercased(),
            "signature": signature.map { s -> [String: Any] in
                ["keyId": s.keyId, "nonce": s.nonce.uuidString.lowercased(), "timestamp": s.timestamp,
                 "signature": s.signature, "offerId": s.offerId, "productId": s.productId]
            },
        ]
    }
}

extension SnagReferralRewardSummary {
    var js: [String: Any?] { ["kind": kind, "label": label] }
}

extension SnagReferralReward {
    var js: [String: Any?] {
        ["id": id, "role": role, "kind": kind, "label": label, "status": status, "code": code,
         "redeemUrl": redeemURL?.absoluteString, "offerId": offerId, "value": value,
         "createdAt": ISO8601.string(createdAt), "isRedeemable": isRedeemable]
    }

    /// Rebuilds a reward from the JS model (as `js` made it) by decoding it in the API's shape, so it matches what
    /// the SDK decoded from the server.
    static func fromJS(_ d: [String: Any]) throws -> SnagReferralReward {
        func text(_ key: String) -> Any { (d[key] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? NSNull() }
        guard let id = d["id"] as? String, !id.isEmpty else {
            throw SnagException(code: "invalid_reward", message: "Pass a reward from Snag.referrals.info() or claim()")
        }
        let api: [String: Any] = [
            "id": id, "role": text("role"), "kind": text("kind"), "label": text("label"), "status": text("status"),
            "created_at": text("createdAt"),
            "payload": ["code": text("code"), "redeem_url": text("redeemUrl"), "offer_id": text("offerId"),
                        "value": text("value")],
        ]
        do {
            return try JSONDecoder().decode(SnagReferralReward.self, from: JSONSerialization.data(withJSONObject: api))
        } catch {
            throw SnagException(code: "invalid_reward", message: "Couldn't read the reward: \(error.localizedDescription)")
        }
    }
}

extension SnagReferralInfo {
    var js: [String: Any?] {
        ["enabled": enabled, "code": code, "url": url?.absoluteString, "shareText": shareText,
         "inviteeReward": inviteeReward.js, "referrerReward": referrerReward.js, "invited": invited,
         "qualified": qualified, "referredBy": referredBy, "rewards": rewards.map(\.js)]
    }
}

extension SnagReferralClaimResult {
    var js: [String: Any?] { ["status": status, "rejectReason": rejectReason, "reward": reward?.js] }
}

extension JSONValue {
    /// JS numbers arrive as NSNumber (doubles), where `as? Bool` also matches 0 and 1, so booleans are checked by
    /// type, and whole numbers become ints so `10` isn't sent as `10.0`.
    static func fromJS(_ value: Any?) -> JSONValue {
        switch value {
        case nil, is NSNull: return .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            let d = n.doubleValue
            if d.rounded() == d, abs(d) < 9_007_199_254_740_992 { return .int(Int(d)) }
            return .number(d)
        case let s as String: return .string(s)
        case let a as [Any?]: return .array(a.map(fromJS))
        case let d as [String: Any?]: return .object(d.mapValues(fromJS))
        case let d as [AnyHashable: Any?]:
            var o: [String: JSONValue] = [:]
            for (k, v) in d { o[String(describing: k)] = fromJS(v) }
            return .object(o)
        default: return JSONValue(any: value)
        }
    }

    /// Foundation values for `Snag.setAttribution` (`[AnyHashable: Any]`): JSON null as `NSNull`, so nothing is an
    /// `Optional` hidden inside `Any`.
    var attributionValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .number(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map(\.attributionValue)
        case .object(let o): return o.mapValues(\.attributionValue)
        }
    }

    var plain: Any? {
        switch self {
        case .null: return nil
        case .bool(let b): return b
        case .int(let i): return i
        case .number(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map(\.plain)
        case .object(let o): return o.mapValues(\.plain)
        }
    }
}

extension Color {
    init(argb: Double) {
        let v = UInt32(truncatingIfNeeded: Int64(argb))
        self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255, opacity: Double((v >> 24) & 0xFF) / 255)
    }
}

extension Data {
    init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0, !chars.isEmpty else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(decoding: chars[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(b)
            i += 2
        }
        self.init(bytes)
    }
}
