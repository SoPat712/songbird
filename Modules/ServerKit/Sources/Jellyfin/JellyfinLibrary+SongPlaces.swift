import Foundation
import JellyfinAPI

/// What has been seen of each title list, so that the next letter needs fewer looks, or none. Shared, since every screen
/// makes its own library. A list whose length has changed starts afresh, and so does one seen a while ago.
actor SongTitlePositionCache {
    static let shared = SongTitlePositionCache()

    struct Key: Hashable, Sendable {
        let server: URL
        let userId: String
        let library: String?
    }

    private struct Entry {
        var positions: SongTitlePositions
        let began: ContinuousClock.Instant
    }

    private static let lifetime: Duration = .seconds(300)
    private static let capacity = 8
    private var entries: [Key: Entry] = [:]

    func known(_ key: Key) -> SongTitlePositions? {
        guard let entry = entries[key], entry.began.duration(to: .now) < Self.lifetime else { return nil }
        return entry.positions
    }

    @discardableResult
    func note(_ titles: [Int: String], total: Int, for key: Key) -> SongTitlePositions {
        if var positions = known(key), positions.total == total {
            positions.note(titles)
            entries[key]?.positions = positions
            return positions
        }
        let positions = SongTitlePositions(total: total, titles: titles)
        if entries.count >= Self.capacity, entries[key] == nil,
            let oldest = entries.min(by: { $0.value.began < $1.value.began })?.key
        {
            entries[oldest] = nil
        }
        entries[key] = Entry(positions: positions, began: .now)
        return positions
    }
}

extension JellyfinLibrary {
    /// Where the title list's first song that doesn't sort before `boundary` stands in each chosen music library, or in
    /// the one list of them all, with that list's length.
    func songPlaces(of boundary: String) async throws -> [(place: Int, total: Int)] {
        switch musicLibraryScope(parentId: nil, isPlaylists: false) {
        case .all: [try await songPlace(of: boundary, library: nil)]
        case .one(let id): [try await songPlace(of: boundary, library: id)]
        case .several(let ids): try await eachMusicLibrary(ids) { try await songPlace(of: boundary, library: $0) }
        }
    }

    /// Remembers the ends of a page of the title list, which the next letter's search then needn't ask for.
    func noteTitlePage(_ page: Components.Schemas.BaseItemDtoQueryResult, startIndex: Int) async {
        let library: String?
        switch musicLibraryScope(parentId: nil, isPlaylists: false) {
        case .all: library = nil
        case .one(let id): library = id
        case .several: return
        }
        guard let items = page.items, let first = items.first, let last = items.last,
            let total = page.totalRecordCount.map(Int.init), total >= startIndex + items.count
        else { return }
        // One after the other: on a page of one song they are the same place.
        var ends = [startIndex: first.name ?? ""]
        ends[startIndex + items.count - 1] = last.name ?? ""
        await SongTitlePositionCache.shared.note(ends, total: total, for: titlePositionKey(library: library))
    }

    private func titlePositionKey(library: String?) -> SongTitlePositionCache.Key {
        SongTitlePositionCache.Key(server: connection.baseURL, userId: connection.userId, library: library)
    }

    private func songPlace(of boundary: String, library: String?) async throws -> (place: Int, total: Int) {
        let cache = SongTitlePositionCache.shared
        let key = titlePositionKey(library: library)
        var positions: SongTitlePositions
        if let known = await cache.known(key) {
            positions = known
        } else {
            let first = try await titles(0..<1, library: library)
            positions = await cache.note(first.titles, total: first.total, for: key)
        }
        // Each round leaves a ninth of the stretch, so even a million songs take six.
        for _ in 0..<12 {
            try Task.checkCancellation()
            let step = positions.nextStep(to: boundary)
            let ranges: [Range<Int>]
            switch step {
            case .found(let place): return (place, positions.total)
            case .look(let places): ranges = places.map { $0..<($0 + 1) }
            case .read(let range): ranges = [range]
            }
            let pages = try await withThrowingTaskGroup(of: (titles: [Int: String], total: Int).self) { group in
                for range in ranges { group.addTask { try await titles(range, library: library) } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            let total = pages[0].total
            // A list that changed in between is searched again from what these requests saw.
            let found = pages.filter { $0.total == total }.reduce(into: [:]) { $0.merge($1.titles) { $1 } }
            guard !found.isEmpty || total != positions.total else { throw SongOffsetError.unavailable }
            positions = await cache.note(found, total: total, for: key)
        }
        throw SongOffsetError.unavailable
    }

    /// The titles at some places of the title list, with nothing else of the songs, and the list's length.
    private func titles(
        _ range: Range<Int>, library: String?
    ) async throws -> (titles: [Int: String], total: Int) {
        var query = songsQuery(sort: .title)
        query.parentId = library
        query.startIndex = Int32(clamping: range.lowerBound)
        query.limit = Int32(clamping: range.count)
        query.fields = nil
        query.enableUserData = false
        query.enableImages = false
        query.enableImageTypes = nil
        let response = try await client.getItems(.init(query: query))
        if case .undocumented(let status, _) = response, [400, 404, 422, 501].contains(status) {
            throw SongOffsetError.unavailable
        }
        let page = try response.ok.body.json
        guard let total = page.totalRecordCount, total >= 0 else { throw SongOffsetError.unavailable }
        let names = (page.items ?? []).enumerated().map { (range.lowerBound + $0.offset, $0.element.name ?? "") }
        return (Dictionary(uniqueKeysWithValues: names), Int(total))
    }
}
