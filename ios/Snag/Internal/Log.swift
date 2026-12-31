import Foundation
import os

/// Thread-safe mutable box (works on Swift 5.9 compilers, unlike `nonisolated(unsafe)`).
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: Value) { lock.lock(); value = v; lock.unlock() }
    @discardableResult func update<R>(_ body: (inout Value) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

enum Log {
    static let level = Locked<SnagLogLevel>(.warning)
    private static let logger = Logger(subsystem: "cx.snag.sdk", category: "Snag")

    static func debug(_ m: @autoclosure () -> String) { if level.get() <= .debug { let s = m(); logger.debug("\(s, privacy: .public)") } }
    static func info(_ m: @autoclosure () -> String) { if level.get() <= .info { let s = m(); logger.info("\(s, privacy: .public)") } }
    static func warning(_ m: @autoclosure () -> String) { if level.get() <= .warning { let s = m(); logger.warning("\(s, privacy: .public)") } }
    static func error(_ m: @autoclosure () -> String) { if level.get() <= .error { let s = m(); logger.error("\(s, privacy: .public)") } }

    /// For text the server sent back (it can echo user input): shown in Xcode while debugging, redacted ("<private>")
    /// in device logs and sysdiagnoses.
    static func warning(_ m: @autoclosure () -> String, serverMessage: String) {
        if level.get() <= .warning { let s = m(); logger.warning("\(s, privacy: .public) \(serverMessage, privacy: .private)") }
    }
    /// A failed call: an API error's status and code are public, its message (server text) is private.
    static func warning(_ m: @autoclosure () -> String, error: Error) {
        let (shown, hidden) = describe(error)
        if let hidden { warning("\(m()) \(shown)", serverMessage: hidden) } else { warning("\(m()) \(shown)") }
    }
    /// What may be logged publicly about an error, and the part that may not.
    static func describe(_ error: Error) -> (shown: String, hidden: String?) {
        if case let SnagError.api(status, code, message) = error { return ("Snag API \(status) \(code)", message) }
        return (error.localizedDescription, nil)
    }
    static func error(_ m: @autoclosure () -> String, serverMessage: String) {
        if level.get() <= .error { let s = m(); logger.error("\(s, privacy: .public) \(serverMessage, privacy: .private)") }
    }
}
