import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Snag for iOS.
///
/// ```swift
/// // AppDelegate / App.init
/// Snag.configure(appKey: "pk_live_…")
/// // after login
/// Snag.identify(userId: user.id, userHash: user.snagHash, traits: .init(email: user.email, name: user.name))
/// Snag.track("session_completed", properties: ["minutes": 10])
/// ```
///
/// Every method is safe to call from any thread and returns immediately; network work happens in the background.
/// Methods that report a result take an optional completion, called on the main queue.
public enum Snag {
    public static let sdkVersion = "0.2.16"

    private static let core = Locked<SnagCore?>(nil)

    /// Starts the SDK and opens a session for the current (anonymous or remembered) user. Call once, early.
    public static func configure(appKey: String, options: SnagOptions = SnagOptions()) {
        configure(appKey: appKey, options: options, storage: nil, urlSession: nil, queueFile: .default)
    }

    enum QueueFile { case `default`, none, custom(URL) }

    /// Internal entry point used by tests to inject storage and transport.
    static func configure(appKey: String, options: SnagOptions, storage: SnagStorage?, urlSession: URLSession?,
                          queueFile: QueueFile, transactions: TransactionSource? = nil,
                          attributionTokens: AttributionTokenSource? = nil,
                          conversionUpdater: ConversionValueUpdater? = nil) {
        guard appKey.hasPrefix("pk_") else {
            Log.error("Snag.configure: '\(appKey.prefix(6))…' isn't a public SDK key (pk_…). Never ship a secret key (sk_…) in an app.")
            return
        }
        Log.level.set(options.logLevel)
        let file: URL? = {
            switch queueFile {
            case .default: return EventQueue.defaultFileURL(namespace: appKey)
            case .none: return nil
            case .custom(let u): return u
            }
        }()
        let new = SnagCore(appKey: appKey, options: options, storage: storage ?? DefaultStorage(namespace: appKey),
                           urlSession: urlSession ?? .shared, queueFile: file,
                           transactions: transactions ?? StoreKitTransactionSource(),
                           attributionTokens: attributionTokens ?? AdServicesTokenSource(),
                           conversionUpdater: conversionUpdater ?? SystemConversionValueUpdater(),
                           // Tests pass their own storage and must not depend on this machine's files.
                           appFirstUsedAt: storage == nil ? SnagCore.appFirstUsedAt() : nil)
        let old = core.update { c -> SnagCore? in let o = c; c = new; return o }
        old?.shutdown()
        new.start()
        AttributionReporter.drainEarly(into: new.attribution)
    }

    public static var isConfigured: Bool { core.get() != nil }

    // MARK: Identity

    /// Links this device to your user. `userHash` is HMAC-SHA256(identity secret, userId), computed on your server;
    /// it's required when identity verification is on (Settings → Security). Anonymous history is merged in.
    public static func identify(userId: String, userHash: String? = nil, traits: SnagTraits? = nil,
                                completion: (@MainActor @Sendable (Result<SnagUser, Error>) -> Void)? = nil) {
        let traits = traits?.sanitized
        guard let c = requireCore() else { run(completion) { _ in throw SnagError.notConfigured }; return }
        // Decided now, in call order (docs/IDENTITY_LIFECYCLE.md). Switching from another identified user retires
        // them at once: their flags, cached user and unread count go now, and events tracked from here on belong to
        // the new identity. The first identify after an anonymous session keeps the anonymous profile, which merges
        // into this user. The id and hash are saved before sending, so an offline login completes on the next
        // session. A saved id the server refused is cleared while that user's session stays open, so the session's
        // own user counts as well: identifying someone else is still a switch.
        let signedIn = c.storage.userId ?? c.cachedUser.get()?.userId
        let switching = signedIn.map { $0 != userId } ?? false
        let previousToken = switching ? c.retireIdentity() : nil
        if !switching { c.flags.invalidateFetches() }
        c.storage.userId = userId
        c.storage.userHash = userHash
        c.storage.pendingIdentify = PendingIdentify(userId: userId, traits: traits)
        let g = c.api.generation
        c.serially(completion) { core in
            defer {
                if switching { core.flags.endUserChange() } else { core.flags.invalidateFetches() }
                Task { _ = try? await core.flags.refresh() } // a fresh fetch, for the identified user
            }
            if let previousToken { await core.detachPush(token: previousToken) }
            let user: SnagUser
            do { user = try await core.session.identify(userId: userId, userHash: userHash, traits: traits, generation: g) }
            catch {
                if switching, !(error is IdentityChanged) { core.pushOwed.set(true) }
                throw error
            }
            await core.realtime.stop() // reconnect as the identified user
            await core.startRealtimeIfForeground()
            if switching, let token = core.storage.pushToken { await core.registerPush(token) }
            return user
        }
    }

