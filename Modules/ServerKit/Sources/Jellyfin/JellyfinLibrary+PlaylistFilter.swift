import Foundation
import JellyfinAPI
import OpenAPIRuntime
import SongbirdModels

/// Whose a playlist is, as Library sorts them. allstarr's playlist kinds will add feeds and
/// followed playlists here; until then allstarr's synced playlists are the listener's own.
public enum PlaylistKind: String, Codable, Hashable, Sendable {
    /// The listener's own, and any playlist Songbird hasn't checked, as with "All music libraries".
    case yours
    /// Someone else's, shared with the listener or public.
    case shared
}

/// A playlist as Library lists it, with whose it is.
public struct LibraryPlaylist: Identifiable, Hashable, Sendable {
    public let summary: PlaylistSummary
    public let kind: PlaylistKind
    public var id: String { summary.id }

    public init(summary: PlaylistSummary, kind: PlaylistKind) {
        self.summary = summary
        self.kind = kind
    }
}

/// The listener's playlists, and which of them each list shows.
public struct LibraryPlaylists: Equatable, Sendable {
    /// Every playlist the server lists for the listener, newest first, as before the filter.
    public let all: [PlaylistSummary]
    /// The ones the music library filter keeps, in the same order, hidden ones included.
    public let filtered: [LibraryPlaylist]
    /// The playlists the listener hid from Library on this device.
    public let hiddenIds: Set<String>

    public init(all: [PlaylistSummary], filtered: [LibraryPlaylist], hiddenIds: Set<String> = []) {
        self.all = all
        self.filtered = filtered
        self.hiddenIds = hiddenIds
    }

    /// What every playlist list shows: Library, pinned, CarPlay and the Watch.
    public var shown: [LibraryPlaylist] { filtered.filter { !hiddenIds.contains($0.id) } }
    /// What Search and Siri find by name: the filter's playlists, hidden ones included.
    public var findable: [PlaylistSummary] { filtered.map(\.summary) }
    /// What Add to Playlist offers: every playlist but hidden ones, as the library filter doesn't apply to it.
    public var forAdding: [PlaylistSummary] { all.filter { !hiddenIds.contains($0.id) } }
}

extension JellyfinLibrary {
    /// The listener's playlists, newest first, with the music library filter applied and the playlists
    /// hidden on this device set aside. With "All music libraries" nothing is checked.
    /// With chosen libraries, `progress` first gets the list as earlier checks left it, playlists not yet checked
    /// included, whenever some still need checking.
    public func libraryPlaylists(
        progress: (@Sendable (LibraryPlaylists) async -> Void)? = nil
    ) async throws -> LibraryPlaylists {
        let items = try await playlistItems()
        let all = try items.map { try collectionPlaylistSummary(from: $0) }
        let hidden = connection.hiddenPlaylistIds
        func filtered(_ checks: [String: PlaylistCheck]) -> [LibraryPlaylist] {
            zip(items, all).compactMap { item, playlist in
                let check = checks[playlist.id]
                guard check?.isShown != false else { return nil }
                return LibraryPlaylist(summary: playlist, kind: Self.playlistKind(item, check: check))
            }
        }
        guard !connection.musicLibraryIds.isEmpty else {
            return LibraryPlaylists(all: all, filtered: filtered([:]), hiddenIds: hidden)
        }
        let listings = items.map { PlaylistListing(id: $0.id ?? "", etag: $0.etag) }
        let known = await knownPlaylistChecks(listings)
        if known.count < listings.count, let progress {
            await progress(LibraryPlaylists(all: all, filtered: filtered(known), hiddenIds: hidden))
        }
        let checked = await checkPlaylists(listings.filter { known[$0.id] == nil })
        return LibraryPlaylists(all: all, filtered: filtered(known.merging(checked) { $1 }), hiddenIds: hidden)
    }

