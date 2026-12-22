import Foundation
import SongbirdModels

/// Transport permission for a verified server and listener headers restricted to its own images.
public struct ArtworkAuthorization: Equatable, Sendable {
    private let serverURL: URL
    private let requestHeaders: [String: String]
    private let insecureHTTPHost: String?
    private let asksWithoutStandIns: Bool
    /// The server's other addresses, as the account knows them (at home, away). No header goes to them; they only
    /// say which covers are this server's, so one saved under one address is found again from another (`asked`).
    private let otherAddresses: [URL]

    /// Snapshots an active server URL that has passed the account's transport policy.
    /// An active remote HTTP origin carries its existing consent; other hosts remain unapproved.
    /// `asksWithoutStandIns` is for an Allstarr server (see `asked`).
    public init(
        serverURL: URL, headers: [String: String], asksWithoutStandIns: Bool = false, otherAddresses: [URL] = []
    ) {
        self.serverURL = serverURL
        requestHeaders = headers
        self.asksWithoutStandIns = asksWithoutStandIns
        self.otherAddresses = otherAddresses
        insecureHTTPHost =
            serverURL.scheme?.lowercased() == "http" && !serverURL.isPrivateNetworkAddress
            ? Self.host(for: serverURL) : nil
    }

    /// The immutable request snapshot used by the shared artwork pipeline.
    public var authorizer: ArtworkAuthorization { self }

    /// Looks up listener headers while keeping the transport snapshot attached to the request.
    public func callAsFunction(_ url: URL) -> [String: String]? { headers(for: url) }

    /// Returns headers for any image on this server's origin, never another host or port. allstarr's own routes need
    /// them, and so do item images of songs only allstarr knows, such as a ListenBrainz mix's recordings.
    public func headers(for url: URL) -> [String: String]? {
        guard let origin = Self.origin(for: serverURL), let target = Self.origin(for: url),
            origin.scheme == target.scheme, origin.host == target.host, origin.port == target.port
        else { return nil }
        return requestHeaders
    }

    /// The address a cover is asked at. On an Allstarr server an item's picture in Jellyfin's shape is asked with
    /// `standin=0`: where a service gives a song or an album no cover, the server otherwise sends that service's
    /// mark as the picture, for apps that draw nothing themselves. With the marker it answers 404 and Songbird draws
    /// its own mark for a missing cover (Allstarr 07df2de0). The marker goes first, so an
    /// address has one spelling whether its tag was there from the start or set later (`CoverVersions`).
    public func asked(_ url: URL) -> URL {
        guard asksWithoutStandIns, isOnServer(url) else { return url }
        return Self.withoutStandIn(url)
    }

    /// A cover's address with the marker, where it is an item's picture in Jellyfin's shape.
    static func withoutStandIn(_ url: URL) -> URL {
        guard url.path(percentEncoded: false).hasSuffix("/Images/Primary"),
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.queryItems?.contains(where: { $0.name == standInMarker }) != true
        else { return url }
        components.queryItems = [URLQueryItem(name: standInMarker, value: "0")] + (components.queryItems ?? [])
        return components.url ?? url
    }

    private static let standInMarker = "standin"

    /// Whether `url` is at one of this server's addresses: the active one, or another the account knows it by.
    private func isOnServer(_ url: URL) -> Bool {
        if headers(for: url) != nil { return true }
        guard let target = Self.origin(for: url) else { return false }
        return otherAddresses.contains { address in
            guard let origin = Self.origin(for: address) else { return false }
            return origin == target
        }
    }

    static func isAllstarrURL(_ url: URL) -> Bool {
        url.path(percentEncoded: false).contains("/allstarr/")
    }

    func allowsInsecureHTTP(for url: URL) -> Bool {
        url.scheme?.lowercased() == "http" && insecureHTTPHost != nil && Self.host(for: url) == insecureHTTPHost
    }

    private static func host(for url: URL) -> String? {
        guard var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        return host
    }

    private static func origin(for url: URL) -> (scheme: String, host: String, port: Int)? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = url.host(percentEncoded: false), !host.isEmpty
        else { return nil }
        return (scheme, host.lowercased(), url.port ?? (scheme == "https" ? 443 : 80))
    }
}

/// Stable cover identity independent of per-request Subsonic URL authentication.
public enum ArtworkCacheIdentity {
    /// Keys Subsonic covers by server, cover ID and size, preserving every other artwork URL exactly.
    public static func url(for url: URL) -> URL {
        guard url.deletingLastPathComponent().lastPathComponent == "rest",
            ["getCoverArt", "getCoverArt.view"].contains(url.lastPathComponent),
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let id = components.queryItems?.first(where: { $0.name == "id" }),
            let value = id.value, !value.isEmpty
        else { return url }
        let size = components.queryItems?.first(where: { $0.name == "size" })
        components.queryItems = [id] + (size.map { [$0] } ?? [])
        components.fragment = nil
        return components.url ?? url
    }
}

struct ArtworkRequestKey: Hashable, Sendable {
    let url: URL
    // Separate in-flight account snapshots while keeping authentication out of stored cover identities.
    let authorizationRevision: UInt64

    init(url: URL, authorizationRevision: UInt64) {
        self.url = ArtworkCacheIdentity.url(for: url)
        self.authorizationRevision = authorizationRevision
    }
}