    /// Updates profile fields and custom attributes for the current user.
    public static func setTraits(_ traits: SnagTraits, completion: (@MainActor @Sendable (Result<SnagUser, Error>) -> Void)? = nil) {
        let traits = traits.sanitized
        guard let c = requireCore() else { run(completion) { _ in throw SnagError.notConfigured }; return }
        let g = c.api.generation
        c.serially(completion) { core in
            let u = try await core.session.setTraits(traits, generation: g)
            core.userUpdated(u, generation: g)
            return u
        }
    }

    /// Shorthand for custom attributes only.
    public static func setAttributes(_ attributes: [String: JSONValue], completion: (@MainActor @Sendable (Result<SnagUser, Error>) -> Void)? = nil) {
        setTraits(SnagTraits(attributes: attributes), completion: completion)
    }

    /// Call when the user logs out: sends queued events, stops push to this user, and starts a new anonymous user.
    /// The local identity changes at once, even offline: `currentUser`, `unreadCount` and flags reset, and events
    /// tracked after this call belong to the new anonymous user. Events the old user queued are still sent as them.
    public static func logout(completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil) {
        guard let c = requireCore() else { run(completion) { _ in throw SnagError.notConfigured }; return }
        let previousToken = c.retireIdentity()
        c.serially(completion) { core in
            defer {
                core.flags.endUserChange()
                Task { _ = try? await core.flags.refresh() } // flags for the new anonymous user
            }
            try await core.logout(previousToken: previousToken)
        }
    }

    /// In-app account deletion (GDPR): erase this user's data in Snag, drop their queued events, then start a new
    /// anonymous user, as `logout` does. Call it when the user deletes their account in your app. Fails, and changes
    /// nothing locally, if Snag can't be reached; call it again.
    public static func deleteUser(completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil) {
        guard let c = requireCore() else { run(completion) { _ in throw SnagError.notConfigured }; return }
        // The user to erase is the one who is current now, as identify and setTraits capture theirs: a logout or
        // identify() that follows before this runs must not turn it into erasing the next user.
        let g = c.api.generation
        let anon = c.storage.anonymousId
        let saved = anon.flatMap { c.storage.userToken(for: $0) } ?? c.api.userToken
        c.serially(completion) { core in
            try await core.deleteUser(generation: g, anonymousId: anon, token: saved)
        }
    }

    /// The current user from the last session response (nil until the first session opens).
    public static var currentUser: SnagUser? { core.get()?.cachedUser.get() }

    /// Called on the main queue whenever the session (and so the user) changes.
    public static var onUserChange: (@MainActor @Sendable (SnagUser) -> Void)? {
        get { core.get()?.onUserChange.get() ?? nil }
        set { core.get()?.onUserChange.set(newValue) }
    }

    // MARK: Consent

    /// Turns analytics and ads data on or off for this user, for your consent screen. The choice is remembered
    /// across launches (per install; logout doesn't reset it).
    ///
    /// Off stops events (`track`, screens, onboarding, paywalls, levels, `app_opened`), ad revenue, attribution
    /// (Apple Ads, `setAttribution`), SKAdNetwork conversion values and the `SnagAds` ad context, and deletes
    /// events that were still waiting to be sent. Support chat, the help center, in-app messages, offers, the
    /// cancel flow, referrals, feature flags, push and subscription status keep working, so a session is still
    /// opened. It doesn't delete what Snag already has: use `deleteUser()` for that.
    ///
    /// To collect nothing until the user agrees, configure with `SnagOptions(analyticsEnabled: false)` and call
    /// `setAnalyticsEnabled(true)` when they do.
    public static func setAnalyticsEnabled(_ enabled: Bool) {
        guard let c = requireCore() else { return }
        c.setAnalyticsEnabled(enabled)
    }

    /// Whether analytics and ads data is being collected. False before `configure`.
    public static var isAnalyticsEnabled: Bool { core.get()?.analyticsOn.get() ?? false }

    // MARK: Events

    /// Records an event. Events are queued on disk and sent in batches, so this is cheap and works offline.
    /// Names: letters, digits, `_ . : -` and spaces, up to 100 characters; `snag_` is reserved.
    public static func track(_ name: String, properties: [String: JSONValue] = [:]) {
        guard let c = requireCore() else { return }
        guard EventQueue.validate(name) else { Log.error(SnagError.invalidEventName(name).localizedDescription); return }
        c.record(name, properties)
    }

    /// Sends queued events now (they're also sent every `flushInterval` seconds and when the app backgrounds).
    /// Includes everything tracked before this call. Completes with success when they were all delivered, or a
    /// failure when some are still queued (offline, server error, paused); queued events are always retried.
    public static func flush(completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil) {
        // Success means every event queued before this call was accepted (or permanently rejected and logged); a
        // failure means some are still queued and will be retried.
        run(completion) { core in
            guard await core.queue.flush(force: true) else {
                throw SnagError.network("Some events couldn't be sent yet; Snag keeps them and retries")
            }
        }
    }

    // MARK: Push

    /// Pass the token from `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
    public static func setPushToken(_ deviceToken: Data) {
        guard let c = requireCore() else { return }
        Task { await c.registerPush(PushEnvironment.hex(deviceToken)) }
    }

