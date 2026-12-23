import Foundation
import ServerKit
import SongbirdModels
import WatchLink

/// Answers the Watch's library pages with the loaders and saved copies the phone's own screens use, in the order
/// the phone shows them, a page at a time.
@MainActor
final class WatchBrowseResponder {
    private let accounts: AccountManager
    private let pins: PinnedPlaylists
    /// The last whole list a page was cut from, so the next page and a play from it don't fetch it again.
    private var recent: Recent?

    private struct Recent {
        let key: String
        let source: LibrarySourceID
        let loadedAt: ContinuousClock.Instant
        let items: [WatchBrowseItem]
        let album: AlbumDetail?
    }

    /// Long enough to page through a list, short enough that a change on the server shows up next visit.
    private static let freshness = Duration.seconds(120)

    init(accounts: AccountManager, pins: PinnedPlaylists) {
        self.accounts = accounts
        self.pins = pins
    }

    func reply(to request: WatchBrowseRequest) async -> WatchReply {
        guard let accountID = accounts.currentAccountId else { return .failed(.signedOut) }
        // Offline, or opened with no server found: what is on the phone, as the phone's offline pages show it.
        // Every request failed "Server unavailable" before, downloads or not.
        guard let connection = accounts.currentMusicConnection, !OfflinePages.isOffline(accounts: accounts) else {
            return offlineReply(to: request, accountID: accountID)
        }
        let library = connection.musicLibrary
        let source = LibrarySourceID(accountID: accountID, musicConnection: connection)
        let offset = max(0, request.offset)
        do {
            let page: WatchBrowsePage
            switch request {
            case .playlists:
                let items = try await list("playlists", source: source) {
                    let playlists = try await library.playlists()
                    await ScreenResponseCache.save(playlists, accountID: accountID, key: "playlists")
                    return self.items(for: self.pinnedFirst(playlists))
                } saved: {
                    await ScreenResponseCache.load([PlaylistSummary].self, accountID: accountID, key: "playlists")
                        .map { self.items(for: self.pinnedFirst($0)) }
                }
                // One hidden since the list was kept leaves at once.
                let hidden = connection.hiddenPlaylistIds
                page = WatchPaging.page(items: items.filter { !hidden.contains($0.collection.id) }, offset: offset)
            case .albums:
                let sort =
                    AlbumSort(rawValue: UserDefaults.standard.string(forKey: "library.albums.sort") ?? "")
                    ?? .recentlyAdded
                do {
                    let loaded = try await library.albums(sort: sort, startIndex: offset, limit: WatchLink.pageSize)
                    page = WatchBrowsePage(items: loaded.albums.map(Self.item), offset: offset, total: loaded.total)
                } catch {
                    guard offset == 0,
                        let saved = await ScreenResponseCache.loadPage(
                            AlbumSummary.self, accountID: accountID, key: "albums:\(sort.rawValue)"
                        )
                    else { throw error }
                    page = WatchPaging.page(items: saved.items.map(Self.item), offset: 0)
                }
            case .artists:
                let sort =
                    ArtistSort(rawValue: UserDefaults.standard.string(forKey: "library.artists.sort") ?? "") ?? .name
                do {
                    let loaded = try await library.artists(sort: sort, startIndex: offset, limit: WatchLink.pageSize)
                    page = WatchBrowsePage(items: loaded.artists.map(Self.item), offset: offset, total: loaded.total)
                } catch {
                    guard offset == 0,
                        let saved = await ScreenResponseCache.loadPage(
                            ArtistSummary.self, accountID: accountID, key: "artists:\(sort.rawValue)"
                        )
                    else { throw error }
                    page = WatchPaging.page(items: saved.items.map(Self.item), offset: 0)
                }
            case .album(let id, _):
                let detail = try await album(id: id, library: library)
                page = WatchPaging.page(songs: detail.tracks.map { WatchBridge.song($0.track) }, offset: offset)
            case .playlist(let id, _):
                let loaded = try await library.playlistEntries(id: id, startIndex: offset, limit: WatchLink.pageSize)
                page = WatchBrowsePage(
                    songs: loaded.entries.map { WatchBridge.song($0.song.track) }, offset: offset, total: loaded.total
                )
            case .artist(let id, _):
                let items = try await list("artist:\(id)", source: source) {
                    let detail = try await library.artist(id: id)
                    await ScreenResponseCache.save(detail, accountID: accountID, key: "artist:\(id)")
                    return detail.albums.map(Self.item)
                } saved: {
                    await ScreenResponseCache.load(ArtistDetail.self, accountID: accountID, key: "artist:\(id)")
                        .map { $0.albums.map(Self.item) }
                }
                page = WatchPaging.page(items: items, offset: offset)
            }
            // The same account's songs, whichever address of the server they came from.
            guard source.accountID == accounts.currentAccountId else {
                return .failed(.unavailable)
            }
            return .page(page)
        } catch {
            return .failed(accounts.watchFailure)
        }
    }

