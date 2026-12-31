import Foundation
import Player
import ServerKit
import SongbirdModels

enum PlaylistAdditionError: Error {
    /// The song to take out isn't among the playlist's newest ones.
    case songNotFound
}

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
        announce(playlistID)
    }

    /// Makes a playlist of these songs, in this order and each once. `known` is for `PlaylistCreation`: one it finds
    /// instead of making gets the songs it lacks.
    static func create(
        named name: String, songIDs: [String], accountID: UUID?, known: Set<String>?, library: any MusicLibraryClient
    ) async throws -> PlaylistSummary {
        var seen: Set<String> = []
        let ids = songIDs.filter { seen.insert($0).inserted }
        let result = try await PlaylistCreation.shared.create(
            named: name, accountID: accountID, known: known,
            list: { try await library.playlistsForAdding() },
            make: { try await library.createPlaylist(named: name, itemIds: ids) })
        if result.wasFound {
            let (_, missing) = try await check(ids, in: result.playlist.id, library: library)
            if !missing.isEmpty { try await write(missing, to: result.playlist.id, library: library) }
        }
        PlaylistListChanges.shared.changed()
        return result.playlist
    }

    /// Tells the lists of playlists and the playlist's download that its songs changed.
    static func announce(_ playlistID: String) {
        PlaylistChanges.record(playlistID)
        PlaylistListChanges.shared.changed()
        DownloadManager.shared.playlistChanged(playlistID)
    }

    /// The end of a playlist, where added songs are. A song that isn't in it wasn't added a moment ago.
    private static let tailLength = 200

    /// The last copy of a song among the playlist's newest entries. The server may list a streamed song under another
    /// id than the one it was added by, so it is also known by its name and length.
    static func newestEntry(
        of song: PlayableTrack, in playlistID: String,
        entries:
            @MainActor (_ startIndex: Int, _ limit: Int) async throws -> (entries: [PlaylistDetail.Entry], total: Int)
    ) async throws -> PlaylistDetail.Entry? {
        var page = try await entries(0, tailLength)
        if page.total > tailLength { page = try await entries(page.total - tailLength, tailLength) }
        let wanted = PlaylistSongSet([song])
        return page.entries.last { $0.song.id == song.id } ?? page.entries.last { wanted.holds($0.song.track) }
    }

    /// Takes a song added a moment ago out again, and leaves older copies of it where they are.
    static func takeOut(_ song: PlayableTrack, of playlistID: String, library: any MusicLibraryClient) async throws {
        guard let entry = try await newestEntry(of: song, in: playlistID, library: library) else {
            throw PlaylistAdditionError.songNotFound
        }
        try await library.remove(entryIds: [entry.id], fromPlaylist: playlistID)
    }

    static func newestEntry(
        of song: PlayableTrack, in playlistID: String, library: any MusicLibraryClient
    ) async throws -> PlaylistDetail.Entry? {
        try await newestEntry(of: song, in: playlistID) {
            try await library.playlistEntries(id: playlistID, startIndex: $0, limit: $1)
        }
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
