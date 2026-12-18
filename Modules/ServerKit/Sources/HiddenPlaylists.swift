import Foundation
import Observation
import SongbirdModels

/// The playlists each account hid from Library by hand, kept on this device like pinned playlists and
/// never sent to the server. Every playlist list leaves them out through the account's connection.
@MainActor
@Observable
public final class HiddenPlaylists {
    private let defaults: UserDefaults
    /// Each account's hidden playlists, most recently hidden first, read from the device as they're asked for.
    @ObservationIgnored private var loaded: [UUID: [PlaylistSummary]] = [:]
    @ObservationIgnored var didChange: (@MainActor @Sendable (UUID) -> Void)?
    /// Moves on with every change, so whatever read an account's list hears about it.
    private var revision = 0

    /// Creates a store using the supplied device storage.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The account's hidden playlists, most recently hidden first.
    public func playlists(for accountID: UUID?) -> [PlaylistSummary] {
        _ = revision
        guard let accountID else { return [] }
        return stored(accountID)
    }

    public func ids(for accountID: UUID?) -> Set<String> {
        Set(playlists(for: accountID).map(\.id))
    }

    public func isHidden(_ playlistID: String, for accountID: UUID?) -> Bool {
        playlists(for: accountID).contains { $0.id == playlistID }
    }

    /// Hides a playlist from the account's playlist lists; Search still finds it.
    public func hide(_ playlist: PlaylistSummary, for accountID: UUID) {
        var playlists = stored(accountID)
        playlists.removeAll { $0.id == playlist.id }
        playlists.insert(playlist, at: 0)
        save(playlists, for: accountID)
    }

    /// Brings a hidden playlist back to the account's lists.
    public func unhide(_ playlistID: String, for accountID: UUID) {
        var playlists = stored(accountID)
        guard playlists.contains(where: { $0.id == playlistID }) else { return }
        playlists.removeAll { $0.id == playlistID }
        save(playlists, for: accountID)
    }

    private func key(_ accountID: UUID) -> String { "playlists.hidden.\(accountID.uuidString)" }

    private func stored(_ accountID: UUID) -> [PlaylistSummary] {
        if let playlists = loaded[accountID] { return playlists }
        let playlists =
            defaults.data(forKey: key(accountID))
            .flatMap { try? JSONDecoder().decode([StoredPlaylist].self, from: $0) }?
            .map(\.summary) ?? []
        loaded[accountID] = playlists
        return playlists
    }

    private func save(_ playlists: [PlaylistSummary], for accountID: UUID) {
        didChange?(accountID)
        loaded[accountID] = playlists
        revision += 1
        if playlists.isEmpty {
            defaults.removeObject(forKey: key(accountID))
        } else if let data = try? JSONEncoder().encode(playlists.map(StoredPlaylist.init)) {
            defaults.set(data, forKey: key(accountID))
        }
    }
}

/// What Settings shows for a hidden playlist, saved when it was hidden.
private struct StoredPlaylist: Codable {
    let id: String
    let name: String
    let songCount: Int
    let duration: TimeInterval
    let artworkURL: URL?
    let dateCreated: Date?

    init(_ playlist: PlaylistSummary) {
        id = playlist.id
        name = playlist.name
        songCount = playlist.songCount
        duration = playlist.duration
        artworkURL = playlist.artworkURL
        dateCreated = playlist.dateCreated
    }

    var summary: PlaylistSummary {
        PlaylistSummary(
            id: id, name: name, songCount: songCount, duration: duration, artworkURL: artworkURL,
            dateCreated: dateCreated)
    }
}
