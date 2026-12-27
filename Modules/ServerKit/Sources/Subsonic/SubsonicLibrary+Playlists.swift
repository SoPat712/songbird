import Foundation
import SongbirdModels
import SubsonicAPI

extension SubsonicLibrary {
    /// Lists visible playlists with folder and device-hidden filters applied.
    public func playlists(
        progress: (@Sendable ([PlaylistSummary]) async -> Void)? = nil
    ) async throws -> [PlaylistSummary] {
        let result = try await libraryPlaylists(progress: nil).shown.map(\.summary)
        if let progress { await progress(result) }
        return result
    }

    /// Lists ownership information and playlists containing songs from the selected folders.
    public func libraryPlaylists(
        progress: (@Sendable (LibraryPlaylists) async -> Void)? = nil
    ) async throws -> LibraryPlaylists {
        try await prepare()
        let values = try await playlistRecords()
        let all = values.map(playlistSummary)
        var filtered: [LibraryPlaylist] = []
        let allowed: Set<String>?
        if connection.musicFolderIds.isEmpty { allowed = nil } else { allowed = Set(try await allSongs().map(\.id)) }
        for value in values {
            if let allowed {
                let entries = try await client.getPlaylist(id: value.id).entry ?? []
                guard
                    entries.contains(where: { allowed.contains($0.id) })
                        || (entries.isEmpty && isOwn(value.owner))
                else { continue }
            }
            filtered.append(
                LibraryPlaylist(
                    summary: playlistSummary(value), kind: isOwn(value.owner) ? .yours : .shared))
        }
        let result = LibraryPlaylists(all: all, filtered: filtered, hiddenIds: connection.hiddenPlaylistIds)
        if let progress { await progress(result) }
        return result
    }

    /// Lists editable, nonhidden playlists when adding songs, independently of the folder filter.
    public func playlistsForAdding() async throws -> [PlaylistSummary] {
        try await prepare()
        return try await playlistRecords().filter {
            isEditable(owner: $0.owner, readonly: $0.readonly) && !connection.hiddenPlaylistIds.contains($0.id)
        }.map(playlistSummary)
    }

    /// Lists all accessible playlists without folder or device filtering.
    public func allPlaylists() async throws -> [PlaylistSummary] {
        try await prepare()
        return try await playlistRecords().map(playlistSummary)
    }

    /// Loads distinct occurrence identities, preserving them across this connection's playlist edits.
    public func playlist(id: String, entryLimit: Int? = nil) async throws -> PlaylistDetail {
        if let entryLimit, entryLimit < 0 { throw SubsonicLibraryError.invalidPage }
        try await prepare()
        return try await connection.playlistEdits.perform { [self] in
            let value = try await client.getPlaylist(id: id)
            return playlistDetail(value, entryLimit: entryLimit)
        }
    }

    /// Loads playlist metadata and its first page from one server snapshot.
    public func playlistPresentation(id: String, limit: Int = 200) async throws -> PlaylistPresentation {
        try validatePage(startIndex: 0, limit: limit)
        try await prepare()
        return try await connection.playlistEdits.perform { [self] in
            let value = try await client.getPlaylist(id: id)
            return PlaylistPresentation(
                detail: playlistDetail(value, entryLimit: limit),
                page: try entryPage(value, startIndex: 0, limit: limit),
                updatedDate: value.changed?.known ?? value.created?.known
            )
        }
    }

    /// Loads a page of occurrences in playlist order.
    public func playlistEntries(
        id: String, startIndex: Int, limit: Int
    ) async throws -> (entries: [PlaylistDetail.Entry], total: Int) {
        let page = try await playlistEntryPage(id: id, startIndex: startIndex, limit: limit)
        return (page.entries, page.total)
    }

    /// Loads a page and library addition dates without treating song IDs as occurrence IDs.
    public func playlistEntryPage(id: String, startIndex: Int, limit: Int) async throws -> PlaylistEntryPage {
        try validatePage(startIndex: startIndex, limit: limit)
        try await prepare()
        return try await connection.playlistEdits.perform { [self] in
            let value = try await client.getPlaylist(id: id)
            return try entryPage(value, startIndex: startIndex, limit: limit)
        }
    }