    /// True if the notification came from Snag.
    public static func isSnagNotification(_ userInfo: [AnyHashable: Any]) -> Bool { SnagNotification(userInfo: userInfo) != nil }

    /// Call when the user taps a notification. Records the open and calls `onNotificationOpened`.
    /// Returns false for notifications that aren't from Snag, so you can handle those yourself.
    @discardableResult
    public static func handleNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let n = SnagNotification(userInfo: userInfo) else { return false }
        if let c = core.get() {
            if let id = n.deliveryId { Task { await c.reportOpened(deliveryId: id) } }
            let handler = c.onNotificationOpened.get()
            Task { @MainActor in
                if let handler { handler(n) } else {
                    #if canImport(UIKit)
                    Snag.openReplyIfNeeded(n)
                    #endif
                }
            }
        }
        return true
    }

    #if canImport(UserNotifications)
    /// Convenience for `userNotificationCenter(_:didReceive:withCompletionHandler:)`.
    @discardableResult
    public static func handleNotificationResponse(_ response: UNNotificationResponse) -> Bool {
        handleNotification(response.notification.request.content.userInfo)
    }
    #endif

    /// Called on the main queue when a Snag notification is opened. Snag's chat UI uses `.reply` to open the
    /// conversation; set this to route deep links (`notification.link`) yourself.
    public static var onNotificationOpened: (@MainActor @Sendable (SnagNotification) -> Void)? {
        get { core.get()?.onNotificationOpened.get() ?? nil }
        set { core.get()?.onNotificationOpened.set(newValue) }
    }

    // MARK: Inbox state

    /// Unread agent replies across the user's conversations.
    public static var unreadCount: Int { core.get()?.unread.get() ?? 0 }

    /// Called on the main queue when `unreadCount` changes.
    public static var onUnreadCountChange: (@MainActor @Sendable (Int) -> Void)? {
        get { core.get()?.onUnreadChange.get() ?? nil }
        set { core.get()?.onUnreadChange.set(newValue) }
    }

    // MARK: Internals

    static var current: SnagCore? { core.get() }

    static func requireCore() -> SnagCore? {
        if let c = core.get() { return c }
        Log.error(SnagError.notConfigured.localizedDescription)
        return nil
    }

    static func run<T: Sendable>(_ completion: (@MainActor @Sendable (Result<T, Error>) -> Void)?,
                                         _ body: @escaping @Sendable (SnagCore) async throws -> T) {
        guard let c = requireCore() else {
            Task { @MainActor in completion?(.failure(SnagError.notConfigured)) }
            return
        }
        Task {
            let result: Result<T, Error>
            do { result = .success(try await body(c)) } catch {
                Log.warning("A Snag call failed:", error: error)
                result = .failure(error)
            }
            await MainActor.run { completion?(result) }
        }
    }
}

/// One configured SDK instance: transport, session, event queue, lifecycle hooks.
final class SnagCore: @unchecked Sendable {
    let api: APIClient
    let storage: SnagStorage
    let session: SessionManager
    let queue: EventQueue
    let options: SnagOptions
    let bus = RealtimeBus()
    let realtime: RealtimeClient
    let chat: ChatAPI
    let engagement: EngagementAPI
    let purchases: PurchaseObserver
    let appleAds: AppleAdsAttribution
    let attribution: AttributionReporter
    /// Feature flags and remote config (`GET /v1/sdk/flags`).
    let flags: FeatureFlags
    /// SKAN / AdAttributionKit conversion values (nil when `SnagOptions.conversionValues` is off).
    let conversions: ConversionValueEngine?
    /// Levels: attempts, durations and one ending per start (games).
    private(set) var levels: LevelTracker!
    /// A session opened during this launch (for SnagAds).
    let sessionOpened = Locked(false)
    /// The user's analytics and ads choice (see `setAnalyticsEnabled`).
    let analyticsOn: Locked<Bool>
    let shouldShowInApp = Locked<(@MainActor @Sendable (SnagInAppMessage) -> Bool)?>(nil)
    let onDeepLink = Locked<(@MainActor @Sendable (URL) -> Bool)?>(nil)
    let onPaywallRequested = Locked<(@MainActor @Sendable (String?) -> Void)?>(nil)
    /// Created on the main actor at start().
    private var _inApp: InAppCoordinator? // only touched on the main actor
    @MainActor var inApp: InAppCoordinator {
        if let c = _inApp { return c }
        let c = InAppCoordinator(core: self)
        _inApp = c
        return c
    }
    private let foreground = Locked(true)
    let cachedUser = Locked<SnagUser?>(nil)
    let remoteSettings = Locked(SnagRemoteSettings(raw: [:]))
    let lastCancelConversation = Locked<String?>(nil)
    /// Whether in-app feedback is on for this app, once a board was fetched (nil until then). Never fetched at start.
    let feedbackEnabled = Locked<Bool?>(nil)
    let unread = Locked(0)
    let onUserChange = Locked<(@MainActor @Sendable (SnagUser) -> Void)?>(nil)
    let onUnreadChange = Locked<(@MainActor @Sendable (Int) -> Void)?>(nil)
    let onNotificationOpened = Locked<(@MainActor @Sendable (SnagNotification) -> Void)?>(nil)
    private var flushTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    let lastOpen = Locked<Date?>(nil)
    /// When the current analytics session began. `lastOpen` is only set once the server has answered.
    let analyticsStartedAt = Locked<Date?>(nil)
    /// Current analytics session (new at each `openSession`), sent as event context.
    let sessionId = Locked<String?>(nil)
    let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    /// When each paywall was last shown, to measure time on it.
    let paywallShownAt = Locked<[String: Date]>([:])
    /// The current analytics session already has its `app_opened` (so switching analytics off and on adds no second).
    private let openRecorded = Locked(false)
    /// Kill switch / load-shedding config (backend docs/sdk-resilience.md).
    let remoteConfig: Locked<SDKRemoteConfig>
    private let configFetching = Locked(false)
    /// After a failed config fetch, don't try again before this (avoids polling a down server every flush tick).
    private let configRetryAt = Locked<Date?>(nil)