    /// The playlists Add to Playlist offers: every one the server lists but those hidden on this device and
    /// the ones that refuse new songs: allstarr's read-only ones, and other people's the listener may only play. The
    /// music library filter doesn't apply, so a playlist of the listener's never goes missing from it.
    public func playlistsForAdding() async throws -> [PlaylistSummary] {
        let hidden = connection.hiddenPlaylistIds
        let items = try await playlistItems().filter { !Self.isReadOnlyPlaylist($0) && !hidden.contains($0.id ?? "") }
        // Only someone else's playlist says it can't be deleted, so the rights are asked for those alone.
        let rights = await playlistEditRights(items.filter { $0.canDelete == false }.compactMap(\.id))
        return
            try items
            .filter { item in
                guard item.canDelete == false else { return true }
                // One the server couldn't answer for stays: adding to it says what is wrong.
                let known = item.id.flatMap { rights[$0] } ?? .unknown
                return known == .editor || known == .unknown
            }
            .map { try collectionPlaylistSummary(from: $0) }
    }

    /// Reads the listener's rights on several playlists, four at a time.
    private func playlistEditRights(_ ids: [String]) async -> [String: PlaylistEditRights] {
        await withTaskGroup(of: (String, PlaylistEditRights).self) { group in
            var rights: [String: PlaylistEditRights] = [:]
            var waiting = ids.makeIterator()
            for _ in 0..<4 {
                guard let id = waiting.next() else { break }
                group.addTask { (id, await playlistEditRights(id)) }
            }
            while let (id, right) = await group.next() {
                rights[id] = right
                if let next = waiting.next() { group.addTask { (next, await playlistEditRights(next)) } }
            }
            return rights
        }
    }

    /// Every playlist the server lists for the listener, newest first, with nothing filtered or hidden: what
    /// Siri looks through for a playlist named songbird.
    public func allPlaylists() async throws -> [PlaylistSummary] {
        try await playlistItems().map { try collectionPlaylistSummary(from: $0) }
    }
}

extension JellyfinLibrary {
    /// Whose a listed playlist is: what the filter found, or the listener's own where it didn't look. allstarr's
    /// playlist kind (`AllstarrPlaylistKind`, "Yours", "Feed" or "Followed", on its synced playlists' items)
    /// will be read here to tell feeds and followed playlists apart; until then they count as the listener's.
    static func playlistKind(_ item: Components.Schemas.BaseItemDto, check: PlaylistCheck?) -> PlaylistKind {
        check?.kind ?? .yours
    }

    /// Keeps the playlists among `items` that the music library filter shows, such as Search's. Hidden
    /// playlists stay: Search still finds them.
    func filteredPlaylistItems(_ items: [Components.Schemas.BaseItemDto]) async -> [Components.Schemas.BaseItemDto] {
        guard !connection.musicLibraryIds.isEmpty, !items.isEmpty else { return items }
        let listings = items.map { PlaylistListing(id: $0.id ?? "", etag: $0.etag) }
        let known = await knownPlaylistChecks(listings)
        let checks = known.merging(await checkPlaylists(listings.filter { known[$0.id] == nil })) { $1 }
        return items.filter { checks[$0.id ?? ""]?.isShown != false }
    }

    /// Checks already made for these versions of the playlists and the chosen libraries.
    private func knownPlaylistChecks(_ listings: [PlaylistListing]) async -> [String: PlaylistCheck] {
        let libraries = connection.musicLibraryIds
        var known: [String: PlaylistCheck] = [:]
        for listing in listings where !listing.id.isEmpty {
            if let check = await PlaylistChecks.shared.cached(
                playlistCheckKey(listing.id), etag: listing.etag, libraries: libraries)
            {
                known[listing.id] = check
            }
        }
        return known
    }

