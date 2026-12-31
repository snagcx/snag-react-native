import Foundation

/// Remote config from `GET /v1/sdk/config` (backend docs/sdk-resilience.md), cached across launches.
struct SDKRemoteConfig: Codable, Equatable, Sendable {
    var enabled: Bool
    var minFlushInterval: TimeInterval
    /// When to fetch config again.
    var nextCheck: Date
    /// SKAN conversion-value schema (`skan`); nil until a config carrying one arrives (the built-in default applies).
    var skan: SkanSchema? = nil

    static let `default` = SDKRemoteConfig(enabled: true, minFlushInterval: 0, nextCheck: .distantPast)
}

/// Decides whether the SDK may talk to the API right now. Two reasons it may not:
/// - **dormant**: the kill switch is on (config said `enabled: false`, or a call came back 503 `sdk_disabled`);
/// - **paused**: the server answered 429/503 with `Retry-After`, so every device backs off until then.
/// `sdk/config` is always allowed, so a dormant SDK can learn it was switched back on.
final class ServiceGate: @unchecked Sendable {
    static let configPath = "sdk/config"
    static let maxPause: TimeInterval = 3600

    private struct State { var dormant = false; var retired = false; var pausedUntil: Date?; var pauseStatus = 503 }
    private let state = Locked(State())
    let now: @Sendable () -> Date
    /// Called (off the main thread) when a response switches the SDK off; the core persists it and stops realtime.
    var onDisabled: (@Sendable (_ checkAgainIn: TimeInterval) -> Void)?

    init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    var isDormant: Bool { state.get().dormant }
    var pausedUntil: Date? {
        let s = state.get()
        guard let u = s.pausedUntil, u > now() else { return nil }
        return u
    }

    func setDormant(_ dormant: Bool) { state.update { $0.dormant = dormant || $0.retired } }

    /// This SDK instance was replaced by a newer `configure()`: it must never touch the network again.
    func retire() { state.update { $0.retired = true; $0.dormant = true } }

    /// Throws without touching the network when the request isn't allowed.
    func admit(_ path: String) throws {
        let s = state.get()
        if s.retired { throw SnagError.notConfigured }
        if path.hasPrefix(Self.configPath) { return }
        if s.dormant {
            throw SnagError.api(status: 503, code: "sdk_disabled", message: "Snag is paused for this app")
        }
        if let u = s.pausedUntil, u > now() {
            throw SnagError.api(status: s.pauseStatus, code: "paused",
                                message: "The Snag API asked to wait \(Int(u.timeIntervalSince(now())))s before retrying")
        }
    }

    /// Inspect every response for back-off and kill-switch signals.
    func observe(status: Int, retryAfter: String?, errorCode: String?) {
        guard status == 429 || status == 503 else { return }
        let wait = retryAfter.flatMap { Self.parseRetryAfter($0, now: now()) }
        if status == 503, errorCode == "sdk_disabled" {
            // The header is the server's to set: bounded like the back-off below, so no value can overflow Int().
            let again = min(wait ?? Self.maxPause, Self.maxPause)
            Log.warning("Snag was paused remotely; checking again in \(Int(again))s")
            setDormant(true)
            onDisabled?(again)
            return
        }
        guard let wait, wait > 0 else { return }
        let until = now().addingTimeInterval(min(wait, Self.maxPause))
        state.update { s in
            if s.pausedUntil.map({ until > $0 }) ?? true { s.pausedUntil = until; s.pauseStatus = status }
        }
        Log.info("API asked to back off for \(Int(min(wait, Self.maxPause)))s")
    }

    /// `Retry-After` is either delay-seconds or an HTTP date (RFC 9110 §10.2.3).
    static func parseRetryAfter(_ value: String, now: Date) -> TimeInterval? {
        let v = value.trimmingCharacters(in: .whitespaces)
        // "nan" and "inf" parse as numbers too, and neither is a delay.
        if let secs = TimeInterval(v) { return secs.isFinite ? max(0, secs) : nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = f.date(from: v) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}
