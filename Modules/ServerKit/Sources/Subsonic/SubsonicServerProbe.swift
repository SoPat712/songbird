import CryptoKit
import Foundation
import SongbirdModels
import SubsonicAPI

/// Native Subsonic ping details retained alongside the server-neutral probe result.
public struct SubsonicServerInfo: Sendable {
    /// The app's common server identity and display information.
    public let summary: ServerSummary
    /// The implementation's name, such as Navidrome, when supplied.
    public let serverType: String?
    /// The implementation's version, distinct from the API version.
    public let serverVersion: String?
    /// The Subsonic protocol version reported by ping.
    public let apiVersion: String
    /// Whether the server identifies itself as OpenSubsonic.
    public let isOpenSubsonic: Bool
}

/// Recognizes Subsonic servers using their unauthenticated ping response.
public struct SubsonicServerProbe: ServerProbing {
    private let transport: (any HTTPTransport)?
    private let account: (serverId: String, addressIDs: Set<String>)?
    /// The listener's own headers, for a server behind a protected address.
    private var customHeaders: CustomHeaders

    /// Creates a probe using the shared API session or an injectable transport.
    public init(transport: (any HTTPTransport)? = nil, customHeaders: CustomHeaders = CustomHeaders()) {
        self.transport = transport
        self.customHeaders = customHeaders
        account = nil
    }

    /// A probe for a saved account. Subsonic servers have no identity of their own to compare, so each address the
    /// account was signed in at, or that was checked when it was added, answers with the account's server.
    init(transport: (any HTTPTransport)?, serverId: String, addresses: [URL]) {
        self.transport = transport
        customHeaders = CustomHeaders()
        account = (serverId, Set(addresses.compactMap { try? Self.identity($0) }))
    }

    /// The same probe sending these headers.
    public func withCustomHeaders(_ headers: CustomHeaders) -> any ServerProbing {
        var probe = self
        probe.customHeaders = headers
        return probe
    }

    /// Reads implementation and API metadata, accepting a ping that requests authentication.
    public func details(
        at address: URL, timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy()
    ) async throws -> SubsonicServerInfo {
        try securityPolicy.validate(address)
        let request = try Self.request(at: address, endpoint: "ping", timeout: timeout)
        let underlying = transport ?? SubsonicSessionTransport(session: .api, securityPolicy: securityPolicy)
        let secured = SubsonicPolicyTransport(
            underlying: underlying, securityPolicy: securityPolicy, customHeaders: customHeaders)
        let (data, response) = try await secured.data(for: request)
        try Task.checkCancellation()
        guard [200, 401, 403].contains(response.statusCode),
            let ping = try? JSONDecoder().decode(SubsonicPingEnvelope.self, from: data).response,
            !ping.version.isEmpty
        else { throw SubsonicLibraryError.notSubsonic }
        if ping.status != "ok" {
            guard ping.status == "failed", let code = ping.error?.code,
                [10, 40, 41, 42, 43, 44, 50].contains(code)
            else { throw SubsonicLibraryError.notSubsonic }
        }
        let addressID = try Self.identity(address)
        let summary = ServerSummary(
            id: account.flatMap { $0.addressIDs.contains(addressID) ? $0.serverId : nil } ?? addressID,
            name: ping.type ?? "Subsonic",
            version: ping.serverVersion ?? ping.version, address: address
        )
        return SubsonicServerInfo(
            summary: summary, serverType: ping.type, serverVersion: ping.serverVersion,
            apiVersion: ping.version, isOpenSubsonic: ping.openSubsonic ?? false
        )
    }

    /// Returns server-neutral metadata and any extensions available before authentication.
    public func probe(
        at address: URL, timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(), reuseVerified: Bool = false
    ) async throws -> ServerProbeResult {
        let info = try await details(at: address, timeout: timeout, securityPolicy: securityPolicy)
        let extensions: [String: [Int]]
        if info.isOpenSubsonic {
            extensions =
                (try? await advertisedExtensions(at: address, timeout: timeout, securityPolicy: securityPolicy)) ?? [:]
        } else {
            extensions = [:]
        }
        try Task.checkCancellation()
        return ServerProbeResult(
            summary: info.summary, kind: .subsonic, productName: info.serverType,
            productVersion: info.serverVersion, apiVersion: info.apiVersion,
            isOpenSubsonic: info.isOpenSubsonic, extensions: extensions
        )
    }

