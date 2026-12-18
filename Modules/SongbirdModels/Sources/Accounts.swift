import Darwin
import Foundation

/// Facts a server reports about itself before anyone signs in.
public struct ServerSummary: Hashable, Sendable {
    public let id: String
    public let name: String
    public let version: String?
    public let address: URL

    public init(id: String, name: String, version: String?, address: URL) {
        self.id = id
        self.name = name
        self.version = version
        self.address = address
    }
}

/// A user the server lists on its sign-in screen.
public struct PublicUser: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let hasPassword: Bool

    public init(id: String, name: String, hasPassword: Bool) {
        self.id = id
        self.name = name
        self.hasPassword = hasPassword
    }
}

/// One of the music libraries a server shares with the signed-in user.
public struct MusicLibrary: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One signed-in user on one server. The access token lives in the Keychain, never here.
public struct Account: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var serverId: String
    public var serverName: String
    public var userId: String
    public var userName: String
    /// Every address this server can be reached at, e.g. a home LAN address and a public one.
    public var addresses: [URL]
    public var isAllstarr: Bool
    /// Whether this account has explicitly approved hosts for unencrypted HTTP connections.
    public var allowsInsecureHTTP: Bool
    /// The exact hosts approved for unencrypted HTTP; approval never extends to other addresses.
    public var insecureHTTPHosts: [String]
    /// The music libraries every list comes from, in the server's order, or none for all of them.
    public var musicLibraries: [MusicLibrary]
    /// Whether Songbird has asked which music library to show, or found nothing to choose between.
    public var hasAskedForMusicLibrary: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        serverId: String,
        serverName: String,
        userId: String,
        userName: String,
        addresses: [URL],
        isAllstarr: Bool = false,
        allowsInsecureHTTP: Bool = false,
        insecureHTTPHosts: [String] = [],
        musicLibraries: [MusicLibrary] = [],
        hasAskedForMusicLibrary: Bool = false,
        createdAt: Date = .now
    ) {
        self.id = id
        self.serverId = serverId
        self.serverName = serverName
        self.userId = userId
        self.userName = userName
        self.addresses = addresses
        self.isAllstarr = isAllstarr
        self.allowsInsecureHTTP = allowsInsecureHTTP
        self.insecureHTTPHosts = insecureHTTPHosts
        self.musicLibraries = musicLibraries
        self.hasAskedForMusicLibrary = hasAskedForMusicLibrary
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, serverId, serverName, userId, userName, addresses, isAllstarr
        case allowsInsecureHTTP, insecureHTTPHosts, hasAskedForMusicLibrary, createdAt
        case musicLibraries = "musicLibrary"
    }

    /// Restores saved accounts, treating older payloads as having no remote HTTP consent
    /// and as showing all music libraries without having asked. A choice saved before several
    /// libraries could be chosen is a single library rather than a list.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        serverId = try values.decode(String.self, forKey: .serverId)
        serverName = try values.decode(String.self, forKey: .serverName)
        userId = try values.decode(String.self, forKey: .userId)
        userName = try values.decode(String.self, forKey: .userName)
        addresses = try values.decode([URL].self, forKey: .addresses)
        isAllstarr = try values.decode(Bool.self, forKey: .isAllstarr)
        allowsInsecureHTTP = try values.decodeIfPresent(Bool.self, forKey: .allowsInsecureHTTP) ?? false
        insecureHTTPHosts = try values.decodeIfPresent([String].self, forKey: .insecureHTTPHosts) ?? []
        if let libraries = try? values.decodeIfPresent([MusicLibrary].self, forKey: .musicLibraries) {
            musicLibraries = libraries
        } else {
            musicLibraries = try values.decodeIfPresent(MusicLibrary.self, forKey: .musicLibraries).map { [$0] } ?? []
        }
        hasAskedForMusicLibrary = try values.decodeIfPresent(Bool.self, forKey: .hasAskedForMusicLibrary) ?? false
        createdAt = try values.decode(Date.self, forKey: .createdAt)
    }

    /// Saves every music library as no choice at all, as before several could be chosen.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(serverId, forKey: .serverId)
        try values.encode(serverName, forKey: .serverName)
        try values.encode(userId, forKey: .userId)
        try values.encode(userName, forKey: .userName)
        try values.encode(addresses, forKey: .addresses)
        try values.encode(isAllstarr, forKey: .isAllstarr)
        try values.encode(allowsInsecureHTTP, forKey: .allowsInsecureHTTP)
        try values.encode(insecureHTTPHosts, forKey: .insecureHTTPHosts)
        try values.encodeIfPresent(musicLibraries.isEmpty ? nil : musicLibraries, forKey: .musicLibraries)
        try values.encode(hasAskedForMusicLibrary, forKey: .hasAskedForMusicLibrary)
        try values.encode(createdAt, forKey: .createdAt)
    }

    /// The address shown to people: the first one that isn't a private LAN address, else the first.
    public var displayAddress: String {
        let preferred = addresses.first { !$0.isPrivateNetworkAddress } ?? addresses.first
        return preferred?.host() ?? serverName
    }
}

extension URL {
    /// True for private, loopback and link-local IP addresses, `.local` names and single-label hosts.
    public var isPrivateNetworkAddress: Bool {
        guard var host = host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
            guard host.contains(":") else { return false }
        }
        if host.contains(":") {
            let scopedParts = host.split(separator: "%", omittingEmptySubsequences: false)
            guard
                scopedParts.count == 1
                    || (scopedParts.count == 2 && !scopedParts[1].isEmpty
                        && scopedParts[1].utf8.allSatisfy {
                            (48...57).contains($0) || (97...122).contains($0)
                                || $0 == 45 || $0 == 46 || $0 == 95 || $0 == 126
                        })
            else { return false }
            let literal = String(scopedParts[0])
            var address = in6_addr()
            guard literal.withCString({ inet_pton(AF_INET6, $0, &address) }) == 1 else { return false }
            let bytes = withUnsafeBytes(of: address) { Array($0) }
            if bytes[0] & 0xfe == 0xfc { return true }
            if bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80 { return true }
            if bytes.prefix(15).allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
            if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
                return Self.isPrivateIPv4Address(Array(bytes.suffix(4)))
            }
            return false
        }
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }

        if host.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) {
            let parts = host.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4 else { return false }
            var octets: [UInt8] = []
            for part in parts {
                guard !part.isEmpty, part.count == 1 || part.first != "0", let octet = UInt8(part) else {
                    return false
                }
                octets.append(octet)
            }
            return Self.isPrivateIPv4Address(octets)
        }

        // Alternative numeric IPv4 forms must not become single-label host approvals.
        if host.hasPrefix("0x"),
            host.dropFirst(2).utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            })
        {
            return false
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253,
            labels.allSatisfy({ label in
                !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
                    && label.utf8.allSatisfy {
                        (48...57).contains($0) || (97...122).contains($0) || $0 == 45
                    }
            })
        else { return false }
        return labels.count == 1 || labels.last == "local"
    }

    private static func isPrivateIPv4Address(_ octets: [UInt8]) -> Bool {
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): true
        case (172, 16...31): true
        default: false
        }
    }
}
