import CarPlay
import CarPlayContent
import Player
import ServerKit
import SongbirdModels
import UIKit

/// What a tab reloads for: the account and its troubles, its server address and allstarr features, and offline.
struct CarPlayTabState: Equatable {
    let account: CarPlayAccountState
    let source: LibrarySourceID
    let address: URL?
    let capabilities: AllstarrCapabilities?
    let musicCapabilities: MusicServerCapabilities?
    /// What is wrong with the account, which a tab that couldn't load names; its end is a reason to load again.
    let issue: AccountIssue?
}

@MainActor
protocol CarPlayTabContent: AnyObject {
    var template: CPListTemplate { get }
    /// Shows the account's content; an unchanged state changes nothing.
    func update(_ state: CarPlayTabState)
    /// The listener opened this tab.
    func didSelect()
}

/// Home: what was played last as small tiles, then Made for you, Recently added and Most played as covers, from the
/// phone's own Home loaders and snapshots. A heading opens the whole list. Offline, the phone's offline Home:
/// downloaded mixes and albums.
@MainActor
final class CarPlayHomeTab: CarPlayTabContent {
    private struct Rows: Hashable {
        var storedMixes: [HomeStoredMix]?
        var mixes: [Mix]
        var recent: [JumpBackInItem]
        var recentSongs: [RecentPlay]?
        var addedAlbums: [AlbumSummary]
        var playedAlbums: [AlbumSummary]
    }

    private struct Display: Equatable {
        var rows: Rows
        var isLoading: Bool
        var hasError: Bool
    }

    /// Two beside each other in two lines, so the first covers are on screen with them.
    private static let recentTiles = 4

    private let list: CarPlayList
    private weak var context: CarPlayContext?
    private let model = HomeModel(isForCar: true)
    private var state: CarPlayTabState?
    private var observation: CarPlayObservation<Display>?
    private var onPhoneObservation: CarPlayObservation<CarPlayContext.OnPhoneKey?>?
    /// What the tab shows offline; its rows ask it for more.
    private var musicOnPhone: CarPlayPagedList<CarPlayPhoneAlbum>?
    private var loadTask: Task<Void, Never>?
    private var renderID = UUID()
    private lazy var retry = CarPlayRetry { [weak self] in await self?.model.refresh() }

    var template: CPListTemplate { list.template }

    init(context: CarPlayContext) {
        self.context = context
        list = CarPlayList(title: String(localized: "Home"), context: context)
        list.template.tabTitle = String(localized: "Home")
        list.template.tabImage = UIImage(systemName: "house")
    }

    func update(_ state: CarPlayTabState) {
        guard state != self.state else { return }
        self.state = state
        observation?.cancel()
        onPhoneObservation?.cancel()
        musicOnPhone = nil
        loadTask?.cancel()
        retry.stop()
        renderID = UUID()
        if state.account.isOffline { followMusicOnPhone() } else { followHome() }
    }

    func didSelect() {
        // Home's own throttle skips a reload within a minute of the last one.
        if state?.account.isOffline == false { load() }
    }

    private func followHome() {
        load()
        let model = model
        observation = CarPlayObservation({
            Display(
                rows: Rows(
                    storedMixes: model.source?.supportsMixes == true
                        ? model.storedMixes.map { mixes in
                            // The phone's order; this tab has no New releases row, so Just Dropped stays.
                            MixPresentation.madeForYou(
                                mixes.filter { HomeFormatting.showsStoredMix($0.summary) }, showsNewReleases: false
                            ) { $0.summary }
                        } : nil,
                    mixes: model.source?.musicCapabilities.mixes == true ? model.feed?.madeForYou ?? [] : [],
                    recent: model.source?.musicCapabilities.jumpBackIn == true ? model.feed?.jumpBackIn ?? [] : [],
                    recentSongs: model.source?.supportsHistory == true ? model.feed?.recentlyPlayed ?? [] : nil,
                    addedAlbums: model.feed?.albums.recentlyAdded ?? [],
                    playedAlbums: model.feed?.albums.mostPlayed ?? []
                ),
                isLoading: model.isLoading, hasError: model.hasError
            )
        }) { [weak self] display in
            self?.render(display)
        }
    }

    private func load() {
        guard let context else { return }
        let accounts = context.accounts
        loadTask?.cancel()
        loadTask = Task { [model] in
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled else { return }
            let connection = accounts.currentMusicConnection
            let capabilities = accounts.currentCapabilities
            await model.load(
                musicConnection: connection,
                source: HomeSourceID(
                    accountID: accounts.currentAccountId, musicConnection: connection, capabilities: capabilities,
                    musicCapabilities: accounts.currentMusicCapabilities
                ),
                capabilities: capabilities
            )
        }
    }