    /// Checks each playlist, two at a time: allstarr's synced playlists each cost its server many lookups, as the
    /// album page's Featured on shelf found. One that couldn't be checked is left out, so it shows.
    private func checkPlaylists(_ listings: [PlaylistListing]) async -> [String: PlaylistCheck] {
        let listings = listings.filter { !$0.id.isEmpty }
        guard !listings.isEmpty else { return [:] }
        let libraries = connection.musicLibraryIds
        let library = self
        let totals = LibrarySongTotals { await library.librarySongTotals(libraries) }
        return await withTaskGroup(of: (String, PlaylistCheck?).self) { group in
            var results: [String: PlaylistCheck] = [:]
            var next = listings.startIndex
            func start() {
                guard next < listings.endIndex else { return }
                let listing = listings[next]
                next += 1
                group.addTask {
                    let key = library.playlistCheckKey(listing.id)
                    let check = await PlaylistChecks.shared.check(key, etag: listing.etag, libraries: libraries) {
                        await library.readPlaylistCheck(listing.id, key: key, libraries: libraries, totals: totals)
                    }
                    return (listing.id, check)
                }
            }
            for _ in 0..<2 { start() }
            while let (id, check) = await group.next() {
                if let check { results[id] = check }
                start()
            }
            return results
        }
    }

    private func playlistCheckKey(_ id: String) -> PlaylistChecks.Key {
        PlaylistChecks.Key(server: connection.baseURL, userId: connection.userId, playlistId: id)
    }

    /// Whose the playlist is and whether its songs come from the chosen libraries, or nil when the server
    /// couldn't say, so the playlist shows and is checked again next time.
    private func readPlaylistCheck(
        _ id: String, key: PlaylistChecks.Key, libraries: [String], totals: LibrarySongTotals
    ) async -> (check: PlaylistCheck, songs: Int?)? {
        let shares: [String]?
        let isPublic: Bool
        var itemIds: [String]?
        switch await playlistDefinition(id) {
        case .unavailable:
            return nil
        case .olderServer:
            shares = nil
            isPublic = false
        case .read(let definition):
            shares = definition.shares.map { $0.compactMap(\.userId) }
            isPublic = definition.openAccess ?? false
            itemIds = definition.itemIds
        }
        let kind: PlaylistKind
        switch PlaylistFilterRules.owner(shares: shares, isPublic: isPublic, userId: connection.userId) {
        case .yours: kind = .yours
        case .someoneElses: kind = .shared
        case .askServer:
            guard let owns = await ownsPlaylist(id) else { return nil }
            kind = owns ? .yours : .shared
        }
        // Someone else's playlist is hidden whatever it holds, so its songs aren't read.
        guard kind == .yours else { return (PlaylistCheck(kind: kind, keepsSongs: false), nil) }
        if itemIds == nil { itemIds = try? await playlistEntryIds(id) }
        guard let itemIds else { return nil }
        let songs = PlaylistFilterRules.songs(itemIds)
        let signature = PlaylistFilterRules.signature(itemIds)
        if let keeps = PlaylistFilterRules.keepsSongs(songs, holdsLibrarySong: nil) {
            return (PlaylistCheck(kind: kind, keepsSongs: keeps), signature)
        }
        if let earlier = await PlaylistChecks.shared.cached(key, songs: signature, libraries: libraries) {
            return (PlaylistCheck(kind: kind, keepsSongs: earlier.keepsSongs), signature)
        }
        guard let holds = await holdsLibrarySong(songs.library, libraries: libraries, totals: totals.value()) else {
            return nil
        }
        return (PlaylistCheck(kind: kind, keepsSongs: holds), signature)
    }

    private enum PlaylistDefinition {
        case read(Components.Schemas.PlaylistDto)
        /// Jellyfin before 10.10, which has no playlist definitions and doesn't say who a playlist is shared with.
        case olderServer
        case unavailable
    }

    private func playlistDefinition(_ id: String) async -> PlaylistDefinition {
        let response: Operations.GetPlaylist.Output
        do {
            response = try await client.getPlaylist(.init(path: .init(playlistId: id)))
        } catch {
            // Jellyfin's "not found" carries a bare message the client can't read, so its status is read instead.
            return Self.status(of: error) == 404 ? .olderServer : .unavailable
        }
        switch response {
        case .ok(let ok):
            return (try? ok.body.json).map { .read($0) } ?? .unavailable
        case .notFound:
            // Older servers have no such endpoint; a playlist deleted since the list loaded fails its songs below.
            return .olderServer
        case .undocumented(let status, _) where [405, 501].contains(status):
            return .olderServer
        default:
            return .unavailable
        }
    }

