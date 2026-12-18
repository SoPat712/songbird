import Foundation
import SongbirdModels

/// allstarr's web dashboard, opened from Settings at its own address: the listener signs in there, and the in-app
/// browser keeps that sign-in between visits. The one-time signed-in link is no longer asked for.
public struct AllstarrDashboard: Sendable {
    public let connection: JellyfinConnection
    private let dashboardURL: URL

    /// Nil unless allstarr advertises a dashboard address this listener can open.
    public init?(connection: JellyfinConnection, capabilities: AllstarrCapabilities?) {
        guard let capabilities, let address = capabilities.dashboard?.url,
            let dashboardURL = URL(string: address, relativeTo: connection.baseURL)?.absoluteURL,
            ["https", "http"].contains(dashboardURL.scheme?.lowercased() ?? ""),
            let host = dashboardURL.host, !host.isEmpty
        else { return nil }
        self.connection = connection
        self.dashboardURL = dashboardURL
    }

    /// The dashboard's own address, for signing in there directly.
    public var url: URL? { dashboardURL }
}