    /// Splits one full Subsonic playlist response into ordered continuation pages.
    public func playlistEntryPages(
        id: String, from startIndex: Int, through end: Int, total: Int, limit: Int = 200, concurrency: Int = 3
    ) async throws -> [PlaylistEntryPage] {
        try validatePage(startIndex: startIndex, limit: limit)
        guard end >= 0, total >= 0 else { throw SubsonicLibraryError.invalidPage }
        guard startIndex < min(end, total) else { return [] }
        try await prepare()
        return try await connection.playlistEdits.perform { [self] in
            let value = try await client.getPlaylist(id: id)
            var pages: [PlaylistEntryPage] = []
            var cursor = startIndex
            while cursor < min(end, value.entry?.count ?? 0) {
                let page = try entryPage(value, startIndex: cursor, limit: limit)
                pages.append(page)
                cursor = page.nextStartIndex
            }
            return pages
        }
    }

    /// Returns the selected song IDs already present in a playlist.
    public func playlistMembership(of songIDs: [String], inPlaylist id: String) async throws -> Set<String> {
        guard !songIDs.isEmpty else { return [] }
        try await prepare()
        let present = Set(try await client.getPlaylist(id: id).entry?.map(\.id) ?? [])
        return Set(songIDs).intersection(present)
    }

    /// Lists visible playlists containing songs from an album, counting repeated occurrences.
    public func playlists(featuringAlbum albumId: String) async throws -> [PlaylistAppearance] {
        try await prepare()
        let albumSongs = Set(try await client.getAlbum(id: albumId).song?.map(\.id) ?? [])
        guard !albumSongs.isEmpty else { return [] }
        var result: [PlaylistAppearance] = []
        for summary in try await playlists() {
            let songs = try await client.getPlaylist(id: summary.id).entry ?? []
            let count = songs.filter { albumSongs.contains($0.id) || $0.albumId == albumId }.count
            if count > 0 { result.append(PlaylistAppearance(playlist: summary, songCount: count)) }
        }
        return result
    }

    /// Returns the playlist's changed date, falling back to its creation date.
    public func playlistUpdatedDate(id: String) async throws -> Date? {
        try await prepare()
        let value = try await client.getPlaylist(id: id)
        return value.changed?.known ?? value.created?.known
    }

    /// Appends song IDs in order after verifying ownership. A server that takes no form gets a long list in several
    /// requests; when one of them fails, the songs of those before it are in the playlist.
    public func add(_ itemIds: [String], toPlaylist playlistId: String) async throws {
        guard !itemIds.isEmpty else { return }
        try await prepare()
        try await connection.playlistEdits.perform { [self] in
            let value = try await client.getPlaylist(id: playlistId)
            try requireEditable(value)
            var occurrences = state.entryIDs(for: value)
            var songs = (value.entry ?? []).map(\.id)
            for batch in batches(of: itemIds, parameter: "songIdToAdd") {
                try await writingClient.updatePlaylist(id: playlistId, songIdsToAdd: batch, postsForm: postsForm)
                let generation = UUID().uuidString
                songs += batch
                occurrences += batch.indices.map { "\(generation):\($0)" }
                state.rememberPlaylist(id: playlistId, songs: songs, entryIDs: occurrences)
            }
        }
    }

    /// Removes only the specified positions from a matching playlist snapshot.
    public func remove(entryIds: [String], fromPlaylist playlistId: String) async throws {
        guard !entryIds.isEmpty else { return }
        try await prepare()
        try await connection.playlistEdits.perform { [self] in
            let value = try await client.getPlaylist(id: playlistId)
            try requireEditable(value)
            try requireReadable(value)
            var occurrences = state.entryIDs(for: value)
            var songs = (value.entry ?? []).map(\.id)
            // From the end, so that a batch leaves the positions of those after it as they were.
            let positions = try Set(entryIds.map { try position(of: $0, in: occurrences) }).sorted(by: >)
            for batch in batches(of: positions.map(String.init), parameter: "songIndexToRemove") {
                let removed = batch.compactMap { Int($0) }
                try await writingClient.updatePlaylist(
                    id: playlistId, songIndexesToRemove: removed, postsForm: postsForm)
                for position in removed {
                    songs.remove(at: position)
                    occurrences.remove(at: position)
                }
                state.rememberPlaylist(id: playlistId, songs: songs, entryIDs: occurrences)
            }
        }
    }

