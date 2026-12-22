import Foundation
import Player
import ServerKit
import SongbirdModels

/// Adds songs to a playlist without repeating ones it already has; the sheet and Siri share it.
@MainActor
enum PlaylistAdditions {
    /// The requested songs the playlist already has, and the rest in request order.
    static func check(
        _ songIDs: [String], in playlistID: String, library: any MusicLibraryClient
    ) async throws -> (existing: Set<String>, missing: [String]) {
        let membership = try await library.playlistMembership(of: songIDs, inPlaylist: playlistID)
        var seen = membership
        return (membership, songIDs.filter { seen.insert($0).inserted })
    }

    /// Appends the missing songs and marks the playlist changed, so its screen reloads when shown.
    static func write(_ missing: [String], to playlistID: String, library: any MusicLibraryClient) async throws {
        try await library.add(missing, toPlaylist: playlistID)
        PlaylistChanges.record(playlistID)
        PlaylistListChanges.shared.changed()
        DownloadManager.shared.playlistChanged(playlistID)
    }
}

/// Creates a playlist once. A connection that drops after the server made it leaves no answer, and trying again made
/// a second one of the same name: a create that got no answer is looked for before it is called failed, and before
/// the same name is made again.
@MainActor
final class PlaylistCreation {
    static let shared = PlaylistCreation()

    private struct Attempt: Hashable {
        let accountID: UUID?
        let name: String
    }

    /// Creates that got no answer, each with the playlists there were before it.
    private var unanswered: [Attempt: Set<String>] = [:]

    /// `known` is the ids of every playlist `list` gave before, nil when that isn't known: then nothing can be told
    /// apart and a create without an answer simply fails. `wasFound` is true for a playlist an earlier or lost
    /// create had made, which may lack songs.
    func create(
        named name: String, accountID: UUID?, known: Set<String>?,
        list: @MainActor () async throws -> [PlaylistSummary],
        make: @MainActor () async throws -> PlaylistSummary
    ) async throws -> (playlist: PlaylistSummary, wasFound: Bool) {
        let attempt = Attempt(accountID: accountID, name: name)
        if let before = unanswered[attempt] {
            let made = Self.made(name, in: try await list(), known: before)
            unanswered[attempt] = nil
            if let made { return (made, true) }
        }
        do {
            return (try await make(), false)
        } catch {
            guard let known, KeptLibraryWrites.isUnreachable(error) else { throw error }
            unanswered[attempt] = known
            guard let now = try? await list() else { throw error }
            guard let made = Self.made(name, in: now, known: known) else { throw error }
            unanswered[attempt] = nil
            return (made, true)
        }
    }

    /// The playlist of that name that wasn't there before.
    static func made(_ name: String, in playlists: [PlaylistSummary], known: Set<String>) -> PlaylistSummary? {
        playlists.first { !known.contains($0.id) && $0.name == name }
    }
}
