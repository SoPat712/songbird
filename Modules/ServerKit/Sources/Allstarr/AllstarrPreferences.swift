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

/// The listener's allstarr preferences: `GET/PATCH /allstarr/v1/me/preferences`.
public struct AllstarrPreferences: Codable, Hashable, Sendable {
    public var heartAction: AllstarrHeartAction?

    public init(heartAction: AllstarrHeartAction? = nil) {
        self.heartAction = heartAction
    }
}

/// Reads and changes the listener's allstarr preferences. Nil unless the server offers them.
public struct AllstarrPreferencesClient: Sendable {
    private let client: AllstarrJSONClient
    /// The heart action is kept beside the listener's library choice; a change that names only the heart action
    /// leaves the libraries as they are.
    private let path = "allstarr/v1/me/preferences"

    public init?(connection: JellyfinConnection, capabilities: AllstarrCapabilities?, session: URLSession = .api) {
        guard let capabilities, capabilities.supports(.v2Preferences) else { return nil }
        client = AllstarrJSONClient(connection: connection, session: session)
    }

    public func load() async throws -> AllstarrPreferences {
        try await client.get(path)
    }

    /// Saves only the heart action and returns the preferences as the server now holds them.
    public func setHeartAction(_ action: AllstarrHeartAction) async throws -> AllstarrPreferences {
        try await client.patch(path, body: AllstarrPreferences(heartAction: action))
    }
}
