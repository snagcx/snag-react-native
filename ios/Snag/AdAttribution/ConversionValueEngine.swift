import Foundation

/// One conversion-value update. `fine` is meaningful in window 0 only; after it the engine passes window 0's last
/// fine value (AdAttributionKit wants one, SKAN 4 ignores it).
struct ConversionUpdate: Equatable, Sendable {
    let window: Int
    let fine: Int
    let coarse: CoarseValue
    let lock: Bool
}

/// Sets conversion values. The real one calls SKAdNetwork / AdAttributionKit; tests record calls.
protocol ConversionValueUpdater: Sendable {
    /// Fire and forget. `completion(true)` once the system accepted the SKAN update (used for install registration).
    func update(_ update: ConversionUpdate, completion: @escaping @Sendable (Bool) -> Void)
}

/// Per-install engine state (backend docs/AD_ATTRIBUTION.md §3.3), persisted as JSON in UserDefaults.
struct ConversionState: Codable, Equatable, Sendable {
    struct Window: Codable, Equatable, Sendable {
        var counts: [String: Int] = [:]
        var revenue: Double = 0
        var fine: Int?
        var coarse: CoarseValue?
        var locked = false
    }

    static let maxTransactions = 500

    var windows: [Window]
    /// StoreKit transaction ids already counted, oldest first.
    var transactions: [String] = []
    var day1Fired = false

    /// Install registration sets window 0 to fine 0 / coarse low; later windows start empty.
    static var initial: ConversionState {
        var w0 = Window()
        w0.fine = 0
        w0.coarse = .low
        return ConversionState(windows: [w0, Window(), Window()])
    }
}

/// Evaluates the SKAN schema against what happens on this install and sets conversion values: never decreasing,
/// locking where the schema says, nothing after day 35. Signals come from every `track()` (and SDK-internal event),
/// plus engine-only `day1_retention` and the StoreKit signals.
final class ConversionValueEngine: @unchecked Sendable {
    /// SKAN 4 windows in hours since install: [0, 48), [48, 168), [168, 840).
    static let windowHours: [(Double, Double)] = [(0, 48), (48, 168), (168, 840)]

    static func window(hoursSinceInstall h: Double) -> Int? {
        windowHours.firstIndex { h >= $0.0 && h < $0.1 }
    }

    private let storage: SnagStorage
    private let updater: ConversionValueUpdater
    private let schema: @Sendable () -> SkanSchema?
    /// False while the user has analytics switched off: no conversion values are set.
    private let allowed: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let lock = NSLock()
    private var state: ConversionState

    init(storage: SnagStorage, updater: ConversionValueUpdater, schema: @escaping @Sendable () -> SkanSchema?,
         allowed: @escaping @Sendable () -> Bool = { true },
         now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.storage = storage
        self.updater = updater
        self.schema = schema
        self.allowed = allowed
        self.now = now
        self.calendar = calendar
        var s = storage.conversionState ?? .initial
        if s.windows.count != 3 { s = .initial }
        state = s
    }

    /// Install time, when this install is measured (nil before the first launch or for pre-existing installs).
    private var installTime: Date? {
        storage.attributionIneligible ? nil : storage.installTime
    }

    /// Window 0's last fine and coarse values (fine 0 / low until something higher was set).
    var window0: (fine: Int, coarse: CoarseValue) {
        lock.lock(); defer { lock.unlock() }
        return (state.windows[0].fine ?? 0, state.windows[0].coarse ?? .low)
    }

    /// SKAN `fine 0, coarse .low, lock false` (+ AAK) on the first launch, and on later launches inside window 0
    /// until it succeeds once. A retry sends window 0's current values, never lower ones: a value set since the
    /// failed attempt (which registers the install too) must not be lowered back to 0.
    func registerInstallIfNeeded() {
        guard allowed(), let install = installTime, !storage.installRegistered else { return }
        let hours = now().timeIntervalSince(install) / 3600
        guard Self.window(hoursSinceInstall: hours) == 0 else { return }
        let storage = self.storage
        lock.lock()
        let w0 = state.windows[0]
        lock.unlock()
        if w0.locked { storage.installRegistered = true; return }
        let current = ConversionUpdate(window: 0, fine: w0.fine ?? 0, coarse: w0.coarse ?? .low, lock: false)
        updater.update(current) { ok in
            if ok { storage.installRegistered = true } else { Log.debug("SKAN install registration failed; retrying next launch") }
        }
    }