    /// Moves one occurrence by replacing the ordered song list atomically on the server.
    public func move(entryId: String, inPlaylist playlistId: String, to index: Int) async throws {
        guard index >= 0 else { throw SubsonicLibraryError.invalidPlaylistPosition }
        try await prepare()
        try await connection.playlistEdits.perform { [self] in
            let value = try await client.getPlaylist(id: playlistId)
            try requireEditable(value)
            try requireReadable(value)
            var occurrences = state.entryIDs(for: value)
            let from = try position(of: entryId, in: occurrences)
            var songs = (value.entry ?? []).map(\.id)
            guard songs.indices.contains(index) else { throw SubsonicLibraryError.invalidPlaylistPosition }
            guard from != index else { return }
            let song = songs.remove(at: from)
            songs.insert(song, at: index)
            let occurrence = occurrences.remove(at: from)
            occurrences.insert(occurrence, at: index)
            let updated: PlaylistWithSongs?
            do {
                updated = try await writingClient.createPlaylist(
                    playlistId: playlistId, songIds: songs, postsForm: postsForm)
            } catch  where refusesLength(error, of: songs) {
                // The order can only be written whole; in parts, a dropped connection would lose songs.
                throw SubsonicLibraryError.playlistTooLongToReorder
            }
            guard (updated?.entry?.map(\.id) ?? songs) == songs else {
                state.forgetPlaylist(id: playlistId)
                throw SubsonicLibraryError.stalePlaylistEntry
            }
            state.rememberPlaylist(id: playlistId, songs: songs, entryIDs: occurrences)
        }
    }

    /// Creates a playlist with the supplied song IDs in order.
    public func createPlaylist(named name: String, itemIds: [String]) async throws -> PlaylistSummary {
        try await prepare()
        return try await connection.playlistEdits.perform { [self] in
            let parts = batches(of: itemIds, parameter: "songId")
            // A server older than API 1.14 doesn't say which playlist it made: the one that wasn't there before.
            let answersWithPlaylist = SubsonicConnection.apiVersion(
                connection.serverCapabilities?.apiVersion ?? "", atLeast: 1, 14)
            let before = answersWithPlaylist ? nil : Set(try await client.getPlaylists().map(\.id))
            let made = try await writingClient.createPlaylist(
                name: name, songIds: parts.first ?? [], postsForm: postsForm)
            let id: String
            if let made {
                guard parts.count > 1 else { return playlistSummary(made) }
                id = made.id
            } else {
                // Without that comparison, an older playlist of the same name could be taken for the new one.
                guard let before,
                    let match = try await client.getPlaylists().first(where: {
                        $0.name == name && isOwn($0.owner) && !before.contains($0.id)
                    })
                else { throw URLError(.cannotParseResponse) }
                id = match.id
            }
            do {
                for batch in parts.dropFirst() {
                    try await writingClient.updatePlaylist(id: id, songIdsToAdd: batch)
                }
            } catch {
                // Reported as failed, so half of it must not stay behind.
                try? await writingClient.deletePlaylist(id: id)
                throw error
            }
            return playlistSummary(try await client.getPlaylist(id: id))
        }
    }

    /// Updates a playlist's name, description or visibility after verifying ownership.
    public func updatePlaylist(
        id: String, name: String? = nil, comment: String? = nil, isPublic: Bool? = nil
    ) async throws {
        try await prepare()
        try await connection.playlistEdits.perform { [self] in
            let value = try await client.getPlaylist(id: id)
            try requireEditable(value)
            try await writingClient.updatePlaylist(id: id, name: name, comment: comment, isPublic: isPublic)
        }
    }

    /// Renames an owned playlist using the same serialized edit and read invalidation as metadata updates.
    public func renamePlaylist(id: String, name: String) async throws {
        try await updatePlaylist(id: id, name: name)
    }

    /// Deletes a playlist owned by the listener.
    public func deletePlaylist(id: String) async throws {
        try await prepare()
        try await connection.playlistEdits.perform { [self] in
            let value = try await client.getPlaylist(id: id)
            try requireEditable(value)
            try await writingClient.deletePlaylist(id: id)
            state.forgetPlaylist(id: id)
        }
    }

    /// Returns no pins because Subsonic does not store ordered playlist pins.
    public func pinnedPlaylistIds() async throws -> [String] { [] }

    /// Reports that server-side playlist pins are unavailable.
    public func setPinnedPlaylistIds(_ ids: [String]) async throws { throw SubsonicLibraryError.unsupportedOperation }
}

extension SubsonicLibrary {
    fileprivate func playlistRecords() async throws -> [SubsonicAPI.Playlist] {
        try await client.getPlaylists().sorted {
            let left = $0.created ?? .distantPast
            let right = $1.created ?? .distantPast
            return left != right ? left > right : $0.id < $1.id
        }
    }

    func playlistSummary(_ value: SubsonicAPI.Playlist) -> PlaylistSummary {
        return PlaylistSummary(
            id: value.id, name: value.name, songCount: value.songCount, duration: TimeInterval(value.duration),
            artworkURL: artworkURL(itemId: value.id, tag: value.coverArt), dateCreated: value.created?.known
        )
    }

