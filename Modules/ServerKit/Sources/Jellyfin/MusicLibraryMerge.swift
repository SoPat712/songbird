import Foundation
import JellyfinAPI

/// How a browse list reaches the account's chosen music libraries.
enum MusicLibrarySelection: Equatable, Sendable {
    /// Every music library, or a query with its own parent: one request without a library.
    case all
    /// One request from the one chosen library, as before several could be chosen.
    case one(String)
    /// One request per chosen library, side by side, merged in the list's own order.
    case several([String])
}

/// The parts of a browse query that reading it from each chosen library sets.
protocol MusicLibraryListQuery: Hashable, Sendable {
    var parentId: String? { get set }
    var startIndex: Int32? { get set }
    var limit: Int32? { get set }
    var fields: [Components.Schemas.ItemFields]? { get set }
    var sortBy: [Components.Schemas.ItemSortBy]? { get set }
    var sortOrder: [Components.Schemas.SortOrder]? { get set }
    /// The list this query pages through, whichever page and library it asks for.
    var mergedList: MergedListPositions.List { get }
}

extension MusicLibraryListQuery {
    var unpaged: Self {
        var query = self
        query.parentId = nil
        query.startIndex = nil
        query.limit = nil
        return query
    }
}

extension Operations.GetItems.Input.Query: MusicLibraryListQuery {
    var mergedList: MergedListPositions.List { .items(unpaged) }
}

extension Operations.GetAlbumArtists.Input.Query: MusicLibraryListQuery {
    var mergedList: MergedListPositions.List { .albumArtists(unpaged) }
}

/// One library's fetched items beside a merged list's position: those after it when reading forwards, or those
/// before it when reading backwards. `reachesEnd` says the library has nothing further that way.
struct MergedRun<Item> {
    var items: [Item]
    var reachesEnd: Bool
}

/// Merges lists read from several music libraries. Each library's own order is kept as the server sent it,
/// so the order only decides how the libraries interleave.
enum MusicLibraryMerge {
    /// Takes up to `limit` items after a position: the next item that sorts first goes next, the earlier library's
    /// on a tie. It stops early if a run is used up before its library is, since that library's next item isn't
    /// known yet; runs of `limit` items never are.
    static func forward<Item>(
        _ runs: [MergedRun<Item>], limit: Int, precedes: (Item, Item) -> Bool
    ) -> (items: [Item], taken: [Int]) {
        var taken = Array(repeating: 0, count: runs.count)
        var items: [Item] = []
        while items.count < limit {
            var next: Int?
            for index in runs.indices {
                guard taken[index] < runs[index].items.count else {
                    if runs[index].reachesEnd { continue }
                    return (items, taken)
                }
                if let best = next {
                    if precedes(runs[index].items[taken[index]], runs[best].items[taken[best]]) { next = index }
                } else {
                    next = index
                }
            }
            guard let next else { break }
            items.append(runs[next].items[taken[next]])
            taken[next] += 1
        }
        return (items, taken)
    }

    /// The `limit` items just before a position, in list order: the mirror of `forward`, so a page read back
    /// from a later position matches the one read on from an earlier one.
    static func backward<Item>(
        _ runs: [MergedRun<Item>], limit: Int, precedes: (Item, Item) -> Bool
    ) -> (items: [Item], taken: [Int]) {
        var remaining = runs.map(\.items.count)
        var reversed: [Item] = []
        func result() -> (items: [Item], taken: [Int]) {
            (reversed.reversed(), runs.indices.map { runs[$0].items.count - remaining[$0] })
        }
        while reversed.count < limit {
            var next: Int?
            for index in runs.indices {
                guard remaining[index] > 0 else {
                    if runs[index].reachesEnd { continue }
                    return result()
                }
                if let best = next {
                    if !precedes(runs[index].items[remaining[index] - 1], runs[best].items[remaining[best] - 1]) {
                        next = index
                    }
                } else {
                    next = index
                }
            }
            guard let next else { break }
            remaining[next] -= 1
            reversed.append(runs[next].items[remaining[next]])
        }
        return result()
    }