    /// One occurrence of `name` (a tracked event or a StoreKit signal). `revenue` is in `currency` (nil = schema
    /// currency); `transactionId` dedupes StoreKit signals.
    func signal(_ name: String, at date: Date? = nil, revenue: Double? = nil, currency: String? = nil,
                transactionId: String? = nil) {
        guard allowed(), let install = installTime, let schema = schema() else { return }
        let at = date ?? now()
        let hours = at.timeIntervalSince(install) / 3600
        guard let win = Self.window(hoursSinceInstall: hours), let spec = schema.window(win) else { return }

        lock.lock()
        let update: ConversionUpdate? = {
            var st = state.windows[win]
            if st.locked { return nil }
            if let tx = transactionId {
                if state.transactions.contains(tx) { return nil }
                state.transactions.append(tx)
                if state.transactions.count > ConversionState.maxTransactions {
                    state.transactions.removeFirst(state.transactions.count - ConversionState.maxTransactions)
                }
            }
            var names = [name]
            if name == "app_opened", !state.day1Fired, win <= 1,
               calendar.startOfDay(for: at) > calendar.startOfDay(for: install) {
                state.day1Fired = true
                names.append("day1_retention")
            }
            for n in names { st.counts[n, default: 0] += 1 }
            if let revenue, revenue != 0 { st.revenue += schema.usd(revenue, currency: currency) }

            let lockNow = spec.lockOn.map { names.contains($0) } ?? false
            var fine: Int?
            if win == 0 {
                fine = (spec.fine ?? []).filter { $0.matches(counts: st.counts, revenue: st.revenue) }.map(\.value).max()
            }
            let coarse = spec.coarse.filter { $0.matches(counts: st.counts, revenue: st.revenue) }.map(\.value).max()
            let upFine = fine.map { f in st.fine.map { f > $0 } ?? true } ?? false
            let upCoarse = coarse.map { c in st.coarse.map { c > $0 } ?? true } ?? false
            defer { state.windows[win] = st; storage.conversionState = state }
            guard upFine || upCoarse || lockNow else { return nil }
            if upFine { st.fine = fine }
            if upCoarse { st.coarse = coarse }
            if lockNow { st.locked = true }
            let lastFine = win == 0 ? (st.fine ?? 0) : (state.windows[0].fine ?? 0)
            return ConversionUpdate(window: win, fine: lastFine, coarse: st.coarse ?? .low, lock: lockNow)
        }()
        // Under the lock so updates reach the system in the order they were decided.
        if let update {
            Log.debug("Conversion value: window \(update.window) fine \(update.fine) coarse \(update.coarse.rawValue) lock \(update.lock)")
            updater.update(update) { _ in }
        }
        lock.unlock()
    }

    /// One ad impression. Its revenue counts only when the schema says so (`ad_revenue`, as in the Game preset), so
    /// apps on the subscription default keep the values they already report.
    func adImpression(_ name: String, value: Double, currency: String) {
        let counts = schema()?.adRevenue == true
        signal(name, revenue: counts ? value : nil, currency: counts ? currency : nil)
    }

    /// A StoreKit transaction (`Transaction.updates` or the launch-time entitlements pass). Counted in the window
    /// the SDK sees it in (conversion-value updates always apply to the current window).
    func transaction(_ t: TransactionDetails) {
        guard let install = installTime, let s = StoreKitSignal.make(t, installTime: install) else { return }
        signal(s.name, revenue: s.revenue, currency: s.currency, transactionId: t.id)
    }
}
