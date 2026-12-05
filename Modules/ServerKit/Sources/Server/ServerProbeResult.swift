import SongbirdModels
import Foundation

/// Public server identity and protocol metadata available before sign-in.
public struct ServerProbeResult: Hashable, Sendable {
    /// Stable identity, display name and the address that answered.
    public let summary: ServerSummary
    /// The server protocol family, including Allstarr's Jellyfin-compatible API.
    public let kind: MusicServerKind
    /// The server software's name, distinct from its configured display name.
    public let productName: String?
    /// The server software's version, distinct from its API version.
    public let productVersion: String?
    /// The protocol version when the server reports one separately.
    public let apiVersion: String?
    /// Whether the server advertises OpenSubsonic support.
    public let isOpenSubsonic: Bool
    /// OpenSubsonic extension names and the versions reported by the server.
    public let extensions: [String: [Int]]

    /// Creates public probe metadata without retaining authentication credentials.
    public init(
        summary: ServerSummary, kind: MusicServerKind, productName: String?, productVersion: String?,
        apiVersion: String? = nil, isOpenSubsonic: Bool = false, extensions: [String: [Int]] = [:]
    ) {
        self.summary = summary
        self.kind = kind
        self.productName = productName
        self.productVersion = productVersion
        self.apiVersion = apiVersion
        self.isOpenSubsonic = isOpenSubsonic
        self.extensions = extensions
    }
}