    /// Returns a stable address-derived identity because Subsonic does not expose a native server ID.
    public func summary(
        at address: URL, timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(), reuseVerified: Bool = false
    ) async throws -> ServerSummary {
        try await details(at: address, timeout: timeout, securityPolicy: securityPolicy).summary
    }

    private func advertisedExtensions(
        at address: URL, timeout: TimeInterval, securityPolicy: TransportSecurityPolicy
    ) async throws -> [String: [Int]] {
        let request = try Self.request(at: address, endpoint: "getOpenSubsonicExtensions", timeout: timeout)
        let underlying = transport ?? SubsonicSessionTransport(session: .api, securityPolicy: securityPolicy)
        let secured = SubsonicPolicyTransport(
            underlying: underlying, securityPolicy: securityPolicy, customHeaders: customHeaders)
        let (data, response) = try await secured.data(for: request)
        try Task.checkCancellation()
        guard response.statusCode == 200 else { return [:] }
        let result = try JSONDecoder().decode(SubsonicExtensionsEnvelope.self, from: data).response
        guard result.status == "ok" else { return [:] }
        var versions: [String: Set<Int>] = [:]
        for entry in result.openSubsonicExtensions ?? [] {
            versions[entry.name, default: []].formUnion(entry.versions)
        }
        return versions.mapValues { $0.sorted() }
    }

    private static func request(at address: URL, endpoint: String, timeout: TimeInterval) throws -> URLRequest {
        guard address.user == nil, address.password == nil,
            var components = URLComponents(url: address, resolvingAgainstBaseURL: false)
        else {
            throw URLError(.badURL)
        }
        var prefix = address.path(percentEncoded: false)
        while prefix.hasSuffix("/") { prefix.removeLast() }
        components.path = prefix + "/rest/" + endpoint + ".view"
        components.queryItems = [
            URLQueryItem(name: "f", value: "json"), URLQueryItem(name: "v", value: "1.16.1"),
            URLQueryItem(name: "c", value: "Songbird"),
        ]
        components.fragment = nil
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = max(1, timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Finds the first recognized server, optionally requiring a remembered address-derived identity.
    public func firstReachable(
        _ candidates: [URL], timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(),
        serverId: String? = nil, reuseVerified: Bool = false
    ) async throws -> ServerSummary {
        guard !candidates.isEmpty else { throw ServerError.badAddress }
        return try await withThrowingTaskGroup(of: ServerSummary?.self) { group in
            for candidate in candidates {
                group.addTask {
                    try? await summary(
                        at: candidate, timeout: timeout, securityPolicy: securityPolicy, reuseVerified: reuseVerified)
                }
            }
            for try await result in group {
                try Task.checkCancellation()
                if let result, serverId == nil || result.id == serverId {
                    group.cancelAll()
                    return result
                }
            }
            try Task.checkCancellation()
            throw SubsonicLibraryError.unreachable
        }
    }

    private static func identity(_ address: URL) throws -> String {
        guard var components = URLComponents(url: address, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if (components.scheme == "https" && components.port == 443)
            || (components.scheme == "http" && components.port == 80)
        {
            components.port = nil
        }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        components.query = nil
        components.fragment = nil
        guard let normalized = components.string else { throw URLError(.badURL) }
        return "subsonic-" + SHA256.hash(data: Data(normalized.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private struct SubsonicPingEnvelope: Decodable {
    let response: SubsonicPingResponse
    enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
}

private struct SubsonicPingResponse: Decodable {
    let status: String
    let version: String
    let type: String?
    let serverVersion: String?
    let openSubsonic: Bool?
    let error: Failure?

    struct Failure: Decodable { let code: Int }
}

private struct SubsonicExtensionsEnvelope: Decodable {
    let response: Response
    enum CodingKeys: String, CodingKey { case response = "subsonic-response" }

    struct Response: Decodable {
        let status: String
        let openSubsonicExtensions: [OpenSubsonicExtension]?
    }
}
