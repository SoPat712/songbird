import Foundation
import SongbirdModels

/// Unauthenticated discovery for Jellyfin, allstarr and native Subsonic servers.
public struct ServerProbe: ServerProbing {
    private let session: URLSession
    /// The listener's own headers, sent with every check of a server behind a protected address.
    private let customHeaders: CustomHeaders

    public init(session: URLSession = .api, customHeaders: CustomHeaders = CustomHeaders()) {
        self.session = session
        self.customHeaders = customHeaders
    }

    /// The same probe sending these headers.
    public func withCustomHeaders(_ headers: CustomHeaders) -> any ServerProbing {
        ServerProbe(session: session, customHeaders: headers)
    }

    /// Normalizes what someone typed ("jfm.example.com", "192.168.1.20:8096") into candidate URLs.
    public static func candidates(for input: String) -> [URL] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(
            in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return [] }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            guard let url = URL(string: trimmed), url.host() != nil else { return [] }
            return [url]
        }
        guard !trimmed.contains("://"),
            var components = URLComponents(string: "https://\(trimmed)"),
            let https = components.url, https.host() != nil
        else { return [] }
        var urls = [https]
        guard https.isPrivateNetworkAddress else { return urls }
        components.scheme = "http"
        if let http = components.url { urls.append(http) }
        if components.port == nil {
            // Jellyfin's usual port, then Navidrome's.
            for port in [8096, 4533] {
                components.port = port
                if let url = components.url { urls.append(url) }
            }
        }
        return urls
    }

    /// Asks one address for its public identity, sharing a check already on its way.
    /// `reuseVerified` uses its last successful check during connection setup; retries ask afresh.
    public func summary(
        at address: URL, timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(), reuseVerified: Bool = false
    ) async throws -> ServerSummary {
        try await probe(at: address, timeout: timeout, securityPolicy: securityPolicy, reuseVerified: reuseVerified)
            .summary
    }

    /// Public product metadata for a Jellyfin, Allstarr or Subsonic server, sharing a check already on its way.
    public func probe(
        at address: URL, timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(), reuseVerified: Bool = false
    ) async throws -> ServerProbeResult {
        try securityPolicy.validate(address)
        return try await ServerProbeRequests.shared.probe(
            for: .init(
                address: address, session: session, securityPolicy: securityPolicy, customHeaders: customHeaders),
            reuseVerified: reuseVerified
        ) { [self] in
            do {
                let jellyfin = try await requestJellyfin(at: address, timeout: timeout, securityPolicy: securityPolicy)
                return ServerProbeResult(
                    summary: jellyfin.summary, kind: jellyfin.kind, productName: jellyfin.productName,
                    productVersion: jellyfin.summary.version
                )
            } catch let error as URLError {
                // An unreachable server isn't a Subsonic server either; only a server that answers as something
                // other than Jellyfin gets the Subsonic check.
                throw error
            } catch {
                try Task.checkCancellation()
                return try await subsonicProbe(securityPolicy: securityPolicy)
                    .probe(at: address, timeout: timeout, securityPolicy: securityPolicy)
            }
        }
    }

    /// Identifies the native protocol and product before choosing an authentication flow.
    public func detect(
        at address: URL, timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy()
    ) async throws -> DetectedMusicServer {
        try securityPolicy.validate(address)
        let jellyfin: DetectedMusicServer?
        var refused = false
        do {
            jellyfin = try await requestJellyfin(at: address, timeout: timeout, securityPolicy: securityPolicy)
        } catch {
            try Task.checkCancellation()
            refused = (error as? ServerError) == .accessRefused
            jellyfin = nil
        }
        if let jellyfin {
            let advertised = jellyfin.productName.localizedCaseInsensitiveContains("allstarr")
            // allstarr's session answers a listener, so before sign-in a server that has it may refuse the look (401
            // or 403) rather than answer it. It refuses in its own words (`code` and `error`): a proxy that turns
            // unknown paths away with a 401 or 403 of its own is no sign of allstarr. The product name can be anything.
            let capabilities: AllstarrCapabilities?
            let refusesUnsignedSession: Bool
            do {
                capabilities = try await AllstarrDetector(session: session).capabilities(
                    at: address, authorization: "", securityPolicy: securityPolicy, customHeaders: customHeaders
                )
                refusesUnsignedSession = false
            } catch {
                capabilities = nil
                refusesUnsignedSession = (error as? AllstarrServiceError)?.isAllstarrsRefusal == true
            }
            try Task.checkCancellation()
            // allstarr answers for the Jellyfin behind it, and may give its own version here.
            if !advertised, capabilities == nil, !refusesUnsignedSession,
                JellyfinVersion.isTooOld(jellyfin.summary.version)
            {
                throw ServerError.jellyfinTooOld(version: jellyfin.summary.version ?? "")
            }
            let summary =
                advertised
                ? ServerSummary(
                    id: jellyfin.summary.id, name: jellyfin.summary.name,
                    version: capabilities?.serverVersion ?? jellyfin.summary.version, address: address
                ) : jellyfin.summary
            return DetectedMusicServer(
                summary: summary,
                kind: advertised || capabilities != nil || refusesUnsignedSession ? .allstarr : .jellyfin,
                productName: jellyfin.productName
            )
        }
        let info: SubsonicServerInfo
        do {
            info = try await subsonicProbe(securityPolicy: securityPolicy)
                .details(at: address, timeout: timeout, securityPolicy: securityPolicy)
        } catch {
            // Nothing here answered as a music server, and something turned Songbird away: saying so beats
            // "unreachable", which sends the listener looking for a wrong address.
            if refused, !Task.isCancelled { throw ServerError.accessRefused }
            throw error
        }
        let supportsAPIKey =
            info.isOpenSubsonic
            ? await supportsSubsonicAPIKey(at: address, timeout: timeout, securityPolicy: securityPolicy) : false
        try Task.checkCancellation()
        return DetectedMusicServer(
            summary: info.summary, kind: .subsonic, productName: info.serverType,
            isOpenSubsonic: info.isOpenSubsonic, supportsAPIKey: supportsAPIKey
        )
    }

    /// How long an earlier address may still answer once a later one has.
    private static let earlierAddressGrace: Duration = .seconds(1)

    /// Returns the recognized server and its product metadata. The candidates are in order of preference and asked
    /// together: one computer can run Jellyfin and Navidrome side by side, and which of them a bare address means
    /// must not depend on which answers a moment sooner.
    public func firstDetected(
        _ candidates: [URL], timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy()
    ) async throws -> DetectedMusicServer {
        guard !candidates.isEmpty else { throw ServerError.badAddress }
        enum Answer: Sendable {
            case server(DetectedMusicServer, Int)
            case nothing(Int, ServerError?)
            case graceOver
        }
        return try await withThrowingTaskGroup(of: Answer.self) { group in
            for (index, address) in candidates.enumerated() {
                group.addTask {
                    do {
                        return .server(
                            try await detect(at: address, timeout: timeout, securityPolicy: securityPolicy), index)
                    } catch {
                        return .nothing(index, error as? ServerError)
                    }
                }
            }
            var refused = false
            var tooOld: ServerError?
            var waiting = Set(candidates.indices)
            var found: (server: DetectedMusicServer, index: Int)?
            for try await answer in group {
                try Task.checkCancellation()
                switch answer {
                case .server(let server, let index):
                    waiting.remove(index)
                    if found == nil {
                        group.addTask {
                            try? await Task.sleep(for: Self.earlierAddressGrace)
                            return .graceOver
                        }
                    }
                    if index < found?.index ?? .max { found = (server, index) }
                case .nothing(let index, let error):
                    waiting.remove(index)
                    refused = refused || error == .accessRefused
                    if case .jellyfinTooOld = error { tooOld = error }
                case .graceOver:
                    waiting.removeAll()
                }
                if let found, !waiting.contains(where: { $0 < found.index }) {
                    group.cancelAll()
                    return found.server
                }
            }
            try Task.checkCancellation()
            // The most telling answer wins: a server found but too old, then an address that turned Songbird away.
            throw tooOld ?? (refused ? .accessRefused : .unreachable)
        }
    }

    private func subsonicProbe(securityPolicy: TransportSecurityPolicy) -> SubsonicServerProbe {
        SubsonicServerProbe(
            transport: SubsonicSessionTransport(session: session, securityPolicy: securityPolicy),
            customHeaders: customHeaders)
    }

    private func requestJellyfin(
        at address: URL, timeout: TimeInterval, securityPolicy: TransportSecurityPolicy
    ) async throws -> DetectedMusicServer {
        struct PublicInfo: Decodable {
            let Id: String?
            let ServerName: String?
            let Version: String?
            let ProductName: String?
        }
        let url = address.appending(path: "System/Info/Public")
        try securityPolicy.validate(url)
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        customHeaders.apply(to: &request)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await securityPolicy.data(for: request, session: session)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw ServerError.notJellyfin }
        // A protecting proxy (Cloudflare Access and the like) answers in the server's place: with 401 or 403, or
        // with its own sign-in page, which a redirect to another host ends at.
        let refused =
            http.statusCode == 401 || http.statusCode == 403
            || (response.url.map { !RedirectHeaders.isSameHost($0, url) } ?? false)
        guard http.statusCode == 200, let info = try? JSONDecoder().decode(PublicInfo.self, from: data),
            let id = info.Id, !id.isEmpty
        else {
            throw refused ? ServerError.accessRefused : ServerError.notJellyfin
        }
        return DetectedMusicServer(
            summary: ServerSummary(
                id: id, name: info.ServerName ?? "Jellyfin", version: info.Version, address: address),
            kind: info.ProductName?.localizedCaseInsensitiveContains("allstarr") == true ? .allstarr : .jellyfin,
            productName: info.ProductName
        )
    }

    private func supportsSubsonicAPIKey(
        at address: URL, timeout: TimeInterval, securityPolicy: TransportSecurityPolicy
    ) async -> Bool {
        guard var components = URLComponents(url: address, resolvingAgainstBaseURL: false) else { return false }
        var prefix = address.path(percentEncoded: false)
        while prefix.hasSuffix("/") { prefix.removeLast() }
        components.path = prefix + "/rest/getOpenSubsonicExtensions.view"
        components.queryItems = [
            URLQueryItem(name: "f", value: "json"), URLQueryItem(name: "v", value: "1.16.1"),
            URLQueryItem(name: "c", value: "Songbird"),
        ]
        components.fragment = nil
        guard let url = components.url else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = max(1, timeout)
        customHeaders.apply(to: &request)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard
            let (data, response) = try? await SubsonicSessionTransport(session: session, securityPolicy: securityPolicy)
                .data(for: request), response.statusCode == 200,
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let envelope = root["subsonic-response"] as? [String: Any], envelope["status"] as? String == "ok",
            let extensions = envelope["openSubsonicExtensions"] as? [[String: Any]]
        else { return false }
        return extensions.contains { item in
            item["name"] as? String == "apiKeyAuthentication"
                && (item["versions"] as? [Int])?.contains(where: { $0 >= 1 }) == true
        }
    }

    /// Returns the first recognized server, optionally requiring a remembered server ID.
    public func firstReachable(
        _ candidates: [URL], timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(),
        serverId: String? = nil, reuseVerified: Bool = false
    ) async throws -> ServerSummary {
        guard !candidates.isEmpty else { throw ServerError.badAddress }
        return try await withThrowingTaskGroup(of: ServerSummary?.self) { group in
            for url in candidates {
                group.addTask {
                    try? await summary(
                        at: url, timeout: timeout, securityPolicy: securityPolicy, reuseVerified: reuseVerified)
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
            throw ServerError.unreachable
        }
    }
}

public enum ServerError: LocalizedError, Equatable {
    case badAddress
    case unreachable
    case notJellyfin
    /// Something at the address answered, and turned Songbird away without being a music server: most often a
    /// proxy that protects the server and wants the listener's own headers (`CustomHeaders`).
    case accessRefused
    case wrongCredentials
    /// The server knows the account and won't let it in: turned off, or outside the hours it may be used.
    case signInNotAllowed
    /// Jellyfin before 10.9 lacks the routes that albums, artists, favorites and playlists are read from.
    case jellyfinTooOld(version: String)
    /// The server takes no signed sign-in for this listener: most often their password is checked elsewhere (LDAP).
    case signInMethodRefused
    /// An API key the server doesn't know or no longer accepts.
    case wrongAPIKey
    /// The server could not complete the request; signing in again may work later.
    case serverProblem
    case quickConnectDisabled
    case quickConnectExpired
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .badAddress: String(localized: "That doesn't look like a server address.")
        case .unreachable: String(localized: "Couldn't reach a music server at that address.")
        case .notJellyfin: String(localized: "That address answered, but it isn't a supported music server.")
        case .accessRefused:
            String(
                localized:
                    "This address answered, but not as a music server. If it's protected, add its headers under Advanced."
            )
        case .wrongCredentials: String(localized: "That username and password didn't work.")
        case .signInMethodRefused:
            String(
                localized:
                    "This server doesn't take your password from Songbird. If it offers API keys, sign in with one.")
        case .wrongAPIKey: String(localized: "That API key didn't work.")
        case .signInNotAllowed:
            String(
                localized:
                    "The server isn't letting this account in. It may be turned off or limited to certain hours. Ask your server's admin."
            )
        case .jellyfinTooOld(let version) where version.isEmpty:
            String(localized: "Songbird needs Jellyfin \(JellyfinVersion.minimum) or newer. Update your server.")
        case .jellyfinTooOld(let version):
            String(
                localized: "This server runs Jellyfin \(version). Songbird needs \(JellyfinVersion.minimum) or newer.")
        case .serverProblem: String(localized: "The server is having trouble. Try again in a moment.")
        case .quickConnectDisabled: String(localized: "Quick Connect is turned off on this server.")
        case .quickConnectExpired: String(localized: "That code expired. Try again for a new one.")
        case .unexpected(let detail): String(localized: "Something went wrong: \(detail)")
        }
    }
}

/// The oldest Jellyfin that Songbird works with.
public enum JellyfinVersion {
    public static let minimum = "10.9"

    /// Whether a version a server gave is one Songbird can't use. One that can't be read is let through: a build
    /// with a name of its own says nothing about its age.
    public static func isTooOld(_ version: String?) -> Bool {
        guard let parts = version?.split(separator: ".").prefix(2).map({ Int($0) }), parts.count == 2,
            let major = parts[0], let minor = parts[1]
        else { return false }
        return (major, minor) < (10, 9)
    }
}