    /// Lists in the server's own order, such as search results, taken in turn: each library's first, then
    /// each one's second, and so on.
    static func interleaved<Item>(_ lists: [[Item]]) -> [Item] {
        var items: [Item] = []
        items.reserveCapacity(lists.reduce(0) { $0 + $1.count })
        for position in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where position < list.count { items.append(list[position]) }
        }
        return items
    }

    /// How many of `count` items each library gives a random sample, such as a shuffle's first songs, in
    /// proportion to how many it has. The leftover items go to the largest remainders (the earlier library on
    /// a tie), and no library gives more than it has.
    static func sampleShares(of count: Int, counts libraryCounts: [Int]) -> [Int] {
        let counts = libraryCounts.map { max(0, $0) }
        let total = counts.reduce(0, +)
        guard count > 0, total > 0 else { return counts.map { _ in 0 } }
        guard count < total else { return counts }
        var shares = counts.map { $0 * count / total }
        let byRemainder = counts.indices.sorted {
            let left = counts[$0] * count % total
            let right = counts[$1] * count % total
            return left == right ? $0 < $1 : left > right
        }
        for index in byRemainder.prefix(count - shares.reduce(0, +)) { shares[index] += 1 }
        return shares
    }
}

/// The order a merged list keeps between libraries, matching the server's sort. Sort names are the
/// server's own, compared byte by byte as its database compares them; other names ignore case and accents.
/// Missing values come first when ascending, and sort keys without their own order take the first one given,
/// as the server does.
struct MusicLibraryMergeOrder: Sendable {
    private struct Key: Sendable {
        let sort: Components.Schemas.ItemSortBy
        let isDescending: Bool
    }

    private let keys: [Key]
    private var titles = SongTitleOrder.folded

    init(sortBy: [Components.Schemas.ItemSortBy], sortOrder: [Components.Schemas.SortOrder]) {
        let first = sortOrder.first ?? .ascending
        keys = sortBy.enumerated().map { index, sort in
            Key(sort: sort, isDescending: (index < sortOrder.count ? sortOrder[index] : first) == .descending)
        }
    }

    /// The same order, comparing names the way these runs, which came sorted, have them.
    func matching(_ runs: [[Components.Schemas.BaseItemDto]]) -> Self {
        guard keys.first?.sort == .name else { return self }
        var order = self
        order.titles = SongTitleOrder.of(runs.map { $0.map { $0.name ?? "" } })
        return order
    }

    /// Whether the merge needs each item's sort name, which the server sends only when asked.
    var usesSortNames: Bool { keys.contains { $0.sort == .sortName } }

    func precedes(_ lhs: Components.Schemas.BaseItemDto, _ rhs: Components.Schemas.BaseItemDto) -> Bool {
        for key in keys {
            let order = compare(lhs, rhs, by: key.sort)
            if order != .orderedSame {
                return order == (key.isDescending ? .orderedDescending : .orderedAscending)
            }
        }
        return false
    }

    private func compare(
        _ lhs: Components.Schemas.BaseItemDto, _ rhs: Components.Schemas.BaseItemDto,
        by sort: Components.Schemas.ItemSortBy
    ) -> ComparisonResult {
        let folded = SongTitleOrder.withoutCase
        return switch sort {
        case .sortName:
            Self.bytes(lhs.sortName ?? lhs.name.map(folded), rhs.sortName ?? rhs.name.map(folded))
        case .name: Self.bytes(lhs.name.map(titles.key), rhs.name.map(titles.key))
        case .album: Self.bytes(lhs.album.map(folded), rhs.album.map(folded))
        case .albumArtist: Self.bytes(Self.albumArtist(lhs).map(folded), Self.albumArtist(rhs).map(folded))
        case .artist:
            Self.bytes(
                (lhs.artists?.first ?? Self.albumArtist(lhs)).map(folded),
                (rhs.artists?.first ?? Self.albumArtist(rhs)).map(folded))
        case .dateCreated: Self.value(lhs.dateCreated, rhs.dateCreated)
        case .premiereDate: Self.value(lhs.premiereDate, rhs.premiereDate)
        case .productionYear: Self.value(lhs.productionYear, rhs.productionYear)
        case .parentIndexNumber: Self.value(lhs.parentIndexNumber, rhs.parentIndexNumber)
        case .indexNumber: Self.value(lhs.indexNumber, rhs.indexNumber)
        case .playCount: Self.value(lhs.userData?.value1.playCount, rhs.userData?.value1.playCount)
        case .datePlayed: Self.value(lhs.userData?.value1.lastPlayedDate, rhs.userData?.value1.lastPlayedDate)
        case .communityRating: Self.value(lhs.communityRating, rhs.communityRating)
        case .runtime: Self.value(lhs.runTimeTicks, rhs.runTimeTicks)
        default: .orderedSame
        }
    }

