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

/// Home: Made for you, then Recently played, from the phone's
/// own Home loaders and snapshots. Offline, the phone's offline Home: downloaded mixes and albums.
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

    /// Rows of each album section: both fit in the twelve rows some cars stop at.
    private static let albumLimit = 6

    private let list: CarPlayList
    private weak var context: CarPlayContext?
    private let model = HomeModel()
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
        list = CarPlayList(title: String(localized: "Home"), context: context, asksSiri: true)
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
                    addedAlbums: Array((model.feed?.albums.recentlyAdded ?? []).prefix(Self.albumLimit)),
                    playedAlbums: Array((model.feed?.albums.mostPlayed ?? []).prefix(Self.albumLimit))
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
        let counts = CarPlayPaging.fit(
            [content.mixes, content.recentlyPlayed, content.recentlyAdded, content.mostPlayed],
            maximumItemCount: context.maximumItemCount, maximumSectionCount: context.maximumSectionCount
        )
        let mixes =
            display.rows.storedMixes.map { $0.prefix(counts[0]).map { storedMixRow($0, context: context) } }
            ?? display.rows.mixes.prefix(counts[0]).map(context.mixRow)
        let source = context.source
        let recent =
            display.rows.recentSongs.map { songs in
                songs.prefix(counts[1]).map { recent in
                    context.songRow(recent.song.track) { [weak context] in
                        context?.play([recent.song.track], startingAt: 0, context: nil, source: source)
                    }
                }
            } ?? display.rows.recent.prefix(counts[1]).map { recentRow($0, context: context) }
        list.show(
            [
                CarPlayListSection(header: String(localized: "Made for you").carPlayHeader, rows: mixes),
                CarPlayListSection(header: String(localized: "Recently played").carPlayHeader, rows: recent),
                CarPlayListSection(
                    header: String(localized: "Recently added").carPlayHeader,
                    rows: display.rows.addedAlbums.prefix(counts[2]).map { context.albumRow($0) }),
                CarPlayListSection(
                    header: String(localized: "Most played").carPlayHeader,
                    rows: display.rows.playedAlbums.prefix(counts[3]).map { context.albumRow($0) }),
            ], version: display.rows, ifEmpty: CarPlayMessage(.nothingPlayed))
    }

    /// An allstarr mix; one still being made shows why and can't be opened yet.
    private func storedMixRow(_ mix: HomeStoredMix, context: CarPlayContext) -> CarPlayRow {
        context.row(
            mix.summary.name,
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

    /// Recently played albums, playlists and artists, newest first (the phone's Jump back in).
    private func recentRow(_ item: JumpBackInItem, context: CarPlayContext) -> CarPlayRow {
        switch item {
        case .album(let album, _):
            return context.albumRow(album)
        case .playlist(let playlist, _):
            return context.row(
                playlist.name, detail: String(localized: "Playlist · \(HomeFormatting.songCount(playlist.songCount))"),
                image: .artwork([playlist.artworkURL].compactMap { $0 }),
                key: .collection(.playlist, playlist.id), opens: true
            ) { [weak context] done in
                guard let context else { return done() }
                context.openPlaylist(playlist, then: done)
            }
        case .artist(let artist, _):
            return context.row(
                MediaTitleFormatting.artist(artist.name), detail: String(localized: "Artist"),
                image: .artwork([artist.artworkURL].compactMap { $0 }),
                key: .collection(.artist, artist.id), opens: true
            ) { [weak context] done in
                guard let context else { return done() }
                context.openArtist(id: artist.id, name: artist.name, then: done)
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
