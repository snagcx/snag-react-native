import Foundation
import StoreKit

/// One App Store transaction to report: its id and the signed JWS (`VerificationResult.jwsRepresentation`).
struct StoreTransaction: Sendable, Equatable {
    let transactionId: String
    let jws: String
    /// For the conversion-value engine (nil in tests that don't care).
    var details: TransactionDetails? = nil
}

/// Where transactions come from. StoreKit in apps; a fake in tests (StoreKit can't run on the test host).
protocol TransactionSource: Sendable {
    /// The user's current entitlements (`Transaction.currentEntitlements`), verified or not.
    func currentEntitlements() async -> [StoreTransaction]
    /// New and updated transactions (`Transaction.updates`). Ends when the consumer stops iterating.
    func updates() -> AsyncStream<StoreTransaction>
}

struct StoreKitTransactionSource: TransactionSource {
    func currentEntitlements() async -> [StoreTransaction] {
        var out: [StoreTransaction] = []
        for await result in Transaction.currentEntitlements { out.append(Self.map(result)) }
        return out
    }

    func updates() -> AsyncStream<StoreTransaction> {
        AsyncStream { continuation in
            let task = Task {
                for await result in Transaction.updates {
                    if Task.isCancelled { break }
                    continuation.yield(Self.map(result))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The server verifies the JWS, so unverified results are reported too. Their details stay nil: nothing checks
    /// them on the device, so a transaction StoreKit couldn't verify never moves the conversion value. Never
    /// `finish()`ed here: the app (or its purchases SDK) owns that. The one exception is `redeemOffer` without a
    /// `purchaseHandler` (Offers.swift).
    static func map(_ r: VerificationResult<Transaction>) -> StoreTransaction {
        let t = r.unsafePayloadValue
        return StoreTransaction(transactionId: String(t.id), jws: r.jwsRepresentation, details: verified(r).map(details))
    }

    /// The payload, only when StoreKit verified its signature.
    static func verified<T>(_ r: VerificationResult<T>) -> T? {
        if case .verified(let payload) = r { return payload }
        return nil
    }

    static func details(_ t: Transaction) -> TransactionDetails {
        let kind: TransactionDetails.Kind
        switch t.productType {
        case .autoRenewable: kind = .autoRenewable
        case .nonRenewable: kind = .nonRenewable
        case .consumable: kind = .consumable
        case .nonConsumable: kind = .nonConsumable
        default: kind = .unknown
        }
        let intro: Bool
        if #available(iOS 17.2, macOS 14.2, *) { intro = t.offer?.type == .introductory } else { intro = Legacy.isIntroductory(t) }
        let currency: String?
        if #available(iOS 16, macOS 13, *) { currency = t.currency?.identifier } else { currency = Legacy.currencyCode(t) }
        return TransactionDetails(id: String(t.id), originalId: String(t.originalID), kind: kind, purchaseDate: t.purchaseDate,
                                  revoked: t.revocationDate != nil, introductoryOffer: intro, price: t.price,
                                  currency: currency)
    }

    /// Pre-iOS 17.2 / 16 accessors. Marked deprecated so the compiler doesn't warn about the deprecated APIs inside.
    private enum Legacy {
        @available(iOS, deprecated: 17.2) @available(macOS, deprecated: 14.2)
        static func isIntroductory(_ t: Transaction) -> Bool { t.offerType == .introductory }
        @available(iOS, deprecated: 16) @available(macOS, deprecated: 13)
        static func currencyCode(_ t: Transaction) -> String? { t.currencyCode }
    }
}

private struct PurchaseBody: Encodable {
    let store = "app_store"
    let signed_transaction: String
    /// The app reported it (bought or restored just now). Automatic syncs never move a purchase from a signed-in user
    /// to an anonymous one; explicit reports can (backend docs/PURCHASE_OWNERSHIP.md).
    let explicit: Bool
}

/// Reports App Store transactions to `POST /v1/sdk/purchases` so the backend links them to the Snag user.
/// Dedupes on `"<snag user id>:<transaction id>"` (persisted), so a user switch re-links purchases.
/// Entirely best-effort: failures are logged, never surfaced.
actor PurchaseObserver {
    static let maxReportedKeys = 200

    private let api: APIClient
    private let session: SessionManager
    private let storage: SnagStorage
    private let source: TransactionSource
    private let currentUserId: @Sendable () -> String?
    /// Every transaction seen (updates and entitlement passes), before the session gate: feeds the conversion-value
    /// engine, which needs no session.
    private let onTransactions: (@Sendable ([StoreTransaction]) -> Void)?
    private var inFlight: Set<String> = []
    private var listener: Task<Void, Never>?

    init(api: APIClient, session: SessionManager, storage: SnagStorage, source: TransactionSource,
         currentUserId: @escaping @Sendable () -> String?,
         onTransactions: (@Sendable ([StoreTransaction]) -> Void)? = nil) {
        self.onTransactions = onTransactions
        self.api = api
        self.session = session
        self.storage = storage
        self.source = source
        self.currentUserId = currentUserId
    }

    /// Starts the long-lived `Transaction.updates` listener (idempotent).
    func startListening() {
        guard listener == nil else { return }
        let stream = source.updates()
        listener = Task { [weak self] in
            for await t in stream {
                guard let self, !Task.isCancelled else { return }
                await self.observed([t])
                await self.report([t])
            }
        }
    }

    func stopListening() {
        listener?.cancel()
        listener = nil
    }

    /// Reports every current entitlement not yet reported for the current user.
    func sync() async {
        let entitlements = await source.currentEntitlements()
        guard !entitlements.isEmpty else { return }
        observed(entitlements)
        await report(entitlements)
    }

    private func observed(_ transactions: [StoreTransaction]) { onTransactions?(transactions) }

    /// A purchase the app reported itself: feeds the conversion-value engine too, and is sent even if already reported.
    func reportExplicitly(_ transactions: [StoreTransaction]) async -> Bool {
        observed(transactions)
        return await report(transactions, explicit: true)
    }

    /// Reports the user's entitlements as an explicit restore: sent even if already reported.
    func restore() async -> Bool {
        let entitlements = await source.currentEntitlements()
        observed(entitlements)
        return await report(entitlements, explicit: true)
    }

    /// Returns false if any transaction couldn't be reported (it's retried on the next sync).
    @discardableResult
    func report(_ transactions: [StoreTransaction], explicit: Bool = false) async -> Bool {
        do { try await session.ready() } catch {
            Log.info("Purchase sync skipped: no session (\(error.localizedDescription))")
            return false
        }
        guard let userId = currentUserId() else { return false }
        var ok = true
        for t in transactions {
            // A user switch mid-sync: the next session's sync covers the rest under the new user.
            guard currentUserId() == userId else { return false }
            let key = "\(userId):\(t.transactionId)"
            guard !inFlight.contains(key), explicit || !storage.reportedPurchases.contains(key) else { continue }
            inFlight.insert(key)
            defer { inFlight.remove(key) }
            do {
                try await api.sendVoid("POST", "sdk/purchases", body: PurchaseBody(signed_transaction: t.jws, explicit: explicit))
                markReported(key)
                Log.debug("Reported App Store transaction \(t.transactionId)")
            } catch let SnagError.api(status, code, message) where Self.isPermanent(status: status, code: code) {
                // Retrying won't help (bad payload, signature, wrong app): don't send it again.
                markReported(key)
                Log.warning("Snag rejected App Store transaction \(t.transactionId): \(status) \(code)", serverMessage: message)
            } catch {
                ok = false
                Log.info("Couldn't report App Store transaction \(t.transactionId), will retry: \(error.localizedDescription)")
            }
        }
        return ok
    }

    /// 4xx is permanent, except timeouts, rate limits and an unrecoverable user token (those retry next sync).
    static func isPermanent(status: Int, code: String) -> Bool {
        guard (400..<500).contains(status) else { return false }
        if status == 408 || status == 429 { return false }
        if status == 401 && code == "not_authenticated" { return false }
        return true
    }

    private func markReported(_ key: String) {
        var keys = storage.reportedPurchases.filter { $0 != key }
        keys.append(key)
        if keys.count > Self.maxReportedKeys { keys.removeFirst(keys.count - Self.maxReportedKeys) }
        storage.reportedPurchases = keys
    }
}

extension Snag {
    /// The StoreKit `appAccountToken` for the current Snag user (nil until a session opens). Pass it when you
    /// buy so the App Store links the purchase to this user:
    /// ```swift
    /// try await product.purchase(options: [.appAccountToken(Snag.appAccountToken!)])
    /// ```
    /// `redeemOffer` uses it automatically.
    public static var appAccountToken: UUID? { current?.cachedUser.get()?.appAccountToken }

    /// Reports the user's current App Store entitlements to Snag now. Snag already does this on launch, foreground
    /// re-open and `identify` (when `SnagOptions.observePurchases` is on); call it after a purchase made outside
    /// StoreKit's update stream if you want Snag to see it immediately. Already-reported purchases are skipped.
    /// Failures are logged, not reported: the completion only fails when Snag isn't configured.
    public static func syncPurchases(completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil) {
        syncPurchases(restore: false, completion: completion)
    }

    /// With `restore: true` (your "Restore purchases" button, after `AppStore.sync()`), the purchases are reported as
    /// the current user's even if they were linked to another account; automatic syncs never move a purchase from a
    /// signed-in user to an anonymous one. The completion fails if some couldn't be reported.
    public static func syncPurchases(restore: Bool, completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil) {
        guard restore else { return syncAutomatically(completion: completion) }
        guard let c = current else {
            Task { @MainActor in completion?(.failure(SnagError.notConfigured)) }
            return
        }
        Task {
            let ok = await c.purchases.restore()
            await MainActor.run {
                completion?(ok ? .success(()) : .failure(SnagError.network("Some purchases couldn't be reported yet")))
            }
        }
    }

    /// Reports a purchase your app just made, so Snag links it to the current user right away (StoreKit's update
    /// stream doesn't include purchases made with `Product.purchase()`). Pass the result's verification:
    /// ```swift
    /// if case .success(let verification) = try await product.purchase(options: [.appAccountToken(Snag.appAccountToken!)]) {
    ///     Snag.report(transaction: verification)
    ///     // …unlock, then: await transaction.finish()
    /// }
    /// ```
    /// Snag never calls `finish()`; your app does. The completion fails if it couldn't be reported (it's retried
    /// on the next sync).
    public static func report(transaction: VerificationResult<Transaction>,
                              completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil) {
        guard let c = current else {
            Task { @MainActor in completion?(.failure(SnagError.notConfigured)) }
            return
        }
        let t = StoreKitTransactionSource.map(transaction)
        Task {
            let ok = await c.purchases.reportExplicitly([t])
            await MainActor.run {
                completion?(ok ? .success(()) : .failure(SnagError.network("The purchase couldn't be reported yet; Snag retries on the next sync")))
            }
        }
    }

    private static func syncAutomatically(completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)?) {
        guard let c = current else {
            Log.error(SnagError.notConfigured.localizedDescription)
            Task { @MainActor in completion?(.failure(SnagError.notConfigured)) }
            return
        }
        Task {
            await c.purchases.sync()
            await MainActor.run { completion?(.success(())) }
        }
    }
}
