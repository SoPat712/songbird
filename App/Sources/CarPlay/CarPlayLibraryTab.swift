import CarPlay
import CarPlayContent
import Player
import ServerKit
import SongbirdModels
import UIKit

/// Library: tiles for Playlists, Albums, Artists, Songs, Downloaded and Favorites, each in the phone's saved order,
/// over the albums added last. Offline it shows the music on this iPhone instead, as the phone's Library does.
@MainActor
final class CarPlayLibraryTab: CarPlayTabContent {
    private let list: CarPlayList
    private weak var context: CarPlayContext?
    private var state: CarPlayTabState?
    private var onPhoneObservation: CarPlayObservation<CarPlayContext.OnPhoneKey?>?
    /// What the tab shows offline; its rows ask it for more.
    private var musicOnPhone: CarPlayPagedList<CarPlayPhoneAlbum>?
    private var renderID = UUID()
    /// The albums added last, and when they were asked for.
    private var added: [AlbumSummary] = []
    private var addedTask: Task<Void, Never>?
    private var addedAt: ContinuousClock.Instant?

    var template: CPListTemplate { list.template }

    init(context: CarPlayContext) {
        self.context = context
        list = CarPlayList(title: String(localized: "Library"), context: context)
        list.template.tabTitle = String(localized: "Library")
        list.template.tabImage = UIImage(systemName: "books.vertical")
    }

    func update(_ state: CarPlayTabState) {
        guard state != self.state else { return }
        let before = self.state
        self.state = state
        if before?.account.accountID != state.account.accountID { added = [] }
        if before?.account != state.account {
            onPhoneObservation?.cancel()
            musicOnPhone = nil
            renderID = UUID()
            if state.account.isOffline { followMusicOnPhone() } else { showCategories() }
        }
        addedAt = nil
        loadAdded()
    }

    func didSelect() { loadAdded() }

    private func showCategories() {
        guard let context else { return }
        var rows = [
            context.tiles(
                nil,
                CarPlayLibraryCategory.allCases.map { category in
                    CarPlayEntry(
                        title: Self.title(category), image: .category(Self.symbol(category), Self.color(category))
                    ) { [weak self] done in
                        guard let self else { return done() }
                        self.open(category, then: done)
                    }
                })
        ]
        if !added.isEmpty {
            rows.append(
                context.covers(
                    CarPlayHeading(title: String(localized: "Recently added")) { [weak context] done in
                        guard let context else { return done() }
                        context.openAlbums(sort: .recentlyAdded, title: String(localized: "Recently added"), then: done)
                    }, added.map { context.albumEntry($0) }))
        }
        list.show([CarPlayListSection(rows: rows)], version: AnyHashable(added), ifEmpty: CarPlayMessage(.loading))
    }

    /// The albums added last: those kept from the last time at once, then the server's, once a minute at most.
    private func loadAdded() {
        guard let context, let state, !state.account.isOffline,
            addedAt.map({ $0.duration(to: .now) > .seconds(60) }) ?? true
        else { return }
        addedTask?.cancel()
        let source = context.source
        addedTask = Task { [weak self] in
            let count = CarPlayContext.coversInRow
            if self?.added.isEmpty == true,
                let kept = await ScreenResponseCache.loadPage(
                    AlbumSummary.self, accountID: source.accountID,
                    key: CarPlayContext.albumsKey(.recentlyAdded))
            {
                guard !Task.isCancelled else { return }
                self?.showAdded(Array(kept.items.prefix(count)))
            }
            guard let library = context.library,
                let page = try? await library.albums(sort: .recentlyAdded, startIndex: 0, limit: count),
                !Task.isCancelled, source == context.source
            else { return }
            self?.addedAt = .now
            self?.showAdded(page.albums)
        }
    }

    private func showAdded(_ albums: [AlbumSummary]) {
        guard state?.account.isOffline == false, albums != added else { return }
        added = albums
        showCategories()
    }