    init(appKey: String, options: SnagOptions, storage: SnagStorage, urlSession: URLSession, queueFile: URL?,
         transactions: TransactionSource, attributionTokens: AttributionTokenSource,
         conversionUpdater: ConversionValueUpdater = SystemConversionValueUpdater(), appFirstUsedAt: Date? = nil,
         now: Date = Date()) {
        self.options = options
        self.storage = storage
        // Before anything else, so the install time is the first launch the SDK saw.
        Self.prepareInstall(storage, now: now, appFirstUsedAt: appFirstUsedAt)
        api = APIClient(baseURL: options.apiURL, appKey: appKey, session: urlSession)
        // Until this launch's config fetch completes, behave as the last known config says.
        let cached = storage.remoteConfig ?? .default
        remoteConfig = Locked(cached)
        api.gate.setDormant(!cached.enabled)
        session = SessionManager(api: api, storage: storage)
        // Every event needs an owner from the first track() on.
        _ = storage.ensureAnonymousId()
        let analytics = Locked(storage.analyticsChoice ?? options.analyticsEnabled)
        analyticsOn = analytics
        queue = EventQueue(api: api, session: session, storage: storage, fileURL: queueFile,
                           flushAt: max(options.flushAt, 1), maxEvents: max(options.maxQueuedEvents, 1),
                           allowed: { analytics.get() })
        realtime = RealtimeClient(api: api, session: session, bus: bus, urlSession: urlSession)
        chat = ChatAPI(api: api, session: session)
        engagement = EngagementAPI(api: api, session: session)
        let config = remoteConfig
        let engine = options.conversionValues
            ? ConversionValueEngine(storage: storage, updater: conversionUpdater,
                                    schema: { config.get().skan ?? SkanSchema.bundledDefault },
                                    allowed: { analytics.get() })
            : nil
        conversions = engine
        let user = cachedUser
        purchases = PurchaseObserver(api: api, session: session, storage: storage, source: transactions,
                                     currentUserId: { user.get()?.id },
                                     onTransactions: engine.map { e -> @Sendable ([StoreTransaction]) -> Void in { txs in for t in txs { if let d = t.details { e.transaction(d) } } } })
        let below166 = Self.osBelow16_6
        appleAds = AppleAdsAttribution(api: api, session: session, storage: storage, source: attributionTokens,
                                       mayFetchToken: {
                                           let w0 = engine?.window0
                                           return AppleAdsAttribution.mayFetchToken(conversionValues: engine != nil, osBelow16_6: below166,
                                                                                    lastFine: w0?.fine ?? 0, lastCoarse: w0?.coarse ?? .low)
                                       },
                                       allowed: { analytics.get() })
        attribution = AttributionReporter(api: api, session: session, storage: storage, allowed: { analytics.get() })
        flags = FeatureFlags(api: api, session: session, storage: storage)
        api.reauthenticate = { [weak self] g, rejected in
            guard let self else { throw SnagError.notConfigured }
            return try await self.session.reauthenticate(generation: g, rejected: rejected)
        }
        api.gate.onDisabled = { [weak self] checkAgainIn in
            guard let self else { return }
            var c = self.remoteConfig.get()
            c.enabled = false
            c.nextCheck = self.api.gate.now().addingTimeInterval(checkAgainIn)
            self.apply(c)
        }
        let sid = sessionId
        flags.sessionId = { sid.get() }
        flags.record = { [weak self] name, props in self?.record(name, props) }
        flags.onChange = { values in Snag.notifyFlagListeners(values) }
        levels = LevelTracker(storage: storage) { [weak self] name, props, at in self?.record(name, props, at: at) }
    }

