import CryptoKit
import Foundation
import Security
import SongbirdModels
import Synchronization

/// Stores account access tokens or encoded native credentials in the Keychain.
/// Native credentials use a separate account-derived key so access-token consumers cannot read them.
/// An account's custom headers have a derived key of their own, beside its token (`StoredCustomHeaders`), and so
/// have the certificates it trusts (`StoredServerTrust`).
public protocol TokenStore: Sendable {
    func token(for accountId: UUID) throws -> String?
    func setToken(_ token: String, for accountId: UUID) throws
    func removeToken(for accountId: UUID) throws
}

public struct KeychainTokenStore: TokenStore {
    private let service: String

    public init(service: String = "me.joshpatra.songbird.tokens") {
        self.service = service
    }

    public func token(for accountId: UUID) throws -> String? {
        var query = baseQuery(accountId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    public func setToken(_ token: String, for accountId: UUID) throws {
        let data = Data(token.utf8)
        let update = [kSecValueData as String: data] as CFDictionary
        let status = SecItemUpdate(baseQuery(accountId) as CFDictionary, update)
        if status == errSecItemNotFound {
            var add = baseQuery(accountId)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    public func removeToken(for accountId: UUID) throws {
        let status = SecItemDelete(baseQuery(accountId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }

    private func baseQuery(_ accountId: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountId.uuidString,
        ]
    }
}

public struct KeychainError: Error, CustomStringConvertible {
    public let status: OSStatus
    public var description: String { "Keychain error \(status)" }
}

/// An account's custom headers as they are kept in the Keychain. Their values are secrets, such as a Cloudflare
/// Access service token, so the versioned payload is written only to `TokenStore`, never to database settings or
/// account rows.
enum StoredCustomHeaders {
    private struct Payload: Codable, CustomStringConvertible, CustomDebugStringConvertible {
        let version: Int
        let headers: CustomHeaders
        var description: String { "StoredCustomHeaders(***)" }
        var debugDescription: String { description }
    }

    private static let prefix = "songbird.headers.v1."

    // A version-5 UUID in a namespace of its own, apart from an account's token and its native credentials.
    static func storageID(for accountId: UUID) -> UUID {
        let namespace = "me.joshpatra.songbird.custom-headers.v1.\(accountId.uuidString.lowercased())"
        var bytes = Array(SHA256.hash(data: Data(namespace.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }

    static func encode(_ headers: CustomHeaders) throws -> String {
        prefix + (try JSONEncoder().encode(Payload(version: 1, headers: headers))).base64EncodedString()
    }

    /// The saved headers, or none when nothing readable is stored.
    static func decode(_ stored: String?) -> CustomHeaders {
        guard let stored, stored.hasPrefix(prefix),
            let data = Data(base64Encoded: String(stored.dropFirst(prefix.count))),
            let payload = try? JSONDecoder().decode(Payload.self, from: data), payload.version == 1
        else {
            return CustomHeaders()
        }
        return payload.headers
    }
}

/// The certificates an account trusts as they are kept in the Keychain. A fingerprint is no secret, but whoever
/// could change a saved one could put another server in the place of the listener's, so the pins are kept where
/// the token is, never in database settings or account rows.
enum StoredServerTrust {
    private struct Payload: Codable {
        let version: Int
        let certificates: ServerTrustPins
    }

    private static let prefix = "songbird.trust.v1."

    // A version-5 UUID in a namespace of its own, apart from an account's token, its native credentials and its
    // custom headers.
    static func storageID(for accountId: UUID) -> UUID {
        let namespace = "me.joshpatra.songbird.server-trust.v1.\(accountId.uuidString.lowercased())"
        var bytes = Array(SHA256.hash(data: Data(namespace.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }

    static func encode(_ certificates: ServerTrustPins) throws -> String {
        prefix + (try JSONEncoder().encode(Payload(version: 1, certificates: certificates))).base64EncodedString()
    }

    /// The saved pins, or none when nothing readable is stored: what can't be read is never trusted.
    static func decode(_ stored: String?) -> ServerTrustPins {
        guard let stored, stored.hasPrefix(prefix),
            let data = Data(base64Encoded: String(stored.dropFirst(prefix.count))),
            let payload = try? JSONDecoder().decode(Payload.self, from: data), payload.version == 1
        else {
            return ServerTrustPins()
        }
        return payload.certificates
    }
}

// Cached reads use `values` only; Keychain work holds `access` without blocking snapshot reads.
final class CachedTokenStore: TokenStore, Sendable {
    private enum Entry: Sendable {
        case token(String?)
    }

    private let store: any TokenStore
    private let access = NSLock()
    private let values = Mutex<[UUID: Entry]>([:])

    init(_ store: any TokenStore) { self.store = store }

    func cachedToken(for accountId: UUID) -> String? {
        values.withLock {
            guard let entry = $0[accountId], case .token(let token) = entry else { return nil }
            return token
        }
    }

    func token(for accountId: UUID) throws -> String? {
        try access.withLock {
            if let entry = values.withLock({ $0[accountId] }), case .token(let token) = entry {
                return token
            }
            let token = try store.token(for: accountId)
            values.withLock { $0[accountId] = .token(token) }
            return token
        }
    }

    func setToken(_ token: String, for accountId: UUID) throws {
        try access.withLock {
            try store.setToken(token, for: accountId)
            values.withLock { $0[accountId] = .token(token) }
        }
    }

    func removeToken(for accountId: UUID) throws {
        try access.withLock {
            try store.removeToken(for: accountId)
            values.withLock { $0[accountId] = .token(nil) }
        }
    }
}

/// An in-memory store for tests and previews.
// `lock` guards the token dictionary.
public final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [UUID: String] = [:]

    public init() {}

    public func token(for accountId: UUID) throws -> String? {
        lock.withLock { tokens[accountId] }
    }

    public func setToken(_ token: String, for accountId: UUID) throws {
        lock.withLock { tokens[accountId] = token }
    }

    public func removeToken(for accountId: UUID) throws {
        _ = lock.withLock { tokens.removeValue(forKey: accountId) }
    }
}
