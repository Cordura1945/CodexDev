import Foundation

/// A read-only view of decoded JSON. Missing members read as nil, so a newer app-server can add fields freely.
struct JSON: @unchecked Sendable {
    let raw: Any?
    init(_ raw: Any?) { self.raw = raw is NSNull ? nil : raw }
    init?(data: Data) {
        guard let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return nil }
        self.init(value)
    }
    subscript(key: String) -> JSON { JSON((raw as? [String: Any])?[key]) }
    var exists: Bool { raw != nil }
    var string: String? { raw as? String }
    var int: Int? { (raw as? NSNumber)?.intValue }
    var double: Double? { (raw as? NSNumber)?.doubleValue }
    var bool: Bool? { (raw as? NSNumber)?.boolValue }
    var array: [JSON] { (raw as? [Any])?.map(JSON.init) ?? [] }
    var strings: [String] { raw as? [String] ?? [] }
    var object: [String: Any]? { raw as? [String: Any] }
    var text: String {
        guard let raw else { return "null" }
        if let s = raw as? String { return s }
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]) else { return "\(raw)" }
        return String(decoding: data, as: UTF8.self)
    }
}
