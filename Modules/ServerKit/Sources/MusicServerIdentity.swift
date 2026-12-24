import Foundation
import SongbirdModels

/// The protocol and optional gateway used by a saved music account.
public enum MusicServerKind: String, Codable, Hashable, Sendable {
    /// The Jellyfin music API.
    case jellyfin
    /// Jellyfin's API with allstarr's optional services.
    case allstarr
    /// A native Subsonic or OpenSubsonic API.
    case subsonic
}

/// Public server information used to choose the native sign-in flow.
public struct DetectedMusicServer: Hashable, Sendable {
    /// The common server identity and display information.
    public let summary: ServerSummary
    /// The native backend used for authentication and music requests.
    public let kind: MusicServerKind
    /// The implementation's name, such as Jellyfin, allstarr or Navidrome.
    public let productName: String
    /// Whether the server advertises OpenSubsonic support.
    public let isOpenSubsonic: Bool
    /// Whether unauthenticated extension discovery advertised API key authentication.
    public let supportsAPIKey: Bool

    /// Creates public metadata, using the backend's usual product name when none is supplied.
    public init(
        summary: ServerSummary, kind: MusicServerKind = .jellyfin, productName: String? = nil,
        isOpenSubsonic: Bool = false, supportsAPIKey: Bool = false
    ) {
        self.summary = summary
        self.kind = kind
        let defaultProduct =
            switch kind {
            case .jellyfin: "Jellyfin"
            case .allstarr: "allstarr"
            case .subsonic: isOpenSubsonic ? "OpenSubsonic" : "Subsonic"
            }
        let product = productName ?? defaultProduct
        self.productName = product.lowercased() == "navidrome" ? "Navidrome" : product
        self.isOpenSubsonic = isOpenSubsonic
        self.supportsAPIKey = supportsAPIKey
    }
}

// Only public product metadata is persisted beside the account. Credentials belong to TokenStore.
struct MusicServerMetadata: Codable, Equatable, Sendable {
    let kind: MusicServerKind
    let productName: String
    let version: String?
    let isOpenSubsonic: Bool
    let supportsAPIKey: Bool

    init(_ server: DetectedMusicServer) {
        kind = server.kind
        productName = server.productName
        version = server.summary.version
        isOpenSubsonic = server.isOpenSubsonic
        supportsAPIKey = server.supportsAPIKey
    }

    func detectedServer(for account: Account, address: URL) -> DetectedMusicServer {
        DetectedMusicServer(
            summary: ServerSummary(id: account.serverId, name: account.serverName, version: version, address: address),
            kind: kind, productName: productName, isOpenSubsonic: isOpenSubsonic, supportsAPIKey: supportsAPIKey
        )
    }
}