    /// Whether the listener owns a public playlist they aren't shared on: Jellyfin answers its owner with edit
    /// rights and anyone else with "not found" (10.10's PlaylistsController.GetPlaylistUser).
    private func ownsPlaylist(_ id: String) async -> Bool? {
        let response: Operations.GetPlaylistUser.Output
        do {
            response = try await client.getPlaylistUser(.init(path: .init(playlistId: id, userId: connection.userId)))
        } catch {
            return Self.status(of: error) == 404 ? false : nil
        }
        switch response {
        case .ok(let ok):
            guard let permission = try? ok.body.json else { return nil }
            return PlaylistFilterRules.isOwner(permission, listener: connection.userId)
        case .notFound:
            return false
        default:
            return nil
        }
    }

    /// What the listener may do with a playlist's songs. Jellyfin answers its owner with edit rights, someone it is
    /// shared with by what they were given, and anyone else with "not found".
    func playlistEditRights(_ id: String) async -> PlaylistEditRights {
        let response: Operations.GetPlaylistUser.Output
        do {
            response = try await client.getPlaylistUser(.init(path: .init(playlistId: id, userId: connection.userId)))
        } catch {
            switch Self.status(of: error) {
            case 404: return .notListed
            case 403: return .reader
            default: return .unknown
            }
        }
        switch response {
        case .ok(let ok):
            guard let canEdit = (try? ok.body.json)?.canEdit else { return .unknown }
            return canEdit ? .editor : .reader
        case .notFound: return .notListed
        case .forbidden: return .reader
        default: return .unknown
        }
    }

    /// The songs of a playlist in order, copies included, or nil when the server doesn't say.
    func playlistSongIds(_ id: String) async -> [String]? {
        guard case .read(let definition) = await playlistDefinition(id) else { return nil }
        return definition.itemIds
    }

    private static func status(of error: any Error) -> Int? {
        (error as? ClientError)?.response?.status.code
    }

    /// The playlist's song ids from its entries, for servers without playlist definitions.
    private func playlistEntryIds(_ id: String) async throws -> [String] {
        var query = Operations.GetPlaylistItems.Input.Query()
        query.userId = connection.userId
        query.limit = 500
        query.fields = []
        query.enableImages = false
        query.enableUserData = false
        var ids: [String] = []
        var read = 0
        while true {
            try Task.checkCancellation()
            query.startIndex = Int32(exactly: read)
            let page = try await client.getPlaylistItems(.init(path: .init(playlistId: id), query: query)).ok.body.json
            let batch = page.items ?? []
            read += batch.count
            ids += batch.compactMap(\.id)
            if batch.isEmpty || batch.count < 500 || page.totalRecordCount.map({ read >= Int($0) }) == true { break }
        }
        return ids
    }

    /// Whether any of the songs is in a chosen library. Jellyfin ignores a library given alongside item ids
    /// (10.10's ItemsController clears the parent and Folder.GetItems looks ids up directly), so each library's
    /// song count is read leaving a chunk of the songs out: it drops when one of them is there.
    private func holdsLibrarySong(_ ids: [String], libraries: [String], totals: [Int?]) async -> Bool? {
        guard totals.count == libraries.count else { return nil }
        let counted = libraries.indices.filter { totals[$0] != 0 }
        if counted.contains(where: { totals[$0] == nil }) { return nil }
        for chunk in PlaylistFilterRules.chunks(ids) {
            let counts = await withTaskGroup(of: (Int, Int?).self) { group in
                for index in counted {
                    let library = libraries[index]
                    group.addTask { (index, await self.librarySongCount(library, excluding: chunk)) }
                }
                var counts: [Int: Int?] = [:]
                for await (index, count) in group { counts[index] = count }
                return counts
            }
            for index in counted {
                guard let count = counts[index] ?? nil, let total = totals[index] else { return nil }
                if count < total { return true }
            }
        }
        return false
    }