    struct ConfigResponse: Decodable {
        let enabled: Bool
        let checkAgainIn: Double
        let minFlushInterval: Double
        /// Nil when absent or not usable (a bad schema never breaks the kill switch).
        let skan: SkanSchema?
        enum CodingKeys: String, CodingKey {
            case enabled, skan, checkAgainIn = "check_again_in", minFlushInterval = "min_flush_interval_seconds"
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try c.decode(Bool.self, forKey: .enabled)
            checkAgainIn = try c.decode(Double.self, forKey: .checkAgainIn)
            minFlushInterval = try c.decode(Double.self, forKey: .minFlushInterval)
            let schema = (try? c.decodeIfPresent(SkanSchema.self, forKey: .skan)) ?? nil
            skan = schema?.isUsable == true ? schema : nil
        }
    }

    /// First configure on this install: record the install time and id (backend docs/AD_ATTRIBUTION.md §3.2).
    /// `appFirstUsedAt` is when the app itself was first used on this device, when that can be told (see
    /// `appFirstUsedAt()`). An app that was already in use before it shipped Snag is an existing install: its first
    /// `app_opened` is not a `first_open`, and it is not measured as a new install for conversion values.
    static func prepareInstall(_ storage: SnagStorage, now: Date, appFirstUsedAt: Date? = nil) {
        if storage.installTime == nil {
            let usedBefore = appFirstUsedAt.map { now.timeIntervalSince($0) > existingInstallAge } ?? false
            // An earlier SDK version already ran here: the real install time is unknown, so don't measure it.
            if storage.anonymousId != nil || storage.appOpenedBefore || usedBefore { storage.attributionIneligible = true }
            if usedBefore { storage.appOpenedBefore = true }
            storage.installTime = usedBefore ? appFirstUsedAt : now
            storage.installId = UUID().uuidString.lowercased()
        } else if storage.installId == nil {
            storage.installId = UUID().uuidString.lowercased()
        }
    }

    /// An app first used longer ago than this, on the launch Snag first runs, was installed before it had Snag.
    static let existingInstallAge: TimeInterval = 3600

    /// When the app first saved a preference on this device: the creation date of its own preferences file, which
    /// iOS writes on the app's first launches. Nil when there is none (a true first launch, or an app that never
    /// saved a preference), and then the install counts as new, as before.
    static func appFirstUsedAt(bundleId: String? = Bundle.main.bundleIdentifier, fileManager: FileManager = .default) -> Date? {
        guard let bundleId, let library = fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
        let file = library.appendingPathComponent("Preferences/\(bundleId).plist")
        return (try? fileManager.attributesOfItem(atPath: file.path))?[.creationDate] as? Date
    }