    private static func albumArtist(_ item: Components.Schemas.BaseItemDto) -> String? {
        item.albumArtist ?? item.albumArtists?.first?.name
    }

    private static func bytes(_ lhs: String?, _ rhs: String?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        case (let lhs?, let rhs?):
            if lhs.utf8.elementsEqual(rhs.utf8) { return .orderedSame }
            return lhs.utf8.lexicographicallyPrecedes(rhs.utf8) ? .orderedAscending : .orderedDescending
        }
    }

    private static func value<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): .orderedSame
        case (nil, _): .orderedAscending
        case (_, nil): .orderedDescending
        case (let lhs?, let rhs?): lhs < rhs ? .orderedAscending : (rhs < lhs ? .orderedDescending : .orderedSame)
        }
    }
}

/// Where each chosen library stands at the positions a merged list has handed out, so the list's next
/// page, the page before a letter jump, and playback that keeps loading it all start each library at its own
/// offset. Every JellyfinLibrary shares it, since screens and playback make their own. It keeps the most recently
/// used lists, and for each the items it fetched past its latest page, which start the next one.
actor MergedListPositions {
    static let shared = MergedListPositions()

    /// A list one account reads from one set of music libraries.
    struct Key: Hashable, Sendable {
        let server: URL
        let userId: String
        let libraries: [String]
        let list: List
    }

    enum List: Hashable, Sendable {
        case items(Operations.GetItems.Input.Query)
        case albumArtists(Operations.GetAlbumArtists.Input.Query)
    }

    private struct State {
        var offsets: [Int: [Int]] = [:]
        var totals: [Int]?
        var ahead: (index: Int, offsets: [Int], runs: [[Components.Schemas.BaseItemDto]])?
        var lastUse: UInt64 = 0
    }

    private var lists: [Key: State] = [:]
    private var uses: UInt64 = 0
    private let capacity = 16

    /// The positions this list has handed out, with each library's offset at them, and its libraries' totals.
    func known(_ key: Key) -> (offsets: [Int: [Int]], totals: [Int]?) {
        guard let state = lists[key] else { return ([:], nil) }
        return (state.offsets, state.totals)
    }

    /// The items fetched past `index`, one run per library, when the list's latest page ended there and
    /// nothing has moved that position since, such as a letter jump landing on it.
    func ahead(_ key: Key, at index: Int) -> [[Components.Schemas.BaseItemDto]]? {
        guard let state = lists[key], let ahead = state.ahead, ahead.index == index,
            state.offsets[index] == ahead.offsets
        else { return nil }
        return ahead.runs
    }

    func record(
        _ key: Key, index: Int, offsets: [Int], totals: [Int]? = nil,
        ahead: [[Components.Schemas.BaseItemDto]]? = nil
    ) {
        uses += 1
        var state = lists[key] ?? State()
        state.offsets[index] = offsets
        if let totals { state.totals = totals }
        if let ahead { state.ahead = (index, offsets, ahead) }
        state.lastUse = uses
        lists[key] = state
        if lists.count > capacity, let oldest = lists.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
            lists[oldest] = nil
        }
    }
}

/// A merged page: its items, where each library stands after them, each library's total, and the items
/// fetched past them.
private struct MergedPage {
    var items: [Components.Schemas.BaseItemDto]
    var offsets: [Int]
    var totals: [Int]
    var ahead: [[Components.Schemas.BaseItemDto]] = []
    var total: Int { totals.reduce(0, +) }
}

/// Reads one list's slices from each chosen library side by side.
private struct MergedListReader<Query: MusicLibraryListQuery>: Sendable {
    let query: Query
    let libraries: [String]
    let order: MusicLibraryMergeOrder
    let read: @Sendable (Query) async throws -> Components.Schemas.BaseItemDtoQueryResult

    /// Reads each library's slice, given as its start and count (nil for no limit), or nil to skip that library.
    /// A library without a total gets one from what it returned.
    func readEach(
        _ slice: (Int) -> (start: Int, limit: Int?)?
    ) async throws -> [(items: [Components.Schemas.BaseItemDto], total: Int)?] {
        try await withThrowingTaskGroup(of: (Int, [Components.Schemas.BaseItemDto], Int).self) { group in
            for (index, library) in libraries.enumerated() {
                guard let slice = slice(index) else { continue }
                var query = query
                query.parentId = library
                query.startIndex = Int32(clamping: slice.start)
                query.limit = slice.limit.map { Int32(clamping: $0) }
                let request = query
                let read = read
                group.addTask {
                    let page = try await read(request)
                    let items = page.items ?? []
                    let full = slice.limit.map { items.count >= $0 } ?? false
                    let total = page.totalRecordCount.map(Int.init) ?? (slice.start + items.count + (full ? 1 : 0))
                    return (index, items, total)
                }
            }
            var results: [(items: [Components.Schemas.BaseItemDto], total: Int)?] = libraries.map { _ in nil }
            for try await (index, items, total) in group { results[index] = (items, total) }
            return results
        }
    }

