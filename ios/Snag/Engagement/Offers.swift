import Foundation
import StoreKit

/// Everything needed to buy a retention offer: the offer and, for promotional offers, Apple's signature.
public struct SnagOfferPurchase: Sendable {
    public let offer: SnagOffer
    /// nil when the offer has no iOS promotional offer id (a plain product purchase).
    public let signature: SnagOfferSignature?
    public let appAccountToken: UUID?
}

extension Snag {
    /// Buy offers through your own purchase stack instead of Snag's StoreKit 2 call. Return true when the purchase
    /// completed. RevenueCat example:
    /// ```swift
    /// Snag.purchaseHandler = { p in
    ///     let product = try await Purchases.shared.products([p.offer.productId]).first!
    ///     let discount = product.discounts.first { $0.offerIdentifier == p.offer.iosOfferId }!
    ///     let promo = try await Purchases.shared.promotionalOffer(forProductDiscount: discount, product: product)
    ///     let result = try await Purchases.shared.purchase(product: product, promotionalOffer: promo)
    ///     return !result.userCancelled
    /// }
    /// ```
    /// Leave it nil if your app finishes StoreKit transactions itself or doesn't use a purchases SDK.
    public static var purchaseHandler: (@Sendable (SnagOfferPurchase) async throws -> Bool)? {
        get { purchaseBox.get() }
        set { purchaseBox.set(newValue) }
    }
    static let purchaseBox = Locked<(@Sendable (SnagOfferPurchase) async throws -> Bool)?>(nil)

    /// Redeems an offer (by id or key): signs it with your App Store Connect key on the Snag backend, runs the
    /// purchase, and records `offer_redeemed`. Completes with true if the user bought it, false if they cancelled.
    /// `appAccountToken` defaults to ``Snag/appAccountToken`` (the current Snag user's).
    public static func redeemOffer(_ offerIdOrKey: String, appAccountToken: UUID? = nil,
                                   completion: (@MainActor @Sendable (Result<Bool, Error>) -> Void)? = nil) {
        guard let c = current else {
            Task { @MainActor in completion?(.failure(SnagError.notConfigured)) }
            return
        }
        Task {
            let result: Result<Bool, Error>
            do {
                let offer = try await c.engagement.offer(offerIdOrKey)
                result = .success(try await c.redeem(offer, appAccountToken: appAccountToken))
            } catch { result = .failure(error) }
            await MainActor.run { completion?(result) }
        }
    }
}

extension SnagCore {
    func redeem(_ offer: SnagOffer, appAccountToken: UUID?) async throws -> Bool {
        guard !offer.productId.isEmpty else { throw SnagError.api(status: 400, code: "offer_incomplete", message: "The offer has no product id") }
        // Default to the Snag user's token so the signature and the App Store purchase both link to this user.
        if appAccountToken == nil { _ = try? await session.ready() }
        let appAccountToken = appAccountToken ?? cachedUser.get()?.appAccountToken
        let signature = offer.iosOfferId.isEmpty ? nil
            : try await engagement.signature(offerId: offer.id.isEmpty ? offer.key : offer.id, appAccountToken: appAccountToken)
        let purchase = SnagOfferPurchase(offer: offer, signature: signature, appAccountToken: appAccountToken)
        let bought: Bool
        var transaction: StoreTransaction?
        if let handler = Snag.purchaseHandler {
            bought = try await handler(purchase)
        } else {
            transaction = try await StoreKitPurchaser.purchase(purchase)
            bought = transaction != nil
        }
        if bought {
            Snag.track("offer_purchase_completed", properties: ["offer_key": .string(offer.key), "product_id": .string(offer.productId)])
            try? await engagement.redeemed(offerId: offer.id.isEmpty ? offer.key : offer.id)
            let p = purchases
            if let transaction {
                // The user just bought it here: report it as theirs now (Transaction.updates doesn't include it).
                Task { await p.reportExplicitly([transaction]) }
            } else if options.observePurchases {
                Task { await p.sync() } // the app's handler bought it: link it now rather than at the next session
            }
        }
        return bought
    }
}

enum StoreKitPurchaser {
    /// The verified transaction, or nil if the user cancelled or it's pending (Ask to Buy).
    static func purchase(_ p: SnagOfferPurchase) async throws -> StoreTransaction? {
        guard let product = try await Product.products(for: [p.offer.productId]).first else {
            throw SnagError.api(status: 404, code: "product_not_found",
                                message: "App Store product \(p.offer.productId) wasn't found. Check the product id and your StoreKit configuration.")
        }
        var options: Set<Product.PurchaseOption> = []
        if let s = p.signature {
            guard let sig = Data(base64Encoded: s.signature) else { throw SnagError.decoding("Invalid offer signature") }
            options.insert(.promotionalOffer(offerID: s.offerId, keyID: s.keyId, nonce: s.nonce, signature: sig, timestamp: s.timestamp))
        }
        if let token = p.appAccountToken { options.insert(.appAccountToken(token)) }
        let result: Product.PurchaseResult
        do {
            result = try await product.purchase(options: options)
        } catch where p.signature != nil {
            // StoreKit reports ineligibility vaguely ("unknown"), so say what usually causes it.
            throw SnagError.api(status: 400, code: "offer_purchase_failed",
                                message: "\(error.localizedDescription). Promotional offers only work for current or lapsed subscribers of this subscription group, and need a valid signing key for the app's bundle id.")
        }
        switch result {
        case .success(let verification):
            guard case .verified(let transaction) = verification else {
                throw SnagError.api(status: 400, code: "unverified_transaction", message: "The App Store transaction couldn't be verified")
            }
            // Snag made this purchase itself (no handler was set), so it finishes it. The subscription is a
            // standard App Store entitlement your app sees through Transaction.currentEntitlements.
            await transaction.finish()
            return StoreKitTransactionSource.map(verification)
        case .userCancelled, .pending:
            return nil
        @unknown default:
            return nil
        }
    }
}