    private func followMusicOnPhone() {
        list.showEmpty(.loading)
        onPhoneObservation = CarPlayObservation({ [weak context] in context?.onPhoneKey }) { [weak self] _ in
            guard let self else { return }
            let id = UUID()
            self.renderID = id
            Task {
                guard let context = self.context else { return }
                let page = await context.musicOnPhone(title: Self.title(.downloaded), in: self.list) {
                    self.renderID == id
                }
                if let page { self.musicOnPhone = page }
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
                let page = await context.musicOnPhone(title: Self.title(category))
                guard let page, context.isStillWanted(opening) else { return done() }
                context.push(page.list.template, owner: page, then: done)
            }
            return
        }
        guard context.library != nil else {
            done()
            return context.showStillLooking()
        }
        let source = context.source
        let library: @MainActor () throws -> any MusicLibraryClient = { [weak context] in
            guard let context else { throw CancellationError() }
            return try context.library(for: source)
        }
        let defaults = UserDefaults.standard
        switch category {
        case .playlists:
            openPlaylists(opening, then: done)
        case .albums:
            // The phone's saved sort, so the car lists albums in the same order.
            let sort = defaults.string(forKey: "library.albums.sort").flatMap(AlbumSort.init) ?? .recentlyAdded
            context.openAlbums(sort: sort, title: Self.title(category), then: done)
        case .artists:
            let sort = defaults.string(forKey: "library.artists.sort").flatMap(ArtistSort.init) ?? .name
            context.openPaged(
                title: Self.title(category), cacheKey: "artists:\(sort.rawValue)",
                empty: CarPlayMessage(String(localized: "No artists")),
                fetch: { start, limit in
                    let page = try await library().artists(sort: sort, startIndex: start, limit: limit)
                    return (page.artists, page.total)
                },
                makeRow: { context, artist, _, _ in context.row(context.artistEntry(artist)) }, then: done
            )
        case .songs:
            let sort = defaults.string(forKey: "library.songs.sort").flatMap(SongSort.init) ?? .title
            context.openPaged(
                title: Self.title(category), cacheKey: "songs:\(sort.rawValue)",
                empty: CarPlayMessage(String(localized: "No songs")),
                fetch: { start, limit in
                    let page = try await library().songs(sort: sort, startIndex: start, limit: limit)
                    return (page.songs, page.total)
                },
                makeRow: { context, song, index, list in
                    context.row(
                        context.songEntry(song.track) { [weak context, weak list] in
                            guard let list else { return }
                            let next = list.nextStart
                            context?.playSongs(
                                list.items, from: index - list.base, nextStartIndex: next, total: list.total ?? next,
                                sort: sort, source: source
                            )
                        })
                },
                then: done
            )
        case .favorites:
            context.openFavorites(opening, then: done)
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
                return context.showFailure(String(localized: "Couldn't load playlists. Try again."))
            }
            let pins = context.accounts.musicFeatures.showsPlaylistPins ? (context.runtime.pins?.playlists ?? []) : []
            let pinned = Array(
                pins.map { context.row(context.playlistEntry($0)) }.prefix(max(0, context.maximumItemCount / 2)))
            let page = CarPlayPagedList(
                title: Self.title(.playlists), context: context, items: playlists,
                header: pinned.isEmpty ? nil : String(localized: "Playlists"),
                leading: [CarPlayListSection(header: String(localized: "Pinned"), rows: pinned)],
                empty: CarPlayMessage(String(localized: "No playlists")), fetch: nil
            ) { context, playlist, _, _ in context.row(context.playlistEntry(playlist)) }
            context.push(page.list.template, owner: page, then: done)
            guard cached != nil else {
                return await ScreenResponseCache.save(playlists, accountID: source.accountID, key: "playlists")
            }
            guard let fresh = try? await library.playlists(), source == context.source, fresh != cached else { return }
            page.replace(fresh)
            await ScreenResponseCache.save(fresh, accountID: source.accountID, key: "playlists")
        }
    }

    private static func title(_ category: CarPlayLibraryCategory) -> String {
        switch category {
        case .playlists: String(localized: "Playlists", comment: "Browse or filter label.")
        case .albums: String(localized: "Albums", comment: "Browse or filter label.")
        case .artists: String(localized: "Artists", comment: "Browse or filter label.")
        case .songs: String(localized: "Songs", comment: "Browse or filter label.")
        case .downloaded: String(localized: "Downloaded", comment: "CarPlay library page of music on this iPhone.")
        case .favorites: String(localized: "Favorites")
        }
    }

    private static func symbol(_ category: CarPlayLibraryCategory) -> String {
        switch category {
        case .playlists: "music.note.list"
        case .albums: "square.stack"
        case .artists: "person.2.fill"
        case .songs: "music.note"
        case .downloaded: "arrow.down.circle.fill"
        case .favorites: "star.fill"
        }
    }

    private static func color(_ category: CarPlayLibraryCategory) -> UIColor {
        switch category {
        case .playlists: UIColor(red: 0.49, green: 0.36, blue: 1, alpha: 1)
        case .albums: UIColor(red: 1, green: 0.35, blue: 0.37, alpha: 1)
        case .artists: UIColor(red: 1, green: 0.62, blue: 0.04, alpha: 1)
        case .songs: UIColor(red: 0.19, green: 0.69, blue: 0.78, alpha: 1)
        case .downloaded: UIColor(red: 0.2, green: 0.78, blue: 0.35, alpha: 1)
        case .favorites: UIColor(red: 0.95, green: 0.72, blue: 0, alpha: 1)
        }
    }
}