    /// The `limit` items after `offsets`, topping up the runs fetched past them earlier.
    func forward(
        from offsets: [Int], limit: Int, ahead: [[Components.Schemas.BaseItemDto]]?, totals known: [Int]?
    ) async throws -> MergedPage {
        let ahead = ahead?.count == libraries.count ? ahead : nil
        let read = try await readEach { index in
            let have = ahead?[index].count ?? 0
            if have >= limit, known != nil { return nil }
            return (offsets[index] + have, limit - min(have, limit))
        }
        var totals: [Int] = []
        let runs = libraries.indices.map { index in
            let have = ahead?[index] ?? []
            let fetched = read[index]
            let total = fetched?.total ?? known?[index] ?? 0
            totals.append(total)
            let items = have + (fetched?.items ?? [])
            return MergedRun(items: items, reachesEnd: offsets[index] + items.count >= total)
        }
        let merged = MusicLibraryMerge.forward(
            runs, limit: limit, precedes: order.matching(runs.map(\.items)).precedes)
        return MergedPage(
            items: merged.items,
            offsets: libraries.indices.map { offsets[$0] + merged.taken[$0] },
            totals: totals,
            ahead: libraries.indices.map { Array(runs[$0].items.dropFirst(merged.taken[$0])) }
        )
    }

    /// The `limit` items just before `offsets`. A library already at its start is only counted, and only
    /// when its total isn't known.
    func backward(from offsets: [Int], limit: Int, totals known: [Int]?) async throws -> MergedPage {
        let read = try await readEach { index in
            guard offsets[index] > 0 else { return known == nil ? (0, 0) : nil }
            let start = max(0, offsets[index] - limit)
            return (start, offsets[index] - start)
        }
        var totals: [Int] = []
        let runs = libraries.indices.map { index in
            totals.append(read[index]?.total ?? known?[index] ?? offsets[index])
            return MergedRun(items: read[index]?.items ?? [], reachesEnd: offsets[index] <= limit)
        }
        let merged = MusicLibraryMerge.backward(
            runs, limit: limit, precedes: order.matching(runs.map(\.items)).precedes)
        return MergedPage(
            items: merged.items, offsets: libraries.indices.map { offsets[$0] - merged.taken[$0] }, totals: totals
        )
    }
}

extension JellyfinLibrary {
    /// The music library rule for every list a person browses, with a choice of several: a query with its own
    /// parent, and playlists, which live outside music libraries, keep every song.
    func musicLibraryScope(parentId: String?, isPlaylists: Bool) -> MusicLibrarySelection {
        let ids = connection.musicLibraryIds
        guard parentId == nil, !isPlaylists, let first = ids.first else { return .all }
        return ids.count == 1 ? .one(first) : .several(ids)
    }

    func mergedListKey(_ query: some MusicLibraryListQuery, libraries: [String]) -> MergedListPositions.Key {
        MergedListPositions.Key(
            server: connection.baseURL, userId: connection.userId, libraries: libraries, list: query.mergedList
        )
    }

