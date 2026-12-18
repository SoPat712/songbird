import Foundation

/// One request header the listener adds for a server behind a protected address, such as a Cloudflare Access
/// service token. Its value is a secret: it lives in the Keychain and is never written to a log.
public struct CustomHeader: Sendable, Codable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    /// A description that never reflects the value.
    public var description: String { "CustomHeader(\(name))" }

    /// The same value-free representation used by logs.
    public var debugDescription: String { description }
}

/// The listener's own headers for one server, checked so that they can be sent as they are: names and values are
/// trimmed, a header without a name or a value is left out, a name is kept once whatever its letter case (the
/// first one stays), and a name Songbird or the connection sets itself is never taken.
public struct CustomHeaders: Sendable, Codable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Why a header name can't be used.
    public enum NameProblem: Sendable, Equatable {
        /// Songbird or the connection sets this header itself.
        case reserved
        /// Not a header name: it is empty, or has a space, a colon or another character HTTP doesn't allow in one.
        case invalid
    }

    /// Names the listener can never set, in lowercase. Songbird signs every request with its own `Authorization`,
    /// Jellyfin reads the same sign-in from the `X-Emby-` and `X-MediaBrowser-` spellings, and the rest describe
    /// the request itself.
    public static let reservedNames: Set<String> = [
        "authorization", "host", "content-length", "content-type",
        "x-emby-authorization", "x-emby-token", "x-mediabrowser-token",
    ]

    /// The headers in the order they were entered.
    public let entries: [CustomHeader]

    /// Keeps the headers that can be sent and leaves the rest out.
    public init(_ entries: [CustomHeader] = []) {
        var seen: Set<String> = []
        self.entries = entries.compactMap { entry in
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, Self.problem(withName: name) == nil, Self.isOneLine(value),
                seen.insert(name.lowercased()).inserted
            else { return nil }
            return CustomHeader(name: name, value: value)
        }
    }

    /// Reads saved headers through the same checks, so stored data can never set a header Songbird reserves.
    public init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode([CustomHeader].self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(entries)
    }

    public var isEmpty: Bool { entries.isEmpty }

    public var count: Int { entries.count }

    /// The headers as request fields.
    public var fields: [String: String] {
        Dictionary(entries.map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    /// These headers beneath Songbird's own: where both name a header, whatever its letter case, Songbird's stays.
    public func merged(under own: [String: String]) -> [String: String] {
        guard !entries.isEmpty else { return own }
        let taken = Set(own.keys.map { $0.lowercased() })
        var fields = own
        for entry in entries where !taken.contains(entry.name.lowercased()) { fields[entry.name] = entry.value }
        return fields
    }

    /// Sets these headers on a request. Songbird sets its own after them, so its headers replace a custom one of
    /// the same name.
    public func apply(to request: inout URLRequest) {
        for entry in entries { request.setValue(entry.value, forHTTPHeaderField: entry.name) }
    }

    /// What keeps `name` from being a custom header, or nil when it can be one.
    public static func problem(withName name: String) -> NameProblem? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if reservedNames.contains(name.lowercased()) { return .reserved }
        return !name.isEmpty && name.utf8.allSatisfy({ tokenBytes.contains($0) }) ? nil : .invalid
    }

    /// A description that never reflects names or values.
    public var description: String { "CustomHeaders(\(entries.count))" }

    /// The same secret-free representation used by logs.
    public var debugDescription: String { description }

    /// The characters HTTP allows in a header name.
    private static let tokenBytes = Set(
        "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)

    /// A value with a line break in it would start another header.
    private static func isOneLine(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { $0 == "\t" || !CharacterSet.controlCharacters.contains($0) }
    }
}