    /// Below iOS 16.6 `AAAttribution.attributionToken()` can reset conversion values.
    static let osBelow16_6: Bool = {
        #if os(iOS)
        return !ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 16, minorVersion: 6, patchVersion: 0))
        #else
        return false
        #endif
    }()

    /// Fetch `/sdk/config` when it's due (or always, with `force`). Never throws; a failure keeps the cached config.
    func refreshConfig(force: Bool = false) async {
        let now = api.gate.now()
        if !force {
            if now < remoteConfig.get().nextCheck { return }
            if let r = configRetryAt.get(), now < r { return }
        }
        guard configFetching.update({ v -> Bool in let was = v; v = true; return !was }) else { return }
        defer { configFetching.set(false) }
        do {
            let r: ConfigResponse = try await api.send("GET", ServiceGate.configPath, authenticated: false)
            configRetryAt.set(nil)
            apply(SDKRemoteConfig(enabled: r.enabled, minFlushInterval: max(0, r.minFlushInterval),
                                  nextCheck: api.gate.now().addingTimeInterval(max(60, r.checkAgainIn)),
                                  skan: r.skan ?? remoteConfig.get().skan))
        } catch {
            configRetryAt.set(api.gate.now().addingTimeInterval(300))
            Log.debug("Couldn't fetch Snag config (\(error.localizedDescription)); keeping the last one")
        }
    }

    private func apply(_ config: SDKRemoteConfig) {
        let wasDormant = api.gate.isDormant
        remoteConfig.set(config)
        storage.remoteConfig = config
        api.gate.setDormant(!config.enabled)
        let q = queue, rt = realtime
        Task { await q.setMinFlushInterval(config.minFlushInterval) }
        if !config.enabled {
            if !wasDormant { Log.warning("Snag is paused remotely; the SDK will stay quiet until it's switched back on") }
            Task { await rt.stop() }
        } else if wasDormant {
            Log.info("Snag was switched back on")
            beginAnalyticsSession()
            Task { await q.resetBackoff(); await self.openSession(); await self.startRealtimeIfForeground() }
        }
    }

    func start() {
        // First, before anything touches AdServices or records an event.
        conversions?.registerInstallIfNeeded()
        let q = queue, minFlush = remoteConfig.get().minFlushInterval
        Task { await q.setMinFlushInterval(minFlush) }
        Task { await self.refreshConfig(force: true) }
        if options.observePurchases {
            let p = purchases
            Task { await p.startListening() }
        }
        // Synchronously, so events tracked right after configure() already belong to this session.
        beginAnalyticsSession()
        levels.recoverKilled()
        Task {
            await session.onSession { [weak self] r, afterReset, g in self?.sessionChanged(r, afterReset: afterReset, generation: g) }
            await openSession()
            await self.startRealtimeIfForeground()
        }
        // Keep the unread badge current from realtime traffic.
        bus.subscribe(identified: { [weak self] e, g in
            guard let self else { return }
            switch e {
            case .conversationUpdated, .connected: Task { await self.refreshUnread() }
            case .inAppMessage(let raw):
                // Sent to the user whose connection delivered it: after a logout or user switch it is not shown.
                if let m = SnagInAppMessage(raw) {
                    Task { @MainActor in
                        if let g, g != self.api.generation { return }
                        self.inApp.receive([m])
                    }
                }
            default: break
            }
        })
        let interval = max(options.flushInterval.isFinite ? options.flushInterval : 30, 1)
        flushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard let self else { return }
                await self.refreshConfig()
                await self.queue.flush()
            }
        }
        #if canImport(UIKit)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.foreground.set(false)
            self.levels.pause(.background)
            MainActor.assumeIsolated { self.flushInBackground() }
            // Disconnect so the server sees the user offline and sends replies as push notifications.
            Task { await self.realtime.stop() }
        })
        observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.enterForeground()
        })
        #endif
    }

    func enterForeground() {
        foreground.set(true)
        levels.resume(.background)
        Task { await self.refreshConfig() }
        func recent(_ date: Date?) -> Bool { date.map { Date().timeIntervalSince($0) < 30 * 60 } ?? false }
        if recent(lastOpen.get()) {
            Task { await self.flags.refreshIfDue() }
            Task { await self.startRealtimeIfForeground(); await self.inApp.refresh() }
            return
        }
        // Re-open the session after a long background stint: counts a session and refreshes unread state.
        // Apps with scenes (SwiftUI) also get this notification during launch, while the launch's own session is
        // still opening, and a launch without network never opened one: neither is a second session.
        if !recent(analyticsStartedAt.get()) { beginAnalyticsSession() }
        Task { await self.openSession(); await self.startRealtimeIfForeground() }
    }

    func startRealtimeIfForeground() async {
        #if canImport(UIKit)
        let active = await MainActor.run { UIApplication.shared.applicationState != .background }
        guard active, foreground.get() else { return }
        #endif
        await realtime.start()
    }

    private let unreadRefreshing = Locked(false)
    func refreshUnread() async {
        guard unreadRefreshing.update({ v -> Bool in let was = v; v = true; return !was }) else { return }
        defer { unreadRefreshing.set(false) }
        let g = api.generation
        guard let list = try? await chat.conversations(), api.generation == g else { return }
        setUnread(list.reduce(0) { $0 + $1.unreadCount })
    }

    func shutdown() {
        api.gate.retire()
        flushTask?.cancel()
        let rt = realtime
        Task { await rt.stop() }
        let p = purchases
        Task { await p.stopListening() }
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    /// Queue an event with this session's context. Cheap; never blocks.
    func record(_ name: String, _ properties: [String: JSONValue], at date: Date = Date(),
                adRevenue: (value: Double, currency: String)? = nil) {
        guard analyticsOn.get() else { return }
        let ctx = EventContext(appVersion: appVersion, sessionId: sessionId.get())
        // The owner is whoever is signed in when track() is called, not when the event reaches the queue.
        let owner = storage.anonymousId
        let props = JSONValue.sanitized(properties, what: "Event '\(name)'")
        queue.submit(name, properties: props, at: date, context: ctx, owner: owner)
        if let ad = adRevenue { conversions?.adImpression(name, value: ad.value, currency: ad.currency) }
        else { conversions?.signal(name, at: date) }
    }

    /// New analytics session, and `app_opened` when auto-capture is on.
    func beginAnalyticsSession() {
        sessionId.set(UUID().uuidString.lowercased())
        analyticsStartedAt.set(Date())
        paywallShownAt.set([:])
        openRecorded.set(false)
        recordAppOpened()
    }

    /// `app_opened` for the current analytics session, when auto-capture and analytics are on.
    private func recordAppOpened() {
        guard options.autoCapture, analyticsOn.get(), !openRecorded.get() else { return }
        openRecorded.set(true)
        let first = !storage.appOpenedBefore
        storage.appOpenedBefore = true
        record("app_opened", ["first_open": .bool(first)])
    }

    func openSession() async {
        do {
            try await session.open(traits: nil)
            lastOpen.set(Date())
            let flags = self.flags
            Task { _ = try? await flags.refresh() }
            if let token = storage.pushToken { await registerPush(token) }
            await queue.flush()
            await MainActor.run { InAppPresenterInstaller.install(on: self) }
            await inApp.refresh()
            if options.collectAppleAdsAttribution {
                let ads = appleAds
                Task.detached(priority: .utility) { await ads.reportIfNeeded() }
            }
            // Attribution payloads a previous launch (or session) couldn't send.
            let attribution = self.attribution
            Task.detached(priority: .utility) { await attribution.sendPending() }
        } catch {
            Log.warning("Couldn't open a Snag session; will retry on the next call:", error: error)
        }
    }

    /// The network half of logout; `retireIdentity()` already changed the local identity.
    func logout(previousToken: String?) async throws {
        if let previousToken { await detachPush(token: previousToken) }
        await queue.flush() // the old user's events go out with their own token
        do { _ = try await session.openAfterReset() } catch {
            if !(error is IdentityChanged) { pushOwed.set(true) }
            throw error
        }
        lastOpen.set(Date())
        await realtime.stop()
        await startRealtimeIfForeground()
        if let token = storage.pushToken { await registerPush(token) }
    }

    /// The user's analytics and ads choice. Off: no events, attribution, ad revenue or conversion values, and
    /// whatever was still waiting to be sent is deleted. Support, messages, offers and flags are not affected.
    func setAnalyticsEnabled(_ enabled: Bool) {
        storage.analyticsChoice = enabled
        let was = analyticsOn.get()
        analyticsOn.set(enabled)
        guard was != enabled else { return }
        if enabled {
            Log.info("Analytics switched on")
            // This launch counts from now: its app_opened, then what waited for consent.
            recordAppOpened()
            conversions?.registerInstallIfNeeded()
            if sessionOpened.get() {
                if options.collectAppleAdsAttribution {
                    let ads = appleAds
                    Task.detached(priority: .utility) { await ads.reportIfNeeded() }
                }
            }
        } else {
            Log.info("Analytics switched off")
            let q = queue
            let owners = [storage.anonymousId] + storage.retiredIdentities.map { Optional($0.anonymousId) }
            // Signed-out users' tokens were kept only to send their events: with those gone, the tokens go too.
            Task { for o in owners { await q.clear(owner: o) }; await q.discardWhileOff() }
        }
        SnagAdsBridge.emit(.analyticsChoiceChanged)
    }

    /// Erase on the server first; only then forget the user here, so a failed call leaves everything as it was.
    /// The DELETE goes out with the token of the identity that called `deleteUser()` (`generation`, `calledAs`,
    /// `saved`), never with whoever is current when this runs.
    func deleteUser(generation g: Int, anonymousId calledAs: String?, token saved: String?) async throws {
        var erased = calledAs
        var token = saved
        if api.generation == g {
            // Still the current user: use (or open) their session, and keep it only if it's still theirs.
            let t = try await session.ready()
            if api.generation == g { token = t; erased = erased ?? storage.anonymousId }
        }
        guard let asUser = token else { throw IdentityChanged() }
        do { let _: Empty = try await api.send("DELETE", "sdk/user/delete", token: asUser) } catch SnagError.api(401, _, _) {
            // An expired token is renewed for this same identity only; reauthenticate() refuses a newer one.
            let renewed = try await session.reauthenticate(generation: g, rejected: asUser)
            let _: Empty = try await api.send("DELETE", "sdk/user/delete", token: renewed)
        }
        await queue.clear(owner: erased)
        // Signed out or switched since the call: that identity change stands, only the erased user is cleaned up.
        let stillCurrent = api.generation == g
        if stillCurrent { retireIdentity() }
        if let erased { // erased, not just signed out: nothing is left to send with the old token
            storage.retiredIdentities.removeAll { $0.anonymousId == erased }
            storage.setUserToken(nil, for: erased)
        }
        guard stillCurrent else { return }
        defer {
            flags.endUserChange()
            Task { _ = try? await flags.refresh() }
        }
        do { _ = try await session.openAfterReset() } catch {
            if !(error is IdentityChanged) { pushOwed.set(true) }
            throw error
        }
        lastOpen.set(Date())
        await startRealtimeIfForeground()
        if let token = storage.pushToken { await registerPush(token) }
    }

    /// Stop pushes to a previous user. Best effort: registering the token for the next session moves it anyway
    /// (the server detaches a push token from any other device).
    func detachPush(token: String) async {
        do { let _: Empty = try await api.send("DELETE", "sdk/push-token", token: token) }
        catch { Log.info("Couldn't detach push from the previous user (\(error.localizedDescription)); the next registration will") }
    }

    /// Logout or a user switch, synchronously: new generation (late responses for the old user are discarded), a
    /// new anonymous id, and no trace of the old user in memory. Returns the old token, for detaching push.
    @discardableResult
    func retireIdentity() -> String? {
        let old = storage.anonymousId.flatMap { storage.userToken(for: $0) } ?? api.userToken
        flags.beginUserChange()
        api.newIdentity { storage.retireIdentity() }
        levels.reset()
        cachedUser.set(nil)
        setUnread(0)
        sessionOpened.set(false)
        let rt = realtime
        Task { await rt.stop() }
        NotificationCenter.default.post(name: Self.identityRetired, object: self)
        let clearInApp: @MainActor @Sendable () -> Void = { [weak self] in self?._inApp?.userChanged() }
        if Thread.isMainThread { MainActor.assumeIsolated { clearInApp() } } else { Task { @MainActor in clearInApp() } }
        return old
    }

    static let identityRetired = Notification.Name("cx.snag.identityRetired")

    /// Identity calls (identify, logout, setTraits) run one at a time, in the order they were made.
    private let identityChain = Locked<Task<Void, Never>?>(nil)
    func serially<T: Sendable>(_ completion: (@MainActor @Sendable (Result<T, Error>) -> Void)?,
                               _ body: @escaping @Sendable (SnagCore) async throws -> T) {
        identityChain.update { prev in
            let before = prev
            prev = Task {
                await before?.value
                let result: Result<T, Error>
                do { result = .success(try await body(self)) } catch {
                    Log.warning("A Snag call failed:", error: error)
                    result = .failure(error)
                }
                await MainActor.run { completion?(result) }
            }
        }
    }

    /// setTraits succeeded: keep `Snag.currentUser` in step, unless the identity changed meanwhile.
    func userUpdated(_ u: SnagUser, generation g: Int) {
        guard api.generation == g else { return }
        let prev = cachedUser.update { v -> SnagUser? in let p = v; v = u; return p }
        if prev != u {
            let cb = onUserChange.get()
            Task { @MainActor in cb?(u) }
        }
    }

    private struct PushTokenBody: Encodable {
        let push_token: String
        let provider = "apns"
        let apns_sandbox: Bool
    }

    /// Returns false when the token couldn't be registered.
    @discardableResult
    func registerPush(_ hex: String) async -> Bool {
        storage.pushToken = hex
        do {
            try await session.ready()
            try await api.sendVoid("PUT", "sdk/push-token",
                                   body: PushTokenBody(push_token: hex, apns_sandbox: options.apnsSandbox ?? PushEnvironment.isSandbox()))
            Log.info("Registered APNs token")
            return true
        } catch {
            Log.warning("Push token registration failed:", error: error)
            return false
        }
    }

    /// A logout or user switch that couldn't open its new session (offline) never registered the push token for
    /// the new identity, so the server may still hold it for the previous user. It's registered when the next
    /// session opens, whoever opens it, which moves it away from that user.
    let pushOwed = Locked(false)

    private func registerOwedPush() {
        guard pushOwed.update({ v -> Bool in let was = v; v = false; return was }) else { return }
        guard let token = storage.pushToken else { return }
        Task { if !(await self.registerPush(token)) { self.pushOwed.set(true) } }
    }

    func reportOpened(deliveryId: String) async {
        do {
            try await session.ready()
            try await api.sendVoid("POST", "sdk/deliveries/\(deliveryId.pathSegment)/opened")
        } catch {
            Log.info("Couldn't report push open: \(error.localizedDescription)")
        }
    }

    func setUnread(_ n: Int) {
        let changed = unread.update { v -> Bool in let c = v != n; v = n; return c }
        guard changed else { return }
        let cb = onUnreadChange.get()
        Task { @MainActor in cb?(n) }
    }

    static let sessionChanged = Notification.Name("cx.snag.sessionChanged")

    private func sessionChanged(_ r: SessionResponse, afterReset: Bool, generation: Int) {
        guard api.generation == generation else { return } // a late response for a previous user
        let prev = cachedUser.get()
        cachedUser.set(r.user)
        remoteSettings.set(SnagRemoteSettings(raw: r.settings))
        NotificationCenter.default.post(name: Self.sessionChanged, object: self)
        sessionOpened.set(true)
        SnagAdsBridge.emit(.sessionOpened)
        setUnread(r.unreadCount)
        // Not the session logout or a user switch opens itself: that path registers the token as its next step.
        if !afterReset { registerOwedPush() }
        // Launch, foreground re-open, identify and re-auth: link the user's App Store entitlements to them. Not the
        // anonymous session that logout (or a user switch) opens: re-linking would move the signed-in user's
        // subscription onto an anonymous profile and make them look churned. Transaction.updates still report, so
        // a purchase made while anonymous links to the anonymous user.
        if options.observePurchases && !afterReset {
            let p = purchases
            Task { await p.sync() }
        }
        if prev != r.user {
            let cb = onUserChange.get()
            let user = r.user
            Task { @MainActor in cb?(user) }
        }
    }

    /// Keeps the app alive briefly after backgrounding so queued events go out.
    @MainActor private func flushInBackground() {
        #if canImport(UIKit)
        let task = Locked(UIBackgroundTaskIdentifier.invalid)
        let end: @MainActor @Sendable () -> Void = {
            let id = task.update { t -> UIBackgroundTaskIdentifier in let v = t; t = .invalid; return v }
            if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
        }
        task.set(UIApplication.shared.beginBackgroundTask(withName: "snag.flush") { MainActor.assumeIsolated { end() } })
        let queue = self.queue
        Task {
            await queue.flush()
            end()
        }
        #endif
    }
}