    /// Reads a list from several music libraries and merges it in its own order. Its total is the sum
    /// of the libraries' totals. A query with a start index pages: each page starts every library where the
    /// list's last page, or a letter jump, left it. One the list hasn't handed out is reached by reading on from
    /// the nearest one before it, or back from the nearest after it, whichever is closer.
    func mergedList<Query: MusicLibraryListQuery>(
        _ query: Query, libraries: [String],
        read: @escaping @Sendable (Query) async throws -> Components.Schemas.BaseItemDtoQueryResult
    ) async throws -> Components.Schemas.BaseItemDtoQueryResult {
        let order = MusicLibraryMergeOrder(sortBy: query.sortBy ?? [], sortOrder: query.sortOrder ?? [])
        var base = query
        if order.usesSortNames, base.fields?.contains(.sortName) != true {
            base.fields = (base.fields ?? []) + [.sortName]
        }
        let reader = MergedListReader(query: base, libraries: libraries, order: order, read: read)
        let zero = libraries.map { _ in 0 }
        func result(_ items: [Components.Schemas.BaseItemDto], total: Int) -> Components.Schemas.BaseItemDtoQueryResult
        {
            .init(items: items, totalRecordCount: Int32(clamping: total), startIndex: query.startIndex)
        }

        guard let limit = query.limit.map(Int.init) else {
            let read = try await reader.readEach { _ in (0, nil) }
            let runs = read.map { MergedRun(items: $0?.items ?? [], reachesEnd: true) }
            let merged = MusicLibraryMerge.forward(
                runs, limit: .max, precedes: order.matching(runs.map(\.items)).precedes)
            return result(
                Array(merged.items.dropFirst(Int(query.startIndex ?? 0))),
                total: read.reduce(0) { $0 + ($1?.total ?? 0) })
        }
        if limit <= 0 {
            let read = try await reader.readEach { _ in (0, 0) }
            return result([], total: read.reduce(0) { $0 + ($1?.total ?? 0) })
        }
        // A list's first few, such as a Home row, doesn't page.
        guard let startIndex = query.startIndex.map(Int.init) else {
            let page = try await reader.forward(from: zero, limit: limit, ahead: nil, totals: nil)
            return result(page.items, total: page.total)
        }

        let positions = MergedListPositions.shared
        let key = mergedListKey(query, libraries: libraries)
        let known = await positions.known(key)
        var totals = known.totals
        let end = known.totals.map { (index: $0.reduce(0, +), offsets: $0) }
        func offsets(at index: Int) -> [Int]? {
            if index == 0 { return zero }
            if let offsets = known.offsets[index] { return offsets }
            return end?.index == index ? end?.offsets : nil
        }

        // The page just before a position the list knows, such as the one before a letter jump.
        if offsets(at: startIndex) == nil, let after = offsets(at: startIndex + limit) {
            let page = try await reader.backward(from: after, limit: limit, totals: totals)
            if page.items.count == limit {
                await positions.record(key, index: startIndex, offsets: page.offsets, totals: page.totals)
                return result(page.items, total: page.total)
            }
        }

        var start = offsets(at: startIndex)
        // The first page always reads afresh, so pulling to refresh shows what changed.
        var ahead = startIndex == 0 ? nil : await positions.ahead(key, at: startIndex)
        if start == nil {
            let before = known.offsets.keys.filter { $0 < startIndex }.max() ?? 0
            let after = (Array(known.offsets.keys) + [end?.index].compactMap { $0 }).filter { $0 > startIndex }.min()
            var current: [Int]
            if let after, let afterOffsets = offsets(at: after), after - startIndex < startIndex - before {
                var index = after
                current = afterOffsets
                while index > startIndex {
                    try Task.checkCancellation()
                    let page = try await reader.backward(
                        from: current, limit: min(200, index - startIndex), totals: totals)
                    if page.items.isEmpty { break }
                    index -= page.items.count
                    current = page.offsets
                    totals = page.totals
                    await positions.record(key, index: index, offsets: current, totals: totals)
                }
            } else {
                var index = before
                current = offsets(at: before) ?? zero
                ahead = await positions.ahead(key, at: before)
                while index < startIndex {
                    try Task.checkCancellation()
                    let page = try await reader.forward(
                        from: current, limit: min(200, startIndex - index), ahead: ahead, totals: totals)
                    if page.items.isEmpty { break }
                    index += page.items.count
                    current = page.offsets
                    ahead = page.ahead
                    totals = page.totals
                    await positions.record(key, index: index, offsets: current, totals: totals, ahead: ahead)
                }
            }
            start = current
        }

        let page = try await reader.forward(from: start ?? zero, limit: limit, ahead: ahead, totals: totals)
        await positions.record(
            key, index: startIndex + page.items.count, offsets: page.offsets, totals: page.totals, ahead: page.ahead
        )
        return result(page.items, total: page.total)
    }

    /// Runs `read` for each chosen library side by side, returning its results in the chosen order.
    func eachMusicLibrary<Value: Sendable>(
        _ libraries: [String], read: @escaping @Sendable (String) async throws -> Value
    ) async throws -> [Value] {
        try await withThrowingTaskGroup(of: (Int, Value).self) { group in
            for (index, library) in libraries.enumerated() {
                group.addTask { (index, try await read(library)) }
            }
            var values: [Value?] = libraries.map { _ in nil }
            for try await (index, value) in group { values[index] = value }
            return values.compactMap { $0 }
        }
    }
}
