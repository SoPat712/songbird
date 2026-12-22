import CarPlay
import CarPlayContent
import Player
import ServerKit
import SongbirdModels
import UIKit

/// Library: Playlists, Albums, Artists, Songs and Downloaded, each in the phone's saved order. Offline it
/// shows the music on this iPhone instead, as the phone's Library does.
@MainActor
final class CarPlayLibraryTab: CarPlayTabContent {
    private struct DownloadsKey: Equatable {
        let revision: UUID
        let collections: [String]
    }

    private let list: CarPlayList
    private weak var context: CarPlayContext?
    private var state: CarPlayTabState?
    private var downloadsObservation: CarPlayObservation<DownloadsKey>?
    private var renderID = UUID()

    var template: CPListTemplate { list.template }

    init(context: CarPlayContext) {
        self.context = context
        list = CarPlayList(title: String(localized: "Library"), context: context, asksSiri: true)
        list.template.tabTitle = String(localized: "Library")
        list.template.tabImage = UIImage(systemName: "books.vertical")
    }

    func update(_ state: CarPlayTabState) {
        guard state != self.state else { return }
        let wasOffline = self.state?.account.isOffline
        self.state = state
        guard wasOffline != state.account.isOffline else { return }
        downloadsObservation?.cancel()
        renderID = UUID()
        if state.account.isOffline { followDownloads() } else { showCategories() }
    }

    func didSelect() {}

    private func showCategories() {
        guard let context else { return }
        let rows = CarPlayLibraryCategory.allCases.map { category in
            context.row(Self.title(category), image: .symbol(Self.symbol(category)), opens: true) { [weak self] done in
                guard let self else { return done() }
                self.open(category, then: done)
            }
        }
        list.show([CarPlayListSection(rows: rows)], ifEmpty: CarPlayMessage(.loading))
    }

    private func followDownloads() {
        list.showEmpty(.loading)
        downloadsObservation = CarPlayObservation({
            let downloads = DownloadManager.shared
            return DownloadsKey(
                revision: downloads.downloadedItemsRevision, collections: downloads.collections.map(\.id))
        }) { [weak self] _ in
            guard let self else { return }
            let id = UUID()
            self.renderID = id
            Task {
                guard let context = self.context else { return }
                let sections = await context.downloadedSections()
                guard self.renderID == id else { return }
                self.list.show(sections, ifEmpty: CarPlayMessage(.nothingDownloaded))
            }
        }
    }

    private func open(_ category: CarPlayLibraryCategory, then done: @escaping () -> Void) {
        guard let context else { return done() }
        let opening = context.startOpening()
        // Downloaded needs no server; the rest wait for one. Before the first server check ends there is none, and
        // a tap did nothing, Downloaded included.
        if category == .downloaded {
            Task {
                let sections = await context.downloadedSections()
                guard context.isStillWanted(opening) else { return done() }
                let page = CarPlayList(title: Self.title(category), context: context)
                page.show(sections, ifEmpty: CarPlayMessage(.nothingDownloaded))
                context.push(page.template, owner: page, then: done)
            }
            return
        }
        guard let library = context.library else {
            done()
            return context.showStillLooking()
        }
        let defaults = UserDefaults.standard
        switch category {
        case .playlists:
            openPlaylists(opening, then: done)
        case .albums:
            // The phone's saved sort, so the car lists albums in the same order.
            let sort = defaults.string(forKey: "library.albums.sort").flatMap(AlbumSort.init) ?? .recentlyAdded
            openPaged(
                title: Self.title(category), cacheKey: "albums:\(sort.rawValue)",
                empty: CarPlayMessage(String(localized: "No albums")),
                fetch: { start, limit in
                    let page = try await library.albums(sort: sort, startIndex: start, limit: limit)
                    return (page.albums, page.total)
                },
                makeRow: { context, album, _, _ in context.albumRow(album) }, then: done
            )
        case .artists:
            let sort = defaults.string(forKey: "library.artists.sort").flatMap(ArtistSort.init) ?? .name
            openPaged(
                title: Self.title(category), cacheKey: "artists:\(sort.rawValue)",
                empty: CarPlayMessage(String(localized: "No artists")),
                fetch: { start, limit in
                    let page = try await library.artists(sort: sort, startIndex: start, limit: limit)
                    return (page.artists, page.total)
                },
                makeRow: { context, artist, _, _ in context.artistRow(artist) }, then: done
            )
        case .songs:
            let sort = defaults.string(forKey: "library.songs.sort").flatMap(SongSort.init) ?? .title
            let source = context.source
            openPaged(
                title: Self.title(category), cacheKey: "songs:\(sort.rawValue)",
                empty: CarPlayMessage(String(localized: "No songs")),
                fetch: { start, limit in
                    let page = try await library.songs(sort: sort, startIndex: start, limit: limit)
                    return (page.songs, page.total)
                },
                makeRow: { context, song, index, list in
                    context.songRow(song.track) { [weak context, weak list] in
                        guard let list else { return }
                        let next = list.nextStart
                        context?.playSongs(
                            list.items, from: index - list.base, nextStartIndex: next, total: list.total ?? next,
                            sort: sort, source: source
                        )
                    }
                },
                then: done
            )
        case .downloaded:
            done()
        }
    }

