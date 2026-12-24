import Foundation

/// A JSON value for event properties and user attributes. Literals work directly:
/// `Snag.track("session_completed", properties: ["minutes": 10, "kind": "body_scan"])`.
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case int(Int)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    /// Bridges loosely typed values (e.g. from Objective-C or `[String: Any]`). Unsupported types become strings.
    public init(any value: Any?) {
        switch value {
        case nil, is NSNull: self = .null
        case let v as JSONValue: self = v
        case let v as Bool: self = .bool(v)
        case let v as Int: self = .int(v)
        case let v as Double: self = .number(v)
        case let v as Float: self = .number(Double(v))
        case let v as String: self = .string(v)
        case let v as Date: self = .string(ISO8601DateFormatter().string(from: v))
        case let v as URL: self = .string(v.absoluteString)
        case let v as [Any]: self = .array(v.map { JSONValue(any: $0) })
        case let v as [String: Any]: self = .object(v.mapValues { JSONValue(any: $0) })
        default: self = .string(String(describing: value!))
        }
    }

    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    /// The integer value, truncating a fractional number. Nil for numbers that aren't finite or don't fit in Int.
    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .number(let d): return d.isFinite && d >= -9.223372036854775e18 && d < 9.223372036854775e18 ? Int(d) : nil
        default: return nil
        }
    }

    /// JSON has no NaN or infinity, and one such value would make a whole batch (and the saved queue) fail to
    /// encode. They become null, at any depth; `changed` says whether any did.
    func sanitized() -> (value: JSONValue, changed: Bool) {
        switch self {
        case .number(let d) where !d.isFinite: return (.null, true)
        case .array(let a):
            var changed = false
            let out = a.map { v -> JSONValue in let r = v.sanitized(); changed = changed || r.changed; return r.value }
            return (.array(out), changed)
        case .object(let o):
            var changed = false
            let out = o.mapValues { v -> JSONValue in let r = v.sanitized(); changed = changed || r.changed; return r.value }
            return (.object(out), changed)
        default: return (self, false)
        }
    }

    static func sanitized(_ props: [String: JSONValue], what: @autoclosure () -> String) -> [String: JSONValue] {
        let r = JSONValue.object(props).sanitized()
        guard r.changed, case .object(let o) = r.value else { return props }
        Log.warning("\(what()) had NaN or infinite numbers; they were sent as null")
        return o
    }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] }; return nil }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    public init(nilLiteral: ()) { self = .null }
}