    /// Each chosen library's song count, nil for one that couldn't be read.
    private func librarySongTotals(_ libraries: [String]) async -> [Int?] {
        await withTaskGroup(of: (Int, Int?).self) { group in
            for (index, library) in libraries.enumerated() {
                group.addTask { (index, await self.librarySongCount(library, excluding: [])) }
            }
            var totals: [Int?] = libraries.map { _ in nil }
            for await (index, total) in group { totals[index] = total }
            return totals
        }
    }

    private func librarySongCount(_ library: String, excluding ids: [String]) async -> Int? {
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.parentId = library
        query.recursive = true
        query.includeItemTypes = [.audio]
        query.excludeItemIds = ids.isEmpty ? nil : ids
        query.limit = 0
        query.enableTotalRecordCount = true
        query.enableImages = false
        query.enableUserData = false
        guard let total = try? await client.getItems(.init(query: query)).ok.body.json.totalRecordCount, total >= 0
        else {
            return nil
        }
        return Int(total)
    }
}

/// One playlist in a list, with the version stamp its check holds for.
private struct PlaylistListing: Sendable {
    let id: String
    /// Jellyfin's Etag for the playlist, which changes whenever it's saved: songs added, removed or moved,
    /// or its sharing changed.
    let etag: String?
}

/// What the filter found for one playlist.
struct PlaylistCheck: Equatable, Sendable {
    let kind: PlaylistKind
    /// Whether its songs keep it: one from a chosen library or from allstarr, or no songs at all.
    /// Not read for someone else's playlist.
    let keepsSongs: Bool

    var isShown: Bool { kind == .yours && keepsSongs }
}

/// What the server says the listener may do with a playlist's songs.
enum PlaylistEditRights: Sendable {
    case editor
    case reader
    /// The listener has no part in the playlist, or the server doesn't know it.
    case notListed
    /// The server couldn't be asked.
    case unknown
}

/// The rules the filter applies to what the server says, apart from the requests.
enum PlaylistFilterRules {
    enum Owner: Equatable, Sendable {
        case yours
        case someoneElses
        /// Public and not shared with the listener: only its owner can say whether it's theirs.
        case askServer
    }

    /// Whose a playlist is from the users it's shared with, which never include its owner, and whether it's public.
    /// Jellyfin shows a private playlist only to its owner and the users it's shared with
    /// (10.10's Playlist.IsVisible, which has no exception for administrators).
    static func owner(shares: [String]?, isPublic: Bool, userId: String) -> Owner {
        // Before Jellyfin 10.10 the server doesn't say who a playlist is shared with: every one is the listener's.
        guard let shares else { return .yours }
        if shares.contains(where: { sameId($0, userId) }) { return .someoneElses }
        return isPublic ? .askServer : .yours
    }

    /// Whether the server's answer for the listener's own permissions says they own the playlist.
    static func isOwner(_ permission: Components.Schemas.PlaylistUserPermissions, listener: String) -> Bool {
        permission.canEdit == true && permission.userId.map { sameId($0, listener) } != false
    }

    /// Jellyfin writes ids with or without dashes, in either case.
    static func sameId(_ lhs: String, _ rhs: String) -> Bool {
        normalized(lhs) == normalized(rhs)
    }

    /// A playlist's songs that live in libraries, once each, and whether it holds allstarr's own (`ext-`), which
    /// sit in no library. Other ids, such as allstarr's unresolved rows, can't be in a library.
    static func songs(_ ids: [String]) -> (library: [String], holdsAllstarrSongs: Bool) {
        var seen: Set<String> = []
        var library: [String] = []
        var holdsAllstarrSongs = false
        for id in ids {
            if id.hasPrefix("ext-") {
                holdsAllstarrSongs = true
            } else if isLibraryId(id), seen.insert(normalized(id)).inserted {
                library.append(id)
            }
        }
        return (library, holdsAllstarrSongs)
    }

