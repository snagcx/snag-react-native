import Foundation

/// SKAN coarse conversion value, ordered `low < medium < high`.
enum CoarseValue: String, Codable, Sendable, Comparable, CaseIterable {
    case low, medium, high

    var rank: Int {
        switch self {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        }
    }

    static func < (a: CoarseValue, b: CoarseValue) -> Bool { a.rank < b.rank }
}

/// The conversion-value schema served in `GET /v1/sdk/config` → `skan` (backend docs/AD_ATTRIBUTION.md §2).
struct SkanSchema: Codable, Equatable, Sendable {
    struct Condition: Codable, Equatable, Sendable {
        var event: String
        var minCount: Int
        enum CodingKeys: String, CodingKey { case event, minCount = "min_count" }
    }

    struct Rule<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
        var value: Value
        var all: [Condition]
        var revenueMin: Double?
        var revenueMax: Double?
        enum CodingKeys: String, CodingKey { case value, all, revenueMin = "revenue_min", revenueMax = "revenue_max" }

        init(value: Value, all: [Condition], revenueMin: Double? = nil, revenueMax: Double? = nil) {
            self.value = value; self.all = all; self.revenueMin = revenueMin; self.revenueMax = revenueMax
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            value = try c.decode(Value.self, forKey: .value)
            all = try c.decodeIfPresent([Condition].self, forKey: .all) ?? []
            revenueMin = try c.decodeIfPresent(Double.self, forKey: .revenueMin)
            revenueMax = try c.decodeIfPresent(Double.self, forKey: .revenueMax)
        }

        /// Every `all` item has at least `min_count` occurrences, and revenue is in `[revenue_min, revenue_max)`.
        func matches(counts: [String: Int], revenue: Double) -> Bool {
            for cond in all where (counts[cond.event] ?? 0) < cond.minCount { return false }
            if let lo = revenueMin, revenue < lo - 1e-9 { return false }
            if let hi = revenueMax, revenue >= hi - 1e-9 { return false }
            return true
        }
    }

    struct Window: Codable, Equatable, Sendable {
        var index: Int
        var lockOn: String?
        /// Window 0 only.
        var fine: [Rule<Int>]?
        var coarse: [Rule<CoarseValue>]
        enum CodingKeys: String, CodingKey { case index, fine, coarse, lockOn = "lock_on" }
    }

    var version: Int
    var template: String?
    var currency: String
    /// USD (the schema currency) per 1 unit of each currency.
    var fx: [String: Double]
    var windows: [Window]
    /// Ad revenue (`trackAdRevenue`) counts as revenue. Absent (false) in the subscription default.
    var adRevenue: Bool = false

    enum CodingKeys: String, CodingKey { case version, template, currency, fx, windows, adRevenue = "ad_revenue" }

    init(version: Int, template: String?, currency: String, fx: [String: Double], windows: [Window]) {
        self.version = version; self.template = template; self.currency = currency; self.fx = fx; self.windows = windows
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        template = try c.decodeIfPresent(String.self, forKey: .template)
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "USD"
        fx = try c.decodeIfPresent([String: Double].self, forKey: .fx) ?? [:]
        windows = try c.decode([Window].self, forKey: .windows).sorted { $0.index < $1.index }
        adRevenue = (try? c.decodeIfPresent(Bool.self, forKey: .adRevenue)) ?? false
    }

    /// What the SDK can evaluate: version 1 and exactly windows 0, 1, 2 (the server validates the rest on save).
    var isUsable: Bool { version == 1 && windows.map(\.index) == [0, 1, 2] }

    func window(_ i: Int) -> Window? { windows.indices.contains(i) && windows[i].index == i ? windows[i] : nil }

    /// USD value of `amount` in `currency` (a currency missing from `fx` is worth 0).
    func usd(_ amount: Double, currency code: String?) -> Double {
        let cur = (code?.isEmpty == false ? code! : currency).uppercased()
        if cur == currency.uppercased() { return amount }
        guard let rate = fx[cur] else { return 0 }
        return amount * rate
    }

    static func decode(_ data: Data) -> SkanSchema? {
        guard let s = try? JSONDecoder().decode(SkanSchema.self, from: data), s.isUsable else { return nil }
        return s
    }

    /// The built-in `subscription` template (Resources/skan_default_schema.json, a copy of the backend's
    /// docs/skan_default_schema.json), used until the first config with a `skan` object arrives.
    static let bundledDefault: SkanSchema? = {
        guard let url = Bundle.module.url(forResource: "skan_default_schema", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            Log.error("Snag: the built-in SKAN schema is missing from the bundle")
            return nil
        }
        return decode(data)
    }()
}
