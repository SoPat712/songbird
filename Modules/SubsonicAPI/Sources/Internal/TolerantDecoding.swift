// TolerantDecoding.swift — SwiftSonic (Internal)
//
// Servers write the same Subsonic fields in different ways: ids and titles as numbers, counts as text, an empty
// string for a date that isn't known, one object where a list belongs, or no count at all. Read strictly, any of
// these fails the whole response and the screen behind it.
//
// Each function here has the signature the compiler's own synthesized `init(from:)` calls, and a module's own
// declaration wins over the standard library's, so every model in this module reads this way without spelling out
// its decoding.
//
// This extension must stay `internal`: made public, it would change how the app decodes its own types.

import Foundation

extension KeyedDecodingContainer {
    /// Text, or a number written as text.
    func decode(_ type: String.Type, forKey key: Key) throws -> String {
        do {
            return try strictly(String.self, forKey: key)
        } catch {
            if let number = try? strictly(Int64.self, forKey: key) { return String(number) }
            if let number = try? strictly(Double.self, forKey: key) { return String(number) }
            throw error
        }
    }

    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? {
        guard try isPresent(key) else { return nil }
        return try? decode(String.self, forKey: key)
    }

    /// A count or an amount; zero when the server leaves it out.
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int {
        try decodeIfPresent(Int.self, forKey: key) ?? 0
    }

    /// A whole number, also one written as text or with decimals; nil when it can't be read.
    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? {
        guard try isPresent(key) else { return nil }
        if let value = try? strictly(Int.self, forKey: key) { return value }
        let number =
            (try? strictly(Double.self, forKey: key))
            ?? (try? strictly(String.self, forKey: key)).flatMap(Double.init)
        return number.flatMap { Int(exactly: $0.rounded(.towardZero)) }
    }

    /// A date; nil when it is empty or can't be read, since no screen depends on one.
    func decodeIfPresent(_ type: Date.Type, forKey key: Key) throws -> Date? {
        guard try isPresent(key), let text = try? strictly(String.self, forKey: key) else { return nil }
        return SubsonicDate.parse(text)
    }

    /// A list; empty when the server leaves it out, as some do for an empty library.
    func decode<Element: Decodable & Sendable>(_ type: [Element].Type, forKey key: Key) throws -> [Element] {
        try decodeIfPresent([Element].self, forKey: key) ?? []
    }

    /// A list without the items that can't be read, also from a server that sends a single item bare.
    func decodeIfPresent<Element: Decodable & Sendable>(
        _ type: [Element].Type, forKey key: Key
    ) throws -> [Element]? {
        try decodeList(of: Element.self, forKey: key)?.elements
    }

    /// The same list with the number of items the server sent, for callers that count positions or pages.
    func decodeList<Element: Decodable & Sendable>(
        of type: Element.Type, forKey key: Key
    ) throws -> LossyDecodableArray<Element>? {
        guard try isPresent(key) else { return nil }
        if let list = try? strictly(LossyDecodableArray<Element>.self, forKey: key) { return list }
        return (try? strictly(Element.self, forKey: key)).map { LossyDecodableArray(elements: [$0], received: 1) }
    }

    private func isPresent(_ key: Key) throws -> Bool {
        try contains(key) && !decodeNil(forKey: key)
    }

    /// The standard library's decoding: inside a generic function the overloads above don't apply.
    private func strictly<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> Value {
        try decode(type, forKey: key)
    }
}