    /// An album's songs, from the last page sent when it's still fresh, then the server, then the saved copy.
    func album(id: String, library: any MusicLibraryClient) async throws -> AlbumDetail {
        let accountID = accounts.currentAccountId
        let source = LibrarySourceID(accountID: accountID, musicConnection: accounts.currentMusicConnection)
        if let recent, recent.key == "album:\(id)", recent.source == source, let album = recent.album,
            recent.loadedAt.duration(to: .now) < Self.freshness
        {
            return album
        }
        do {
            let detail = try await library.album(id: id)
            recent = Recent(key: "album:\(id)", source: source, loadedAt: .now, items: [], album: detail)
            await ScreenResponseCache.save(detail, accountID: accountID, key: "album:\(id)")
            return detail
        } catch {
            guard let saved = await ScreenResponseCache.load(AlbumDetail.self, accountID: accountID, key: "album:\(id)")
            else {
                throw error
            }
            return saved
        }
    }

    /// A whole list, kept briefly for the pages after the first; the saved copy stands in when the server can't.
    private func list(
        _ key: String, source: LibrarySourceID,
        load: () async throws -> [WatchBrowseItem], saved: () async -> [WatchBrowseItem]?
    ) async throws -> [WatchBrowseItem] {
        if let recent, recent.key == key, recent.source == source, recent.loadedAt.duration(to: .now) < Self.freshness {
            return recent.items
        }
        do {
            let items = try await load()
            recent = Recent(key: key, source: source, loadedAt: .now, items: items, album: nil)
            return items
        } catch {
            guard let items = await saved() else { throw error }
            return items
        }
    }

    /// A page made from what is on this iPhone: downloaded playlists, the albums and artists with songs here, and
    /// an album's, playlist's or artist's songs that are here.
    private func offlineReply(to request: WatchBrowseRequest, accountID: UUID) -> WatchReply {
        let here = OnPhoneLibrary.shared
        let offset = max(0, request.offset)
        let page: WatchBrowsePage
        switch request {
        case .playlists:
            page = WatchPaging.page(
                items: items(for: pinnedFirst(here.playlists(accountID: accountID))), offset: offset)
        case .albums:
            page = WatchPaging.page(items: here.albums(accountID: accountID).map(Self.item), offset: offset)
        case .artists:
            page = WatchPaging.page(items: here.artists(accountID: accountID).map(Self.item), offset: offset)
        case .album(let id, _):
            guard let album = here.album(id: id, accountID: accountID) else { return .failed(accounts.watchFailure) }
            page = WatchPaging.page(songs: album.tracks.map { WatchBridge.song($0.track) }, offset: offset)
        case .playlist(let id, _):
            guard let playlist = here.playlist(id: id, summary: nil, accountID: accountID) else {
                return .failed(accounts.watchFailure)
            }
            page = WatchPaging.page(songs: playlist.entries.map { WatchBridge.song($0.song.track) }, offset: offset)
        case .artist(let id, _):
            let albumIDs = Set(here.tracks(accountID: accountID).filter { $0.artistId == id }.compactMap(\.albumId))
            page = WatchPaging.page(
                items: here.albums(accountID: accountID).filter { albumIDs.contains($0.id) }.map(Self.item),
                offset: offset
            )
        }
        return .page(page)
    }

    /// Pinned playlists lead, in their pinned order, as on the phone's Library.
    private func pinnedFirst(_ playlists: [PlaylistSummary]) -> [PlaylistSummary] {
        let pinned = pins.playlists.map(\.id)
        let order = Dictionary(pinned.enumerated().map { ($1, $0) }) { first, _ in first }
        return playlists.filter { order[$0.id] != nil }.sorted { order[$0.id] ?? 0 < order[$1.id] ?? 0 }
            + playlists.filter { order[$0.id] == nil }
    }

    private func items(for playlists: [PlaylistSummary]) -> [WatchBrowseItem] {
        playlists.map { playlist in
            WatchBrowseItem(
                collection: WatchCollection(kind: .playlist, id: playlist.id, title: playlist.name),
                subtitle: String(
                    AttributedString(localized: "^[\(playlist.songCount) song](inflect: true)").characters),
                artwork: playlist.artworkURL?.absoluteString
            )
        }
    }

    private static func item(_ album: AlbumSummary) -> WatchBrowseItem {
        WatchBrowseItem(
            collection: WatchCollection(kind: .album, id: album.id, title: MediaTitleFormatting.album(album.title)),
            subtitle: MediaTitleFormatting.artist(album.artist), artwork: album.artworkURL?.absoluteString
        )
    }

    private static func item(_ artist: ArtistSummary) -> WatchBrowseItem {
        WatchBrowseItem(
            collection: WatchCollection(kind: .artist, id: artist.id, title: MediaTitleFormatting.artist(artist.name)),
            subtitle: artist.albumCount.map {
                String(AttributedString(localized: "^[\($0) album](inflect: true)").characters)
            },
            artwork: artist.artworkURL?.absoluteString
        )
    }
}

extension AccountManager {
    /// Why the server gave the Watch nothing: the account's own trouble when it has one. "Server unavailable" for a
    /// sign-in that had ended sent the listener to look at a server that was fine.
    var watchFailure: WatchFailure {
        switch currentIssue {
        case .signInExpired?: .signInExpired
        case .serverTooOld?: .serverTooOld
        case nil: .offline
        }
    }
}
