import SongbirdModels
import Foundation

/// What hearting a song that only streams does for this listener.
public enum AllstarrHeartAction: String, Codable, CaseIterable, Sendable {
    /// Just the heart.
    case heart
    /// The heart, and allstarr keeps a copy on the server (allstarr's default).
    case keep
    /// allstarr adds the song to the Jellyfin library, then hearts the library copy.
    case addToLibrary
}

/// The listener's allstarr preferences: `GET/PATCH /allstarr/v1/preferences`.
public struct AllstarrPreferences: Codable, Hashable, Sendable {
    public var heartAction: AllstarrHeartAction?

    public init(heartAction: AllstarrHeartAction? = nil) {
        self.heartAction = heartAction
    }
}

/// Reads and changes the listener's allstarr preferences. Nil unless the server offers them.
public struct AllstarrPreferencesClient: Sendable {
    private let client: AllstarrJSONClient
    /// v2 keeps the heart action beside the listener's library choice (`/allstarr/v2/me/preferences`); a change that
    /// names only the heart action leaves the libraries as they are.
    private let path: String

    public init?(connection: JellyfinConnection, capabilities: AllstarrCapabilities?, session: URLSession = .api) {
        guard let capabilities, capabilities.supports(.preferences) else { return nil }
        client = AllstarrJSONClient(connection: connection, session: session)
        path = capabilities.liveRoute(.v2Preferences, v2: "allstarr/v2/me/preferences", v1: "allstarr/v1/preferences")
    }

    public func load() async throws -> AllstarrPreferences {
        try await client.get(path)
    }

    /// Saves only the heart action and returns the preferences as the server now holds them.
    public func setHeartAction(_ action: AllstarrHeartAction) async throws -> AllstarrPreferences {
        try await client.patch(path, body: AllstarrPreferences(heartAction: action))
    }
}
