import Foundation
import JellyfinAPI
import SongbirdModels

/// A playlist page with library addition dates and a cursor based on raw server records.
public struct PlaylistEntryPage: Sendable {
    /// Entries identified by playlist occurrence, including repeated songs.
    public let entries: [PlaylistDetail.Entry]
    /// Each occurrence's song creation date in the library.
    public let dateAddedByEntryID: [String: Date]
    /// The next server offset, independent of any overlap removed while merging.
    public let nextStartIndex: Int
    /// The server's total, or a continuation estimate when it omits the total.
    public let total: Int

    /// Creates a page with occurrence identities and a cursor in the server's entry order.
    public init(entries: [PlaylistDetail.Entry], dateAddedByEntryID: [String: Date], nextStartIndex: Int, total: Int) {
        self.entries = entries
        self.dateAddedByEntryID = dateAddedByEntryID
        self.nextStartIndex = nextStartIndex
        self.total = total
    }
}

/// Playlist metadata and its first page, loaded together for a stable header.
public struct PlaylistPresentation: Sendable {
    /// Metadata and entries in playlist order.
    public let detail: PlaylistDetail
    /// The first page's dates, raw cursor and total.
    public let page: PlaylistEntryPage
    /// The last media addition date, falling back to playlist creation.
    public let updatedDate: Date?

    /// Creates playlist metadata together with its first entry page.
    public init(detail: PlaylistDetail, page: PlaylistEntryPage, updatedDate: Date?) {
        self.detail = detail
        self.page = page
        self.updatedDate = updatedDate
    }
}

extension JellyfinLibrary {
    /// Loads metadata and the first page without a separate request for the updated date.
    public func playlistPresentation(id: String, limit: Int = 200) async throws -> PlaylistPresentation {
        async let itemResponse = client.getItem(.init(path: .init(itemId: id), query: .init(userId: connection.userId)))
        async let firstPage = playlistEntryPage(id: id, startIndex: 0, limit: limit)
        async let rights = playlistEditRights(id)
        let item = try await itemResponse.ok.body.json
        let page = try await firstPage
        var summary = try collectionPlaylistSummary(from: item)
        summary.songCount = max(summary.songCount, page.total)
        let canEdit = Self.canEditPlaylist(item, rights: await rights)
        return PlaylistPresentation(
            detail: PlaylistDetail(
                summary: summary, entries: page.entries, canEdit: canEdit, canDelete: item.canDelete ?? canEdit),
            page: page,
            updatedDate: item.dateLastMediaAdded?.known ?? item.dateCreated?.known
        )
    }

    /// Loads occurrence identities and each row's date together for display sorting: the day the song joined the
    /// playlist where the server says it, else the file's DateCreated.
    /// The playlist endpoint preserves repeated songs; general item queries cannot guarantee this.
    public func playlistEntryPage(id: String, startIndex: Int, limit: Int) async throws -> PlaylistEntryPage {
        let (start, count) = try collectionPage(startIndex: startIndex, limit: limit)
        var query = Operations.GetPlaylistItems.Input.Query()
        query.userId = connection.userId
        query.startIndex = start
        query.limit = count
        query.fields = [.mediaSources, .dateCreated, .genres]
        query.enableUserData = true
        let response = try await client.getPlaylistItems(.init(path: .init(playlistId: id), query: query))
        let page = try response.ok.body.json
        let items = page.items ?? []
        var entries: [PlaylistDetail.Entry] = []
        var dates: [String: Date] = [:]
        var copies = PlaylistCopies.Counter()
        for item in items {
            guard let serverID = item.playlistItemId, !serverID.isEmpty else { throw PlaylistPageError.missingEntryID }
            let given = PlaylistDetail.Entry(id: serverID, song: try collectionTrack(from: item))
            let entry = copies.numbered(given) ?? given
            let entryID = entry.id
            entries.append(entry)
            // When the song joined this playlist, where allstarr knows (a synced Spotify or ListenBrainz
            // playlist); otherwise the file's library date, as before.
            dates[entryID] = item.allstarrPlaylistAddedAt ?? item.dateCreated?.known
        }
        let next = startIndex + items.count
        let total =
            items.isEmpty
            ? next : max(next, page.totalRecordCount.map(Int.init) ?? (next + (items.count == limit ? 1 : 0)))
        return PlaylistEntryPage(entries: entries, dateAddedByEntryID: dates, nextStartIndex: next, total: total)
    }

    /// Loads the pages from `startIndex` while the cursor is below both `end` and the playlist's total,
    /// `concurrency` at a time, in playlist order. The result matches loading them one after another:
    /// after a page that ends early, the next request starts from that page's own cursor.
    public func playlistEntryPages(
        id: String, from startIndex: Int, through end: Int, total: Int, limit: Int = 200, concurrency: Int = 3
    ) async throws -> [PlaylistEntryPage] {
        var pages: [PlaylistEntryPage] = []
        var offset = startIndex
        var count = total
        while offset < min(end, count) {
            let starts = Array(stride(from: offset, to: min(end, count), by: limit).prefix(max(1, concurrency)))
            let batch = try await withThrowingTaskGroup(of: (Int, PlaylistEntryPage).self) { group in
                for (position, start) in starts.enumerated() {
                    group.addTask { (position, try await playlistEntryPage(id: id, startIndex: start, limit: limit)) }
                }
                var loaded = [PlaylistEntryPage?](repeating: nil, count: starts.count)
                for try await (position, page) in group { loaded[position] = page }
                return loaded.compactMap { $0 }
            }
            for (position, page) in batch.enumerated() {
                // A page past a short one, or past a total that shrank, is one the sequence never asks for.
                guard starts[position] == offset, offset < min(end, count) else { break }
                pages.append(page)
                offset = page.nextStartIndex
                count = page.total
                if page.entries.isEmpty { return pages }
            }
        }
        return pages
    }
}

private enum PlaylistPageError: Error {
    case missingEntryID
}
