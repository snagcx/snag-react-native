import Foundation

/// How exact an ad network's reported impression value is (AdMob's `GADAdValuePrecision`).
public enum AdRevenuePrecision: String, Sendable {
    case estimated, publisherProvided = "publisher_provided", precise, unknown

    /// Maps AdMob's raw `GADAdValuePrecision` (0 unknown, 1 estimated, 2 publisher provided, 3 precise).
    public init(adMobRawValue: Int) {
        switch adMobRawValue {
        case 1: self = .estimated
        case 2: self = .publisherProvided
        case 3: self = .precise
        default: self = .unknown
        }
    }
}

extension Snag {
    /// Reports what one ad impression earned, so Snag shows ad revenue next to subscriptions and in-app purchases
    /// (totals, each user's lifetime value, revenue by acquisition source). Call it from the ad's paid event handler.
    /// Impressions are queued with your events, so this is cheap and works offline. Values are sent as exact
    /// decimals: a fraction of a cent is kept, not rounded away.
    ///
    /// ```swift
    /// rewardedAd.paidEventHandler = { adValue in
    ///     Snag.trackAdRevenue(adValue.value, currency: adValue.currencyCode,
    ///                         precision: adValue.precision.rawValue, format: "rewarded",
    ///                         adUnitId: rewardedAd.adUnitID, placement: "extra_life")
    /// }
    /// ```
    public static func trackAdRevenue(value: Decimal, currency: String, precision: AdRevenuePrecision = .unknown,
                                      network: String = "admob", format: String, adUnitId: String? = nil,
                                      placement: String? = nil) {
        guard let c = requireCore() else { return }
        guard let props = adRevenueProperties(value: value, currency: currency, precision: precision, network: network,
                                              format: format, adUnitId: adUnitId, placement: placement) else {
            Log.warning("trackAdRevenue ignored: the value must be above zero and the currency a 3-letter code")
            return
        }
        // For conversion values too, when the app's SKAN schema counts ad revenue (the Game preset).
        c.record(adRevenueEvent, props, adRevenue: (NSDecimalNumber(decimal: value).doubleValue,
                                                    currency.trimmingCharacters(in: .whitespaces).uppercased()))
    }

    /// The same, taking AdMob's `GADAdValue` fields as they come: `value` (NSDecimalNumber) and the raw
    /// `precision`. Snag doesn't depend on the Google Mobile Ads SDK.
    public static func trackAdRevenue(_ value: NSDecimalNumber, currency: String, precision: Int, network: String = "admob",
                                      format: String, adUnitId: String? = nil, placement: String? = nil) {
        trackAdRevenue(value: value.decimalValue, currency: currency, precision: AdRevenuePrecision(adMobRawValue: precision),
                       network: network, format: format, adUnitId: adUnitId, placement: placement)
    }

    static let adRevenueEvent = "snag_ad_revenue"

    /// The wire format of one impression; nil when unusable. `value` is a plain decimal string, never a float.
    static func adRevenueProperties(value: Decimal, currency: String, precision: AdRevenuePrecision, network: String,
                                    format: String, adUnitId: String?, placement: String?) -> [String: JSONValue]? {
        let code = currency.trimmingCharacters(in: .whitespaces).uppercased()
        guard value > 0, value.isFinite, code.count == 3 else { return nil }
        var props: [String: JSONValue] = [
            "value": .string(plainDecimal(value)), "currency": .string(code), "precision": .string(precision.rawValue),
            "network": .string(network.isEmpty ? "admob" : network), "format": .string(format),
        ]
        if let adUnitId, !adUnitId.isEmpty { props["ad_unit_id"] = .string(adUnitId) }
        if let placement, !placement.isEmpty { props["placement"] = .string(placement) }
        return props
    }

    static func plainDecimal(_ d: Decimal) -> String {
        var v = d
        var rounded = Decimal()
        NSDecimalRound(&rounded, &v, 10, .plain)
        return NSDecimalNumber(decimal: rounded).description(withLocale: Locale(identifier: "en_US_POSIX"))
    }
}
