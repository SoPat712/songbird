import CarPlayContent
import Foundation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels

// The library's long lists, which the Library tab and the headings on Home and Library open.
extension CarPlayContext {
    /// A server list shown from the phone's cached first page, then refreshed in place.
    func openPaged<Item: ResponseCacheable & Identifiable & Hashable>(
        title: String, cacheKey: String, empty: CarPlayMessage,
        fetch: @escaping CarPlayPagedList<Item>.Fetch, makeRow: @escaping CarPlayPagedList<Item>.MakeRow,
        then done: @escaping () -> Void
    ) where Item.ID == String {
        let source = source
        Task {
            let cached = await ScreenResponseCache.loadPage(Item.self, accountID: source.accountID, key: cacheKey)
            guard isCurrentAccount(source) else { return done() }
            let page = CarPlayPagedList(
                title: title, context: self, items: cached?.items ?? [], total: cached?.total,
                empty: empty, fetch: fetch, makeRow: makeRow
            )
            page.onFirstPage = { items, total in
                await ScreenResponseCache.savePage(
                    items, total: total, nextStartIndex: items.count, accountID: source.accountID, key: cacheKey
                )
            }
            page.refresh()
            push(page.list.template, owner: page, then: done)
        }
    }

    static func albumsKey(_ sort: AlbumSort) -> String { "albums:\(sort.rawValue)" }

    func openAlbums(sort: AlbumSort, title: String, then done: @escaping () -> Void) {
        guard library != nil else {
            done()
            return showStillLooking()
        }
        let source = source
        openPaged(
            title: title, cacheKey: Self.albumsKey(sort), empty: CarPlayMessage(String(localized: "No albums")),
            fetch: { [weak self] start, limit in
                guard let self else { throw CancellationError() }
                let page = try await self.library(for: source).albums(sort: sort, startIndex: start, limit: limit)
                return (page.albums, page.total)
            },
            makeRow: { context, album, _, _ in context.row(context.albumEntry(album)) }, then: done
        )
    }

    /// The favorite songs in the order the phone's page has them. That order is made here and not by the server, so
    /// all of them are read before one of them plays the rest.
    func openFavorites(_ opening: Opening, then done: @escaping () -> Void) {
        guard let library else { return done() }
        let source = source
        Task { [self] in
            let kept = await ScreenResponseCache.loadPage(
                SearchHit.self, accountID: source.accountID, key: "saved-songs")
            var songs = Self.ordered(kept?.items.compactMap(Self.song) ?? [])
            if songs.isEmpty {
                guard let read = try? await Self.favorites(of: library) else {
                    done()
                    guard isStillWanted(opening) else { return }
                    return showFailure(String(localized: "Couldn't load your favorites. Try again."))
                }
                songs = Self.ordered(read)
            }
            guard isStillWanted(opening), isCurrentAccount(source) else { return done() }
            let playing = CarPlayTracks(songs.map(\.track))
            let queueContext = QueueContext(kind: .songs, title: String(localized: "Favorites"))
            let title = String(localized: "Favorites")
            let top = CarPlayPageTop(Self.facts(title: title, tracks: playing.tracks), context: self)
            top.play = { [weak self] shuffled in
                self?.playAll(playing.tracks, shuffled: shuffled, context: queueContext, source: source)
            }
            let page = CarPlayPagedList(
                title: title, context: self, items: songs, top: top,
                empty: CarPlayMessage(String(localized: "No favorites yet")), fetch: nil
            ) { context, song, index, _ in
                context.row(
                    context.songEntry(song.track) { [weak context] in
                        context?.play(
                            playing.tracks, startingAt: playing.index(of: song.id, listedAt: index),
                            context: queueContext, source: source)
                    })
            }
            push(page.list.template, owner: page, then: done)
            // The kept list showed at once; the server's replaces it in place if anything changed.
            guard kept?.items.isEmpty == false, let fresh = try? await Self.favorites(of: library),
                source == self.source
            else { return }
            let ordered = Self.ordered(fresh)
            playing.tracks = ordered.map(\.track)
            top.update(Self.facts(title: title, tracks: playing.tracks))
            page.replace(ordered)
        }
    }

    private static func favorites(of library: any MusicLibraryClient) async throws -> [LibraryTrack] {
        var songs: [LibraryTrack] = []
        var seen: Set<String> = []
        var start = 0
        while songs.count < FavoritesShuffle.limit {
            let page = try await library.favoriteSongs(startIndex: start, limit: 200)
            songs += page.songs.filter { seen.insert($0.id).inserted }
            start += page.songs.count
            guard !page.songs.isEmpty, start < page.total else { break }
        }
        return songs
    }

    private static func ordered(_ songs: [LibraryTrack]) -> [LibraryTrack] {
        let sort = UserDefaults.standard.string(forKey: "favoritesSort").flatMap(FavoritesSort.init) ?? .title
        return sort.resolved(among: FavoritesSort.choices(for: songs) { $0 }).ordered(songs) { $0 }
    }

    private static func song(_ hit: SearchHit) -> LibraryTrack? {
        if case .song(let song) = hit { song } else { nil }
    }
}
