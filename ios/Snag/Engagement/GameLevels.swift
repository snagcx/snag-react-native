import Foundation

/// Game analytics: levels and the tutorial (event names and properties: backend docs/GAME_REPORTS.md). Each call is a
/// `track()` with a fixed name, so these events also work in segments and workflow triggers.
///
/// Snag counts the attempts and measures the time, so a game only says what happened:
/// * `attempt` starts at 1, goes up each time the same level is started, and survives a relaunch.
/// * Each start gets at most one ending: completed, failed or quit. Starting another level first quits the open one.
/// * `duration_s` leaves out time in the background and between `levelPaused()` and `levelResumed()`.
/// * Going to the background isn't a quit. If the app is killed mid-level, `level_quit` is sent on the next launch.
extension Snag {
    /// Records starting a level (`level_started`). Call it again for each retry. Levels are numbered from 1.
    public static func levelStarted(_ level: Int) { requireCore()?.levels.start(level) }

    /// Records finishing the level (`level_completed`). Ignored, with a warning, unless that level was started.
    public static func levelCompleted(_ level: Int, score: Int? = nil) {
        requireCore()?.levels.end(level, "level_completed", score.map { ["score": .int($0)] } ?? [:])
    }

    /// Records losing the level (`level_failed`). `reason` is a short name such as `time_up`.
    public static func levelFailed(_ level: Int, reason: String? = nil) {
        requireCore()?.levels.end(level, "level_failed", reason.flatMap { $0.isEmpty ? nil : ["reason": .string(String($0.prefix(100)))] } ?? [:])
    }

    /// Records leaving the level before it ended (`level_quit`), for example from a pause menu.
    public static func levelQuit(_ level: Int) { requireCore()?.levels.end(level, "level_quit", [:]) }

    /// Stops the level's clock (a pause menu, an ad). Backgrounding the app does this on its own.
    public static func levelPaused() { requireCore()?.levels.pause(.game) }

    /// Starts the level's clock again.
    public static func levelResumed() { requireCore()?.levels.resume(.game) }

    /// Records finishing the tutorial (`tutorial_completed`), with how long it took if you measured it.
    public static func tutorialCompleted(seconds: Double? = nil) {
        let s = seconds.flatMap { $0.isFinite && $0 >= 0 ? LevelTracker.rounded($0) : nil }
        requireCore()?.record("tutorial_completed", s.map { ["duration_s": .number($0)] } ?? [:])
    }
}

/// Saved between launches: how often each level was started, and the level being played.
struct LevelState: Codable, Equatable, Sendable {
    struct Open: Codable, Equatable, Sendable {
        var level: Int
        var attempt: Int
        /// Active seconds counted up to the last pause, background or save.
        var seconds: Double
        /// When that was (the time given to a quit sent on the next launch).
        var savedAt: Date
    }

    var attempts: [Int: Int] = [:]
    var open: Open?
}

/// Attempts, durations and "one ending per start" for levels.
final class LevelTracker: @unchecked Sendable {
    enum Pause: Hashable { case game, background }

    private let storage: SnagStorage
    private let record: @Sendable (String, [String: JSONValue], Date) -> Void
    private let now: @Sendable () -> Date
    /// Seconds on a clock that wall-clock changes can't move.
    private let uptime: @Sendable () -> Double
    private let lock = NSLock()
    private var state: LevelState
    /// When the clock last started running (nil while paused or with no level open).
    private var runningSince: Double?
    private var pauses: Set<Pause> = []

    init(storage: SnagStorage, now: @escaping @Sendable () -> Date = { Date() },
         uptime: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
         record: @escaping @Sendable (String, [String: JSONValue], Date) -> Void) {
        self.storage = storage
        self.now = now
        self.uptime = uptime
        self.record = record
        state = storage.levelState ?? LevelState()
    }

    static func rounded(_ seconds: Double) -> Double { (seconds * 10).rounded() / 10 }

    /// At launch: a level still open belongs to a process that was killed mid-level.
    func recoverKilled() {
        lock.lock(); defer { lock.unlock() }
        guard let o = state.open, runningSince == nil, pauses.isEmpty else { return }
        state.open = nil
        storage.levelState = state
        // Killed before anything was saved (a crash in the first run of play): how long it lasted isn't known.
        send("level_quit", o, [:], at: o.savedAt, duration: o.seconds > 0)
    }

    func start(_ level: Int) {
        guard level >= 0 else { Log.warning("levelStarted ignored: a level number can't be negative"); return }
        lock.lock(); defer { lock.unlock() }
        let at = now()
        if let o = state.open { send("level_quit", closed(o), [:], at: at) }
        let attempt = (state.attempts[level] ?? 0) + 1
        state.attempts[level] = attempt
        state.open = .init(level: level, attempt: attempt, seconds: 0, savedAt: at)
        pauses.remove(.game)
        runningSince = pauses.isEmpty ? uptime() : nil
        storage.levelState = state
        record("level_started", ["level": .int(level), "attempt": .int(attempt)], at)
    }

    func end(_ level: Int, _ name: String, _ extra: [String: JSONValue]) {
        lock.lock(); defer { lock.unlock() }
        guard let o = state.open, o.level == level else {
            Log.warning("\(name) for level \(level) ignored: call Snag.levelStarted(\(level)) first, and end each start once")
            return
        }
        let done = closed(o)
        state.open = nil
        runningSince = nil
        pauses.remove(.game)
        storage.levelState = state
        send(name, done, extra, at: now())
    }

    func pause(_ why: Pause) {
        lock.lock(); defer { lock.unlock() }
        // A pause with no level open says nothing about the next one; being in the background does.
        guard state.open != nil || why == .background else { return }
        pauses.insert(why)
        guard let o = state.open else { return }
        var saved = closed(o)
        saved.savedAt = now()
        state.open = saved
        runningSince = nil
        storage.levelState = state
    }

    func resume(_ why: Pause) {
        lock.lock(); defer { lock.unlock() }
        pauses.remove(why)
        if state.open != nil, pauses.isEmpty, runningSince == nil { runningSince = uptime() }
    }

    /// Logout, a user switch or an erased user: the next player starts from attempt 1.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        state = LevelState()
        runningSince = nil
        pauses.remove(.game)
        storage.levelState = nil
    }

    /// `o` with the running time added.
    private func closed(_ o: LevelState.Open) -> LevelState.Open {
        var o = o
        if let since = runningSince { o.seconds += max(0, uptime() - since) }
        return o
    }

    private func send(_ name: String, _ o: LevelState.Open, _ extra: [String: JSONValue], at: Date,
                      duration: Bool = true) {
        var p = extra
        p["level"] = .int(o.level)
        p["attempt"] = .int(o.attempt)
        if duration { p["duration_s"] = .number(Self.rounded(o.seconds)) }
        record(name, p, at)
    }
}
