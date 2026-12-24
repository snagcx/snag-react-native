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
    static func error(_ m: @autoclosure () -> String, serverMessage: String) {
        if level.get() <= .error { let s = m(); logger.error("\(s, privacy: .public) \(serverMessage, privacy: .private)") }
    }
}
