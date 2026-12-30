import Foundation
#if canImport(AdServices)
import AdServices
#endif

/// Where the AdServices attribution token comes from. Tests inject a stub.
protocol AttributionTokenSource: Sendable {
    /// `AAAttribution.attributionToken()`. Throws where unsupported (simulator, macOS test host).
    func token() throws -> String
}

struct AdServicesTokenSource: AttributionTokenSource {
    struct Unavailable: Error {}
    func token() throws -> String {
        #if canImport(AdServices) && os(iOS)
        return try AAAttribution.attributionToken()
        #else
        throw Unavailable()
        #endif
    }
}

/// Sends the install's Apple Ads attribution token to Snag once, so Snag can tell which campaign and keyword (if any)
/// brought this user. Runs after the session opens, off the main thread; never blocks app start. Until the server has
/// accepted a token it tries again on each launch, for up to a week after the first try. Needs no ATT prompt.
actor AppleAdsAttribution {
    static let path = "sdk/apple-ads/attribution-token"
    static let giveUpAfter: TimeInterval = 7 * 24 * 3600

    private let api: APIClient
    private let session: SessionManager
    private let storage: SnagStorage
    private let source: AttributionTokenSource
    private let now: @Sendable () -> Date
    /// The SKAN conflict gate (see `mayFetchToken`), checked right before each token fetch.
    private let mayFetch: @Sendable () -> Bool
    /// False while the user has analytics switched off: the token isn't fetched, and that isn't counted as a try.
    private let allowed: @Sendable () -> Bool
    private var triedThisLaunch = false

    init(api: APIClient, session: SessionManager, storage: SnagStorage, source: AttributionTokenSource,
         now: @escaping @Sendable () -> Date = { Date() }, mayFetchToken: @escaping @Sendable () -> Bool = { true },
         allowed: @escaping @Sendable () -> Bool = { true }) {
        self.api = api; self.session = session; self.storage = storage; self.source = source; self.now = now
        self.mayFetch = mayFetchToken
        self.allowed = allowed
    }

    /// Below iOS 16.6 `AAAttribution.attributionToken()` can reset SKAN conversion values (backend
    /// docs/AD_ATTRIBUTION.md §3.3). While Snag sets conversion values there, only fetch the token while nothing above
    /// the install registration (fine 0, coarse low) has been set; once something higher is set, stop for good.
    static func mayFetchToken(conversionValues: Bool, osBelow16_6: Bool, lastFine: Int, lastCoarse: CoarseValue) -> Bool {
        guard conversionValues, osBelow16_6 else { return true }
        return lastFine == 0 && lastCoarse == .low
    }

    private struct Body: Encodable { let token: String }

    func reportIfNeeded() async {
        guard allowed(), !triedThisLaunch, !storage.appleAdsTokenSent else { return }
        triedThisLaunch = true
        let first = storage.appleAdsFirstTry ?? now()
        if storage.appleAdsFirstTry == nil { storage.appleAdsFirstTry = first }
        guard now().timeIntervalSince(first) < Self.giveUpAfter else { return }
        guard mayFetch() else {
            Log.debug("Skipping the Apple Ads token: it could reset conversion values on this iOS version")
            return
        }
        let src = source
        // attributionToken() is synchronous and can take a moment; keep it off whatever thread called us.
        let token: String
        do { token = try await Task.detached(priority: .utility) { try src.token() }.value }
        catch {
            Log.debug("No Apple Ads attribution token (\(error)); will try again next launch")
            return
        }
        do {
            try await session.ready()
            try await api.sendVoid("POST", Self.path, body: Body(token: token))
            storage.appleAdsTokenSent = true
            Log.debug("Sent Apple Ads attribution token")
        } catch {
            Log.info("Couldn't send the Apple Ads attribution token: \(error.localizedDescription). Will retry next launch.")
        }
    }
}