    fileprivate func playlistSummary(_ value: PlaylistWithSongs) -> PlaylistSummary {
        return PlaylistSummary(
            id: value.id, name: value.name, songCount: value.entry?.count ?? value.songCount,
            duration: TimeInterval(value.duration),
            artworkURL: artworkURL(itemId: value.id, tag: value.coverArt), dateCreated: value.created?.known
        )
    }

    fileprivate func playlistDetail(_ value: PlaylistWithSongs, entryLimit: Int?) -> PlaylistDetail {
        let ids = state.entryIDs(for: value)
        let entries = (value.entry ?? []).enumerated().prefix(entryLimit ?? .max).map { position, song in
            PlaylistDetail.Entry(id: ids[position], song: libraryTrack(song))
        }
        return PlaylistDetail(
            summary: playlistSummary(value), entries: entries,
            canEdit: isEditable(owner: value.owner, readonly: value.readonly))
    }

    fileprivate func entryPage(_ value: PlaylistWithSongs, startIndex: Int, limit: Int) throws -> PlaylistEntryPage {
        try validatePage(startIndex: startIndex, limit: limit)
        let ids = state.entryIDs(for: value)
        let songs = value.entry ?? []
        let selected = songs.enumerated().dropFirst(startIndex).prefix(limit)
        var dates: [String: Date] = [:]
        let entries = selected.map { position, song in
            let entryID = ids[position]
            dates[entryID] = song.created?.known
            return PlaylistDetail.Entry(id: entryID, song: libraryTrack(song))
        }
        return PlaylistEntryPage(
            entries: entries, dateAddedByEntryID: dates,
            nextStartIndex: min(startIndex, songs.count) + entries.count, total: songs.count
        )
    }

    fileprivate func position(of entryID: String, in ids: [String]) throws -> Int {
        guard let position = ids.firstIndex(of: entryID) else { throw SubsonicLibraryError.stalePlaylistEntry }
        return position
    }

    /// Whether song lists go in a request's body, where their length doesn't matter.
    fileprivate var postsForm: Bool { SubsonicConnection.supports("formPost", in: connection.serverCapabilities) }

    /// Splits values into requests whose addresses stay well under the 8 KB many servers and proxies allow.
    fileprivate func batches(of values: [String], parameter: String) -> [[String]] {
        guard !postsForm, !values.isEmpty else { return values.isEmpty ? [] : [values] }
        var batches: [[String]] = [[]]
        var length = 0
        for value in values {
            let added = Self.queryLength(value, parameter: parameter)
            if length + added > Self.longestQuery, batches.last?.isEmpty == false {
                batches.append([])
                length = 0
            }
            batches[batches.count - 1].append(value)
            length += added
        }
        return batches
    }

    private static let longestQuery = 6_000

    private static func queryLength(_ value: String, parameter: String) -> Int {
        parameter.count + 2 + (value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value).utf8.count
    }

    /// Whether a server or the proxy before it turned a request down for its length. Some answer an ordinary 400.
    fileprivate func refusesLength(_ error: any Error, of songs: [String]) -> Bool {
        guard !postsForm, case .httpError(let status, _, _)? = error as? SwiftSonicError else { return false }
        if [413, 414, 431].contains(status) { return true }
        return status == 400
            && songs.reduce(0) { $0 + Self.queryLength($1, parameter: "songId") } > Self.longestQuery
    }

    /// Positions and orders are only the server's while every entry was read.
    fileprivate func requireReadable(_ value: PlaylistWithSongs) throws {
        guard value.unreadableEntries == 0 else { throw SubsonicLibraryError.unreadablePlaylistEntries }
    }

    fileprivate func requireEditable(_ value: PlaylistWithSongs) throws {
        guard isEditable(owner: value.owner, readonly: value.readonly) else {
            throw SubsonicLibraryError.playlistNotEditable
        }
    }

    /// The listener's own playlist, unless the server marks it read-only: a smart playlist is the listener's but
    /// its songs come from its rules, and allstarr's mixes refuse every change.
    fileprivate func isEditable(owner: String?, readonly: Bool?) -> Bool {
        isOwn(owner) && readonly != true
    }

    /// Servers match usernames in any letter case, and an older one may name no owner at all.
    fileprivate func isOwn(_ owner: String?) -> Bool {
        owner.map { $0.caseInsensitiveCompare(connection.username) == .orderedSame } ?? true
    }
}

actor SubsonicPlaylistEdits {
    private var pending: Task<Void, Never>?

    func perform<Value: Sendable>(_ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let previous = pending
        let task = Task {
            await previous?.value
            return try await operation()
        }
        pending = Task { _ = try? await task.value }
        return try await task.value
    }
}
