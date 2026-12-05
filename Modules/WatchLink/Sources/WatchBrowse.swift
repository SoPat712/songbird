import Foundation

/// A library list or collection page the Watch asks for, from `offset`.
public enum WatchBrowseRequest: Codable, Hashable, Sendable {
    case playlists(offset: Int)
    case albums(offset: Int)
    case artists(offset: Int)
    /// An album's songs.
    case album(id: String, offset: Int)
    /// A playlist's songs.
    case playlist(id: String, offset: Int)
    /// An artist's albums.
    case artist(id: String, offset: Int)

    public var offset: Int {
        switch self {
        case .playlists(let offset), .albums(let offset), .artists(let offset): offset
        case .album(_, let offset), .playlist(_, let offset), .artist(_, let offset): offset
        }
    }

    /// The same list from another row.
    public func from(_ offset: Int) -> WatchBrowseRequest {
        switch self {
        case .playlists: .playlists(offset: offset)
        case .albums: .albums(offset: offset)
        case .artists: .artists(offset: offset)
        case .album(let id, _): .album(id: id, offset: offset)
        case .playlist(let id, _): .playlist(id: id, offset: offset)
        case .artist(let id, _): .artist(id: id, offset: offset)
        }
    }
}

/// An album, playlist or artist row.
public struct WatchBrowseItem: Codable, Hashable, Sendable, Identifiable {
    public var collection: WatchCollection
    /// The artist under an album, or a playlist's song count.
    public var subtitle: String?
    public var artwork: String?

    public var id: String { "\(collection.kind.rawValue):\(collection.id)" }

    public init(collection: WatchCollection, subtitle: String? = nil, artwork: String? = nil) {
        self.collection = collection
        self.subtitle = subtitle
        self.artwork = artwork
    }
}

/// One reply's rows: collections for the library lists and artist pages, songs for albums and playlists.
public struct WatchBrowsePage: Codable, Hashable, Sendable {
    public var items: [WatchBrowseItem]
    public var songs: [WatchSong]
    /// Where these rows start in the whole list.
    public var offset: Int
    /// Rows in the whole list.
    public var total: Int

    public init(items: [WatchBrowseItem] = [], songs: [WatchSong] = [], offset: Int, total: Int) {
        self.items = items
        self.songs = songs
        self.offset = offset
        self.total = total
    }

    public var rowCount: Int { items.count + songs.count }

    /// Where the next reply starts, or nil after the last row.
    public var nextOffset: Int? {
        let end = offset + rowCount
        return rowCount > 0 && end < total ? end : nil
    }
}

public enum WatchPaging {
    /// The rows of a whole list one reply carries; an offset past the end gives none.
    public static func rows<Row>(of all: [Row], offset: Int, limit: Int = WatchLink.pageSize) -> ArraySlice<Row> {
        let start = min(max(0, offset), all.count)
        return all[start..<min(all.count, start + max(0, limit))]
    }

    /// A page of a whole list of collections or songs.
    public static func page(
        items: [WatchBrowseItem] = [], songs: [WatchSong] = [], offset: Int, limit: Int = WatchLink.pageSize
    ) -> WatchBrowsePage {
        let start = max(0, offset)
        return WatchBrowsePage(
            items: Array(rows(of: items, offset: start, limit: limit)),
            songs: Array(rows(of: songs, offset: start, limit: limit)),
            offset: start, total: max(items.count, songs.count)
        )
    }

    /// Drops rows from the end until the encoded page fits the message budget; the next request picks them up.
    /// Always keeps at least one row, so paging can't stall.
    public static func fitting(_ page: WatchBrowsePage, budget: Int = WatchLink.messageBudget) -> WatchBrowsePage {
        var page = page
        while page.rowCount > 1, let size = try? WatchWire.encode(WatchReply.page(page)).count, size > budget {
            // Cutting in proportion to the overshoot keeps this to a few encodes even for long titles.
            let keep = max(1, page.rowCount * budget / max(size, 1) - 1)
            if page.songs.isEmpty {
                page.items = Array(page.items.prefix(min(keep, page.items.count - 1)))
            } else {
                page.songs = Array(page.songs.prefix(min(keep, page.songs.count - 1)))
            }
        }
        return page
    }
}