    private func render(_ display: Display) {
        guard let context else { return }
        let content = CarPlayHomeContent(
            mixes: display.rows.storedMixes?.count ?? display.rows.mixes.count,
            recentlyPlayed: display.rows.recentSongs?.count ?? display.rows.recent.count,
            recentlyAdded: display.rows.addedAlbums.count, mostPlayed: display.rows.playedAlbums.count,
            isLoading: display.isLoading, hasError: display.hasError
        )
        if let empty = CarPlayLayout.homeEmptyState(content, isOffline: false) {
            if empty == .loading, retry.isNeeded { return }
            // An account the server refuses isn't asked about again and again; its tabs load once it is put right.
            if empty == .failed, context.accountProblem == nil { retry.start() } else { retry.stop() }
            list.showEmpty(empty)
            return
        }
        retry.stop()
        // Loading finishing with the same rows changes nothing on screen.
        guard !list.isShowing(display.rows) else { return }
        let rows = display.rows
        let shelves = CarPlayLayout.homeSections(content, isOffline: false).compactMap { section -> CarPlayRow? in
            switch section {
            case .recentlyPlayed:
                recentRow(rows, context: context)
            case .madeForYou:
                rows.storedMixes.map { mixes in
                    context.shelf(String(localized: "Made for you"), mixes) { [weak self] _, mix in
                        self?.entry(for: mix) ?? CarPlayEntry(title: mix.summary.name) { $0() }
                    }
                } ?? context.shelf(String(localized: "Made for you"), rows.mixes) { $0.mixEntry($1) }
            case .recentlyAdded:
                context.covers(
                    CarPlayHeading(title: String(localized: "Recently added")) { [weak context] done in
                        guard let context else { return done() }
                        context.openAlbums(sort: .recentlyAdded, title: String(localized: "Recently added"), then: done)
                    }, rows.addedAlbums.map { context.albumEntry($0) })
            case .mostPlayed:
                context.covers(
                    CarPlayHeading(title: String(localized: "Most played")) { [weak context] done in
                        guard let context else { return done() }
                        context.openAlbums(sort: .mostPlayed, title: String(localized: "Most played"), then: done)
                    }, rows.playedAlbums.map { context.albumEntry($0) })
            case .downloadedMixes, .downloadedAlbums:
                nil
            }
        }
        list.show([CarPlayListSection(rows: shelves)], version: rows, ifEmpty: CarPlayMessage(.nothingPlayed))
    }

    /// The last things played, with nothing but a picture and a name: they are known by sight.
    private func recentRow(_ rows: Rows, context: CarPlayContext) -> CarPlayRow {
        let title = String(localized: "Recently played")
        let source = context.source
        guard let songs = rows.recentSongs else {
            return recentTiles(title, rows.recent, context: context) { $0.recentEntry($1) }
        }
        return recentTiles(title, songs, context: context) { context, recent in
            context.songEntry(recent.song.track) { [weak context] in
                context?.play([recent.song.track], startingAt: 0, context: nil, source: source)
            }
        }
    }

    private func recentTiles<Item: Identifiable & Equatable & Sendable>(
        _ title: String, _ items: [Item], context: CarPlayContext,
        entry: @escaping @MainActor (CarPlayContext, Item) -> CarPlayEntry
    ) -> CarPlayRow where Item.ID == String {
        context.tiles(
            CarPlayHeading(title: title) { [weak context] done in
                guard let context else { return done() }
                context.openList(title, items, entry: entry, then: done)
            },
            items.prefix(Self.recentTiles).map { item in
                var tile = entry(context, item)
                tile.detail = nil
                return tile
            })
    }

    /// An allstarr mix; one still being made shows why and can't be opened yet.
    private func entry(for mix: HomeStoredMix) -> CarPlayEntry {
        CarPlayEntry(
            title: mix.summary.name,
            detail: mix.isReady ? CarPlayContext.mixDetail(songs: mix.summary.itemCount) : mix.unavailableReason,
            image: .mix(mix.summary), key: .collection(.mix, mix.id), opens: true, isEnabled: mix.isReady
        ) { [weak self] done in
            guard let self else { return done() }
            self.open(mix, then: done)
        }
    }

    private func open(_ mix: HomeStoredMix, then done: @escaping () -> Void) {
        guard let opening = context?.startOpening() else { return done() }
        Task {
            do {
                let opened = try await model.openMix(mix)
                guard let opened, let context, context.isStillWanted(opening) else { return done() }
                context.openMix(opened, refreshes: true, then: done)
            } catch {
                done()
                guard !(error is CancellationError), let context, context.isStillWanted(opening) else { return }
                context.showFailure(String(localized: "Couldn't open this mix. Try again."))
            }
        }
    }

    private func followMusicOnPhone() {
        list.showEmpty(.loading)
        onPhoneObservation = CarPlayObservation({ [weak context] in context?.onPhoneKey }) { [weak self] _ in
            guard let self else { return }
            let id = UUID()
            self.renderID = id
            Task {
                guard let context = self.context else { return }
                let page = await context.musicOnPhone(
                    title: String(localized: "On this iPhone"), in: self.list
                ) { self.renderID == id }
                if let page { self.musicOnPhone = page }
            }
        }
    }
}

extension CarPlayContext {
    /// Something played lately (the phone's Jump back in), with what it is under its name.
    fileprivate func recentEntry(_ item: JumpBackInItem) -> CarPlayEntry {
        switch item {
        case .album(let album, _):
            albumEntry(album)
        case .playlist(let playlist, _):
            playlistEntry(
                playlist, detail: String(localized: "Playlist · \(HomeFormatting.songCount(playlist.songCount))"))
        case .artist(let artist, _):
            artistEntry(artist, detail: String(localized: "Artist"))
        }
    }
}
