import Foundation

/// What the conversion-value engine needs from a StoreKit 2 transaction, extracted so the mapping is testable
/// without StoreKit.
struct TransactionDetails: Sendable, Equatable {
    enum Kind: String, Sendable { case autoRenewable, nonRenewable, consumable, nonConsumable, unknown }

    let id: String
    let originalId: String
    let kind: Kind
    let purchaseDate: Date
    let revoked: Bool
    /// The transaction used an introductory offer (`offer?.type == .introductory`, earlier `offerType`).
    let introductoryOffer: Bool
    /// Price paid, in `currency`. Nil when StoreKit doesn't say.
    let price: Decimal?
    /// ISO 4217 code. Nil when StoreKit doesn't say.
    let currency: String?
}

/// A StoreKit transaction as an engine signal (backend docs/AD_ATTRIBUTION.md §1).
struct StoreKitSignal: Equatable, Sendable {
    static let trialStarted = "trial_started"
    static let initialPurchase = "initial_purchase"
    static let renewal = "renewal"

    let name: String
    /// In `currency`; 0 when unknown.
    let revenue: Double
    let currency: String?

    /// Nil for revoked transactions, transactions bought before this install, and free non-trial transactions.
    static func make(_ t: TransactionDetails, installTime: Date) -> StoreKitSignal? {
        if t.revoked || t.purchaseDate < installTime { return nil }
        let price = t.price.map { NSDecimalNumber(decimal: $0).doubleValue }
        // Revenue counts only when both price and currency are known.
        let revenue = (price != nil && t.currency != nil) ? price! : 0
        if t.introductoryOffer && (price ?? 0) == 0 {
            return StoreKitSignal(name: trialStarted, revenue: 0, currency: t.currency)
        }
        if let price, price == 0 { return nil } // free, not a trial: nothing to count
        switch t.kind {
        case .autoRenewable:
            // The first transaction of an originalID chain is the initial purchase; later paid ones (including the
            // first charge after a free trial) are renewals.
            let name = t.id == t.originalId ? initialPurchase : renewal
            return StoreKitSignal(name: name, revenue: revenue, currency: t.currency)
        case .nonRenewable, .consumable, .nonConsumable, .unknown:
            return StoreKitSignal(name: initialPurchase, revenue: revenue, currency: t.currency)
        }
    }
}
