import Foundation
import SongbirdModels

/// An immutable account snapshot forwarding music operations to its native backend.
public struct MusicAccountConnection: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private enum Backend: Sendable {
        case jellyfin(JellyfinConnection)
        case subsonic(SubsonicConnection, deviceId: String, credentialGeneration: UUID?)
    }

    private let backend: Backend

    /// Wraps an existing Jellyfin or allstarr connection without changing its request identity.
    public init(_ connection: JellyfinConnection) { backend = .jellyfin(connection) }

    /// Wraps a native Subsonic connection with its nonsecret account revision.
    public init(_ connection: SubsonicConnection, deviceId: String, credentialGeneration: UUID? = nil) {
        backend = .subsonic(connection, deviceId: deviceId, credentialGeneration: credentialGeneration)
    }

    /// The Jellyfin connection used by optional Jellyfin and allstarr services.
    public var jellyfin: JellyfinConnection? {
        if case .jellyfin(let connection) = backend { connection } else { nil }
    }

    /// The native Subsonic connection, when this account uses that protocol.
    public var subsonic: SubsonicConnection? {
        if case .subsonic(let connection, _, _) = backend { connection } else { nil }
    }

    /// The verified server root, including its reverse-proxy prefix.
    public var baseURL: URL {
        switch backend {
        case .jellyfin(let connection): connection.baseURL
        case .subsonic(let connection, _, _): connection.baseURL
        }
    }

    /// The listener's native user identity; Subsonic uses its username.
    public var userId: String {
        switch backend {
        case .jellyfin(let connection): connection.userId
        case .subsonic(let connection, _, _): connection.username
        }
    }

    /// Jellyfin's authorization header; native Subsonic credentials never enter this header.
    public var authorization: String { jellyfin?.authorization ?? "" }

    /// Resource headers. Subsonic's native client signs its resource URLs, so only the listener's own headers for a
    /// protected address are left to send with them.
    public var headers: [String: String] {
        switch backend {
        case .jellyfin(let connection): connection.headers
        case .subsonic(let connection, _, _): connection.customHeaders.fields
        }
    }

    /// The listener's own headers for a request that carries no account header, none for an address at another host.
    public func customHeaderFields(for url: URL) -> [String: String] {
        switch backend {
        case .jellyfin(let connection): connection.customHeaderFields(for: url)
        case .subsonic(let connection, _, _): connection.customHeaderFields(for: url)
        }
    }

    /// The app installation's nonsecret device identity.
    public var deviceId: String {
        switch backend {
        case .jellyfin(let connection): connection.deviceId
        case .subsonic(_, let deviceId, _): deviceId
        }
    }

    /// Whether the Jellyfin-compatible backend supports allstarr services.
    public var isAllstarr: Bool { jellyfin?.isAllstarr ?? false }

    /// Exact host permissions carried by this account snapshot.
    public var securityPolicy: TransportSecurityPolicy {
        switch backend {
        case .jellyfin(let connection): connection.securityPolicy
        case .subsonic(let connection, _, _): connection.securityPolicy
        }
    }

    /// A nonsecret revision replaced when stored account credentials change.
    public var credentialGeneration: UUID? {
        switch backend {
        case .jellyfin(let connection): connection.credentialGeneration
        case .subsonic(_, _, let generation): generation
        }
    }

    /// Selected music libraries or folders; none selects every library.
    public var musicLibraryIds: [String] {
        switch backend {
        case .jellyfin(let connection): connection.musicLibraryIds
        case .subsonic(let connection, _, _): connection.musicFolderIds
        }
    }

    /// Playlists hidden on this device for this account.
    public var hiddenPlaylistIds: Set<String> {
        switch backend {
        case .jellyfin(let connection): connection.hiddenPlaylistIds
        case .subsonic(let connection, _, _): connection.hiddenPlaylistIds
        }
    }

    /// Optional features available from this snapshot's native library.
    public var capabilities: MusicServerCapabilities { musicLibrary.capabilities }

    /// The backend's music operations with account-specific folder and playlist filters.
    public var musicLibrary: any MusicLibraryClient {
        switch backend {
        case .jellyfin(let connection): connection.musicLibrary
        case .subsonic(let connection, _, _): connection.musicLibrary
        }
    }

    /// A stable read identity including credentials, their revision and account filters.
    public var scope: MusicLibraryScope {
        MusicLibraryScope(AccountMusicScope(library: musicLibrary.scope, credentialGeneration: credentialGeneration))
    }

    /// A description that never reflects backend credentials or signed resource URLs.
    public var description: String {
        subsonic == nil ? "MusicAccountConnection(jellyfin)" : "MusicAccountConnection(subsonic)"
    }

    /// The same credential-safe representation used by logs.
    public var debugDescription: String { description }

    /// Creates this account's native stream resolver with current playback preferences.
    public func musicStreamResolver(
        settings: StreamingQualitySettings = StreamingQualitySettings(),
        networkKind: @escaping @Sendable () -> NetworkKind,
        audioCodec: @escaping @Sendable (PlayableTrack) -> String? = { _ in nil },
        playSessionId: @escaping @Sendable () -> String = { UUID().uuidString }
    ) -> any MusicStreamResolving {
        switch backend {
        case .jellyfin(let connection):
            connection.musicStreamResolver(
                settings: settings, networkKind: networkKind, audioCodec: audioCodec, playSessionId: playSessionId
            )
        case .subsonic(let connection, _, _):
            connection.musicStreamResolver(settings: settings, networkKind: networkKind)
        }
    }

    /// Creates this account's ordered playback reporter.
    public func musicPlaybackReporter() -> any MusicPlaybackReporting {
        switch backend {
        case .jellyfin(let connection): connection.musicPlaybackReporter()
        case .subsonic(let connection, _, _): connection.musicPlaybackReporter()
        }
    }
}

private struct AccountMusicScope: Equatable, Sendable {
    let library: MusicLibraryScope
    let credentialGeneration: UUID?
}
