import Foundation
import Persistence
import ServerKit

/// Serializes playlist preferences and opens the database away from the main actor.
actor PlaylistSortStore {
    static let shared = PlaylistSortStore()
    private var database: AppDatabase?

    func preference(accountID: UUID?, playlistID: String) throws -> PlaylistSortPreference {
        guard let accountID else { return PlaylistSortPreference() }
        return try openDatabase().setting(
            PlaylistSortPreference.self,
            forKey: PlaylistSortPreference.settingKey(accountID: accountID, playlistID: playlistID)
        ) ?? PlaylistSortPreference()
    }

    func save(_ preference: PlaylistSortPreference, accountID: UUID, playlistID: String) throws {
        try openDatabase().setSetting(
            preference, forKey: PlaylistSortPreference.settingKey(accountID: accountID, playlistID: playlistID)
        )
    }

    private func openDatabase() throws -> AppDatabase {
        if let database { return database }
        let opened = try AppDatabase.makeShared()
        database = opened
        return opened
    }
}

extension PlaylistSortOption {
    var title: String {
        switch self {
        case .playlistOrder: String(localized: "Playlist order")
        case .title: String(localized: "Title")
        case .artist: String(localized: "Artist")
        case .album: String(localized: "Album")
        case .dateAdded: String(localized: "Date added")
        case .duration: String(localized: "Duration")
        }
    }
}

extension PlaylistSortPreference {
    var subtitle: String? {
        guard !isDefault else { return nil }
        switch option {
        case .playlistOrder:
            return String(localized: "Playlist order, reversed")
        case .dateAdded:
            return isReversed
                ? String(localized: "Sorted by Date added, newest first")
                : String(localized: "Sorted by Date added, oldest first")
        case .duration:
            return isReversed
                ? String(localized: "Sorted by Duration, longest first")
                : String(localized: "Sorted by Duration, shortest first")
        case .title, .artist, .album:
            return isReversed
                ? String(localized: "Sorted by \(option.title), Z–A")
                : String(localized: "Sorted by \(option.title), A–Z")
        }
    }
}