    /// Pinned playlists first, as on the phone's Playlists page, then every playlist, newest first.
    private func openPlaylists(_ opening: CarPlayContext.Opening, then done: @escaping () -> Void) {
        guard let context, let library = context.library else { return done() }
        let source = context.source
        Task {
            let cached = await ScreenResponseCache.load(
                [PlaylistSummary].self, accountID: source.accountID, key: "playlists")
            var playlists = cached
            if playlists == nil { playlists = try? await library.playlists() }
            guard context.isStillWanted(opening), context.isCurrentAccount(source) else { return done() }
            guard let playlists else {
                done()
                return context.showAlert(String(localized: "Couldn't load playlists. Try again."))
            }
            let pins = context.accounts.musicFeatures.showsPlaylistPins ? (context.runtime.pins?.playlists ?? []) : []
            let pinned = Array(pins.map(context.playlistRow).prefix(max(0, context.maximumItemCount / 2)))
            let page = CarPlayPagedList(
                title: Self.title(.playlists), context: context, items: playlists,
                header: pinned.isEmpty ? nil : String(localized: "Playlists").carPlayHeader,
                leading: [CarPlayListSection(header: String(localized: "Pinned").carPlayHeader, rows: pinned)],
                empty: CarPlayMessage(String(localized: "No playlists")), fetch: nil
            ) { context, playlist, _, _ in context.playlistRow(playlist) }
            context.push(page.list.template, owner: page, then: done)
            guard cached != nil else {
                return await ScreenResponseCache.save(playlists, accountID: source.accountID, key: "playlists")
            }
            guard let fresh = try? await library.playlists(), source == context.source, fresh != cached else { return }
            page.replace(fresh)
            await ScreenResponseCache.save(fresh, accountID: source.accountID, key: "playlists")
        }
    }

    /// A server list shown from the phone's cached first page, then refreshed in place.
    private func openPaged<Item: ResponseCacheable & Identifiable & Hashable>(
        title: String, cacheKey: String, empty: CarPlayMessage,
        fetch: @escaping CarPlayPagedList<Item>.Fetch, makeRow: @escaping CarPlayPagedList<Item>.MakeRow,
        then done: @escaping () -> Void
    ) where Item.ID == String {
        guard let context else { return done() }
        let source = context.source
        Task {
            let cached = await ScreenResponseCache.loadPage(Item.self, accountID: source.accountID, key: cacheKey)
            guard context.isCurrentAccount(source) else { return done() }
            let page = CarPlayPagedList(
                title: title, context: context, items: cached?.items ?? [], total: cached?.total,
                empty: empty, fetch: fetch, makeRow: makeRow
            )
            page.onFirstPage = { items, total in
                await ScreenResponseCache.savePage(
                    items, total: total, nextStartIndex: items.count, accountID: source.accountID, key: cacheKey
                )
            }
            page.refresh()
            context.push(page.list.template, owner: page, then: done)
        }
    }

    private static func title(_ category: CarPlayLibraryCategory) -> String {
        switch category {
        case .playlists: String(localized: "Playlists", comment: "Browse or filter label.")
        case .albums: String(localized: "Albums", comment: "Browse or filter label.")
        case .artists: String(localized: "Artists", comment: "Browse or filter label.")
        case .songs: String(localized: "Songs", comment: "Browse or filter label.")
        case .downloaded: String(localized: "Downloaded", comment: "CarPlay library page of music on this iPhone.")
        }
    }

    private static func symbol(_ category: CarPlayLibraryCategory) -> String {
        switch category {
        case .playlists: "music.note.list"
        case .albums: "square.stack"
        case .artists: "person"
        case .songs: "music.note"
        case .downloaded: "arrow.down.circle.fill"
        }
    }
}
