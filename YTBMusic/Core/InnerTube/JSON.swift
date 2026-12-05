import Foundation

/// A step of a path into InnerTube's JSON: a key of an object or an index of
/// an array (negative counts from the end).
enum JKey: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, Sendable {
    case key(String)
    case index(Int)

    init(stringLiteral value: String) { self = .key(value) }
    init(integerLiteral value: Int) { self = .index(value) }
}

/// A node of a decoded JSON tree. InnerTube answers in deep trees of
/// renderers; a path that doesn't fit gives an empty node rather than an
/// error, so parsers read the shape they expect and skip what isn't there.
///
/// The tree comes from `JSONSerialization` and is never mutated, which is
/// what makes passing it between tasks safe.
struct JNode: @unchecked Sendable {
    let raw: Any?

    init(_ raw: Any?) {
        self.raw = raw is NSNull ? nil : raw
    }

    static func decode(_ data: Data) throws -> JNode {
        JNode(try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    subscript(_ path: JKey...) -> JNode { at(path) }

    func at(_ path: [JKey]) -> JNode {
        var v: Any? = raw
        for step in path {
            switch step {
            case .key(let k):
                guard let m = v as? [String: Any] else { return JNode(nil) }
                v = m[k]
            case .index(var i):
                guard let a = v as? [Any] else { return JNode(nil) }
                if i < 0 { i += a.count }
                guard a.indices.contains(i) else { return JNode(nil) }
                v = a[i]
            }
        }
        return JNode(v)
    }

    var exists: Bool { raw != nil }
    var string: String? { raw as? String }
    var str: String { (raw as? String) ?? "" }
    var array: [JNode] { (raw as? [Any])?.map(JNode.init) ?? [] }
    var object: [String: Any]? { raw as? [String: Any] }
    var number: Double? {
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = raw as? String { return Double(s) }
        return nil
    }
    var bool: Bool { (raw as? Bool) ?? false }

    /// What a text object says: its simpleText, or its runs joined.
    var text: String {
        if let s = self["simpleText"].string, !s.isEmpty { return s }
        return self["runs"].array.map { $0["text"].str }.joined()
    }

    /// The name and value of a one-key object, as each item of a list of
    /// renderers is.
    var only: (key: String, value: JNode)? {
        guard let m = object, let first = m.first else { return nil }
        return (first.key, JNode(first.value))
    }

    /// The first value of key under this node, depth first.
    func find(_ key: String) -> JNode {
        JNode(Self.find(raw, key))
    }

    /// Every value of key under this node, not looking inside them.
    func findAll(_ key: String) -> [JNode] {
        var out: [Any] = []
        Self.findAll(raw, key, &out)
        return out.map(JNode.init)
    }

    private static func find(_ v: Any?, _ key: String) -> Any? {
        if let m = v as? [String: Any] {
            if let x = m[key] { return x }
            for x in m.values {
                if let f = find(x, key) { return f }
            }
        } else if let a = v as? [Any] {
            for x in a {
                if let f = find(x, key) { return f }
            }
        }
        return nil
    }

    private static func findAll(_ v: Any?, _ key: String, _ out: inout [Any]) {
        if let m = v as? [String: Any] {
            if let x = m[key] {
                out.append(x)
                return
            }
            for x in m.values { findAll(x, key, &out) }
        } else if let a = v as? [Any] {
            for x in a { findAll(x, key, &out) }
        }
    }
}