    /// Whether the songs keep a playlist of the listener's: allstarr's songs or no library songs at all keep it
    /// without asking, otherwise it takes one from a chosen library. Nil when that still needs asking.
    static func keepsSongs(
        _ songs: (library: [String], holdsAllstarrSongs: Bool), holdsLibrarySong: Bool?
    ) -> Bool? {
        if songs.holdsAllstarrSongs || songs.library.isEmpty { return true }
        return holdsLibrarySong
    }

    /// Ids a request at a time; a hundred keep its address well under servers' and proxies' 8 KB limit.
    static func chunks(_ ids: [String], size: Int = 100) -> [[String]] {
        stride(from: 0, to: ids.count, by: size).map { Array(ids[$0..<min($0 + size, ids.count)]) }
    }

    /// Stands for a playlist's songs, for servers that send no Etag.
    static func signature(_ ids: [String]) -> Int {
        var hasher = Hasher()
        for id in ids { hasher.combine(id) }
        return hasher.finalize()
    }

    /// A Jellyfin item id: 32 hex digits, with or without dashes.
    static func isLibraryId(_ id: String) -> Bool {
        let digits = id.filter { $0 != "-" }
        return digits.count == 32 && (id.count == 32 || id.count == 36) && digits.allSatisfy(\.isHexDigit)
    }

    static func normalized(_ id: String) -> String {
        id.lowercased().filter { $0 != "-" }
    }
}

/// Each chosen library's song count, read once per pass and only when a playlist needs it.
private actor LibrarySongTotals {
    private let read: @Sendable () async -> [Int?]
    private var task: Task<[Int?], Never>?

    init(read: @escaping @Sendable () async -> [Int?]) {
        self.read = read
    }

    func value() async -> [Int?] {
        if let task { return await task.value }
        let read = read
        let task = Task { await read() }
        self.task = task
        return await task.value
    }
}

/// The filter's checks for this run of the app, each kept until its playlist changes or the chosen
/// libraries do. Every JellyfinLibrary shares it, and a playlist being checked is checked once for every list
/// that asks meanwhile.
actor PlaylistChecks {
    static let shared = PlaylistChecks()

    struct Key: Hashable, Sendable {
        let server: URL
        let userId: String
        let playlistId: String
    }

    private struct Entry {
        let etag: String?
        /// The playlist's songs when the check ran, for servers that send no Etag.
        let songs: Int?
        let libraries: [String]
        let check: PlaylistCheck
    }

    private struct Running {
        let etag: String?
        let libraries: [String]
        let task: Task<PlaylistCheck?, Never>
    }

    private var entries: [Key: Entry] = [:]
    private var running: [Key: Running] = [:]

    /// The check made for this version of the playlist, when its server sends an Etag.
    func cached(_ key: Key, etag: String?, libraries: [String]) -> PlaylistCheck? {
        guard let etag, let entry = entries[key], entry.etag == etag, entry.libraries == libraries else { return nil }
        return entry.check
    }

    /// The check made for the same songs, whose library verdict still holds.
    func cached(_ key: Key, songs: Int, libraries: [String]) -> PlaylistCheck? {
        guard let entry = entries[key], entry.songs == songs, entry.libraries == libraries,
            entry.check.kind == .yours
        else { return nil }
        return entry.check
    }

    /// Runs a check, or waits for the same one already under way. A check that couldn't finish isn't kept.
    func check(
        _ key: Key, etag: String?, libraries: [String],
        run: @escaping @Sendable () async -> (check: PlaylistCheck, songs: Int?)?
    ) async -> PlaylistCheck? {
        if let check = cached(key, etag: etag, libraries: libraries) { return check }
        if let current = running[key], current.etag == etag, current.libraries == libraries {
            return await current.task.value
        }
        let task = Task<PlaylistCheck?, Never> {
            guard let result = await run() else { return nil }
            entries[key] = Entry(etag: etag, songs: result.songs, libraries: libraries, check: result.check)
            return result.check
        }
        running[key] = Running(etag: etag, libraries: libraries, task: task)
        let check = await task.value
        if running[key]?.task == task { running[key] = nil }
        return check
    }

    func removeAll() {
        entries.removeAll()
    }
}
