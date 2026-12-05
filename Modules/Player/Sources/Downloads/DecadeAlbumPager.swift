import SongbirdModels
import Foundation
import ServerKit

/// Loaded decade albums and the raw server offset of their next page.
public struct DecadeAlbumPage: Sendable {
    /// Albums in server order, with repeated IDs removed.
    public let albums: [AlbumSummary]
    /// The server's matching album count.
    public let total: Int
    /// The offset following the last fetched page.
    public let nextStartIndex: Int
}

/// Loads decade pages only when the viewport approaches the loaded albums' end.
public actor DecadeAlbumPager {
    private let requests: LibraryBrowseRequests
    private let decade: Decade
    private let sort: DecadeAlbumSort
    private var albums: [AlbumSummary] = []
    private var total = 0
    private var nextStartIndex = 0
    private var seen: Set<String> = []
    private var hasMore = true
    private var isLoading = false

    /// Creates a pager for one decade and server sort order.
    public init(requests: LibraryBrowseRequests, decade: Decade, sort: DecadeAlbumSort) {
        self.requests = requests
        self.decade = decade
        self.sort = sort
    }

    /// Fetches the first page without automatically following subsequent pages.
    public func load() async throws -> DecadeAlbumPage {
        if nextStartIndex == 0 { try await fetchPage() }
        return snapshot
    }

    /// Fetches one more page when a visible album is within twenty of the loaded end.
    public func loadMore(near id: String) async throws -> DecadeAlbumPage? {
        guard !isLoading, hasMore, albums.suffix(20).contains(where: { $0.id == id }) else { return nil }
        try await fetchPage()
        return snapshot
    }

    private var snapshot: DecadeAlbumPage {
        DecadeAlbumPage(albums: albums, total: total, nextStartIndex: nextStartIndex)
    }

    private func fetchPage() async throws {
        guard !isLoading, hasMore else { return }
        isLoading = true
        defer { isLoading = false }
        let page = try await requests.albums(in: decade, sort: sort, startIndex: nextStartIndex, limit: 200)
        try Task.checkCancellation()
        albums.append(contentsOf: page.albums.filter { seen.insert($0.id).inserted })
        total = page.total
        nextStartIndex += page.albums.count
        hasMore = !page.albums.isEmpty && nextStartIndex < total
    }
}
