import CarPlay
import CarPlayContent
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import UIKit

/// What every car tab and page shares: the headless session, navigation, playback and artwork.
@MainActor
final class CarPlayContext: NSObject, CPInterfaceControllerDelegate {
    let interface: CPInterfaceController
    let accounts: AccountManager
    let player: PlayerController
    let artwork: CarPlayArtwork
    let playingRows = CarPlayPlayingRows()
    private struct Page {
        let template: CPTemplate
        let owner: AnyObject
        var hasAppeared = false
    }

    /// The row tapped last, and what was on screen then.
    struct Opening {
        fileprivate let id = UUID()
        fileprivate let moves: Int
        fileprivate let page: CPTemplate?
        fileprivate let tab: CPTemplate?
    }

    /// Says when the car starts or ends limiting lists, as many do between standing and driving.
    private var session: CPSessionConfiguration?
    private let pagedLists = NSHashTable<AnyObject>.weakObjects()
    private var latestOpening: UUID?
    /// Counts the pages and tabs that have come on screen.
    private var moves = 0
    private var pages: [Page] = []
    private var onPhoneCache: (key: OnPhoneKey, library: OfflineHomeLibrary)?
    private var playingObservation: CarPlayObservation<CarPlayNowPlaying>?
    private var failureObservation: CarPlayObservation<PlayerController.PlaybackFailure?>?

    init(interface: CPInterfaceController, accounts: AccountManager, player: PlayerController) {
        self.interface = interface
        self.accounts = accounts
        self.player = player
        let scale = interface.carTraitCollection.displayScale
        artwork = CarPlayArtwork(scale: scale > 0 ? scale : 2)
        super.init()
        interface.delegate = self
        session = CPSessionConfiguration(delegate: self)
        playingObservation = CarPlayObservation({ [unowned player] in
            CarPlayNowPlaying(trackID: player.currentTrack?.id, context: player.queue.context)
        }) { [weak self] nowPlaying in
            self?.playingRows.update(nowPlaying)
        }
        // A song that couldn't play just stopped in the car: the reason showed only on the phone. A skipped song says
        // nothing here, since the music goes on, and a failure from before the car was connected is old news.
        let earlier = player.playbackFailure?.id
        failureObservation = CarPlayObservation({ [weak player] in player?.playbackFailure }) { [weak self] failure in
            guard let failure, !failure.skipped, failure.id != earlier else { return }
            self?.showFailure(failure.message)
        }
    }

    /// Fits the list again whenever the car's limit changes.
    func followLimit(_ list: some CarPlayLimitedList) { pagedLists.add(list) }

    func stop() {
        session = nil
        playingObservation?.cancel()
        failureObservation?.cancel()
        artwork.stop()
        pages = []
    }

    var runtime: SongbirdIntentRuntime { .shared }
    /// The phone's offline rule, read from observable state so observers follow it. Offline mode remembered from
    /// the last launch counts before this account's download settings are read, as on the phone
    /// (`OfflinePages.isOffline`): a cold start in the car showed the online tabs and asked the server.
    var isOffline: Bool {
        let downloads = DownloadManager.shared
        if let accountID = accounts.currentAccountId, OfflineModeMemory.shared.isOn(for: accountID),
            !(downloads.accountId == accountID && OfflineModeMemory.shared.isConfirmed(for: accountID))
        {
            return true
        }
        return CarPlayLayout.isOffline(
            downloadsMatchAccount: downloads.accountId == accounts.currentAccountId,
            offlineMode: downloads.settings.offlineMode,
            // A Subsonic server that is gone is looked for with whole account checks, which say nothing new until
            // they end.
            isCheckingServer: accounts.currentServerKind != .subsonic && accounts.currentReachability == .checking,
            downloadsAreOffline: downloads.isOffline
        )
    }
    var connection: MusicAccountConnection? { accounts.currentMusicConnection }
    var library: (any MusicLibraryClient)? { connection.map { $0.musicLibrary } }
    /// The account's library where it answers now, for a list that asks for more later. One opened at home kept asking
    /// the home address once the car had left, and its More… failed for good.
    func library(for source: LibrarySourceID) throws -> any MusicLibraryClient {
        guard isCurrentAccount(source) else { throw CancellationError() }
        guard let library else { throw URLError(.notConnectedToInternet) }
        return library
    }
    var source: LibrarySourceID {
        LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection)
    }
    var maximumItemCount: Int {
        CarPlayPaging.itemLimit(
            maximumItemCount: Int(CPListTemplate.maximumItemCount),
            listsAreLimited: session?.limitedUserInterfaces.contains(.lists) == true)
    }
    var maximumSectionCount: Int { Int(CPListTemplate.maximumSectionCount) }

    // MARK: Navigation

    /// Called as a row that opens a page is tapped; `isStillWanted` asks about it once the page has loaded.
    func startOpening() -> Opening {
        let opening = Opening(moves: moves, page: interface.topTemplate, tab: selectedTab)
        latestOpening = opening.id
        return opening
    }

    /// Whether the driver is still where they tapped, with no other row tapped since. A server can take twenty
    /// seconds to answer; the page, or the message that it couldn't open, then came up over whatever they had gone
    /// on to.
    func isStillWanted(_ opening: Opening) -> Bool {
        guard isLatest(opening) else { return false }
        // Either is enough to stay: a page can be tapped before CarPlay has reported it on screen.
        return moves == opening.moves || (interface.topTemplate === opening.page && selectedTab === opening.tab)
    }

    func tabWasSelected() { moves += 1 }

    /// Whether no other row has been tapped since. Enough for a song, which was asked for wherever the driver is now.
    func isLatest(_ opening: Opening) -> Bool { latestOpening == opening.id }

    private var selectedTab: CPTemplate? { (interface.rootTemplate as? CPTabBarTemplate)?.selectedTemplate }

    /// Pushes a page, keeping its controller alive while its template is in the car's stack.
    func push(_ template: CPTemplate, owner: AnyObject? = nil, then completion: (() -> Void)? = nil) {
        if let owner { pages.append(Page(template: template, owner: owner)) }
        makeRoom { [weak self] in
            guard let self else { return }
            self.interface.pushTemplate(template, animated: true) { [weak self] success, _ in
                if !success { self?.pages.removeAll { $0.template === template } }
                completion?()
            }
        }
    }

    /// Pushes a page over Now Playing, keeping Now Playing under it when the stack is already full: artists, an
    /// artist and an album fill it, and Up Next then did nothing.
    func pushOverNowPlaying(_ template: CPTemplate, owner: AnyObject) {
        let nowPlaying = CPNowPlayingTemplate.shared
        let stack = interface.templates
        guard interface.topTemplate === nowPlaying, stack.count >= CarPlayDepth.maximum,
            let index = CarPlayDepth.popIndex(depth: stack.count, adding: 2)
        else { return push(template, owner: owner) }
        interface.pop(to: stack[index], animated: false) { [weak self] _, _ in
            self?.interface.pushTemplate(nowPlaying, animated: false) { [weak self] _, _ in
                self?.push(template, owner: owner)
            }
        }
    }

    /// Drops the page on screen when CarPlay would refuse one more on top of it; Back then goes to the page before.
    private func makeRoom(then push: @escaping () -> Void) {
        let stack = interface.templates
        guard let index = CarPlayDepth.popIndex(depth: stack.count) else { return push() }
        interface.pop(to: stack[index], animated: false) { _, _ in push() }
    }

    /// Opens Now Playing after a list starts playback, as CarPlay's audio guidelines ask.
    func showNowPlaying() {
        let nowPlaying = CPNowPlayingTemplate.shared
        guard interface.topTemplate !== nowPlaying else { return }
        if interface.templates.contains(where: { $0 === nowPlaying }) {
            interface.pop(to: nowPlaying, animated: true) { _, _ in }
        } else {
            makeRoom { [weak self] in self?.interface.pushTemplate(nowPlaying, animated: true) { _, _ in } }
        }
    }

    func popToRoot() {
        guard interface.templates.count > 1 else { return }
        interface.popToRootTemplate(animated: false) { [weak self] _, _ in self?.prunePages(includingArriving: true) }
    }

    func showAlert(_ title: String) {
        // CarPlay presents one template at a time; the message already up is the one to answer.
        guard interface.presentedTemplate == nil else { return }
        let alert = CPAlertTemplate(
            titleVariants: [title],
            actions: [
                CPAlertAction(title: String(localized: "OK"), style: .cancel) { [weak self] _ in
                    self?.interface.dismissTemplate(animated: true) { _, _ in }
                }
            ])
        interface.presentTemplate(alert, animated: true) { _, _ in }
    }

    /// What is wrong with the account itself, when something is. The connection was blamed for a sign-in the server had
    /// ended, and no reception brings that back.
    var accountProblem: String? {
        switch accounts.currentIssue {
        case .signInExpired?: String(localized: "Your server signed you out")
        case .serverTooOld?: String(localized: "Your music server needs an update")
        case nil: nil
        }
    }

    /// Says that something couldn't be opened or played, or what is wrong with the account when that is why.
    func showFailure(_ title: String) {
        showAlert(accountProblem ?? title)
    }

    /// Before the first server check ends there is no server to ask, and a tap did nothing.
    func showStillLooking() {
        showAlert(String(localized: "Still looking for your music server. Try again in a moment."))
    }

    func templateDidAppear(_ aTemplate: CPTemplate, animated: Bool) {
        moves += 1
        for index in pages.indices where pages[index].template === aTemplate { pages[index].hasAppeared = true }
    }

    func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        prunePages()
    }

    /// Lets go of pages popped off the stack; a page still on its way in is kept unless the stack was reset.
    private func prunePages(includingArriving: Bool = false) {
        let stack = interface.templates
        pages.removeAll { page in
            (page.hasAppeared || includingArriving) && !stack.contains { $0 === page.template }
        }
    }

    // MARK: Playback

    /// Whether a page built for `source` still plays for the current account. The account decides, not the whole
    /// source: a page opened before the address changed (home Wi-Fi to the outside address) or the car went offline
    /// ignored every tap, with nothing said.
    func isCurrentAccount(_ source: LibrarySourceID) -> Bool {
        source.accountID != nil && source.accountID == accounts.currentAccountId
    }

    /// Offline, only the songs on this iPhone play, the tapped one keeping its place, as on the phone
    /// (`OfflinePages.onPhone`); nil after saying so when the tapped one isn't here.
    private func playableOffline(
        _ tracks: [PlayableTrack], startingAt index: Int?
    ) -> (tracks: [PlayableTrack], start: Int)? {
        guard isOffline else { return (tracks, index ?? 0) }
        guard let here = OfflinePages.onPhone(tracks, startingAt: index, accountID: accounts.currentAccountId) else {
            showAlert(String(localized: "This song isn't downloaded"))
            return nil
        }
        return (here.tracks, here.start ?? 0)
    }

    /// Plays a list's songs for the account it was built for, then shows Now Playing.
    func play(_ tracks: [PlayableTrack], startingAt index: Int, context: QueueContext?, source: LibrarySourceID) {
        guard isCurrentAccount(source), tracks.indices.contains(index),
            let playable = playableOffline(tracks, startingAt: index)
        else { return }
        player.play(playable.tracks, startingAt: playable.start, context: context)
        showNowPlaying()
    }

    /// A song picked out of search: it plays now and the queue stays, as on the phone (`PlayerController.playNow`).
    func playNow(_ track: PlayableTrack, context: QueueContext, source: LibrarySourceID) {
        guard isCurrentAccount(source), playableOffline([track], startingAt: 0) != nil else { return }
        player.playNow(track, context: context)
        showNowPlaying()
    }

    /// Plays a playlist from one of its loaded entries and loads the rest behind it, as the phone's playlist
    /// page does. `entries` start at `base` in the playlist, and the page after them at `nextStart`.
    func playPlaylist(
        id: String, title: String, entries: [PlaylistDetail.Entry], base: Int, nextStart: Int, total: Int,
        index: Int, source: LibrarySourceID
    ) {
        guard isCurrentAccount(source), entries.indices.contains(index - base) else { return }
        let context = QueueContext(kind: .playlist, id: id, title: title)
        // Offline the rest of the playlist can't be fetched: what is loaded and on the phone plays.
        guard !isOffline, let connection else {
            play(entries.map(\.song.track), startingAt: index - base, context: context, source: source)
            return
        }
        let requestToken = player.beginPlaybackRequest()
        player.play(entries.map(\.song.track), startingAt: index - base, context: context, requestToken: requestToken)
        let library = connection.musicLibrary
        let failure: @MainActor () -> Void = { [weak self] in
            guard let self, self.isCurrentAccount(source), self.player.playbackRequestToken == requestToken else {
                return
            }
            self.showFailure(String(localized: "Couldn't load all songs"))
        }
        if base == 0 {
            runtime.playbackCoordinator.continueLoading(
                library: library, playlistID: id, offset: nextStart, total: total,
                seen: Set(entries.map(\.id)), context: context, accounts: accounts, player: player,
                requestToken: requestToken, onFailure: failure
            )
        } else {
            runtime.playbackCoordinator.continueLoading(
                library: library, playlistID: id, offset: 0, total: total,
                skipping: base..<max(base, nextStart), seen: Set(entries.map(\.id)), context: context,
                accounts: accounts, player: player, requestToken: requestToken, onFailure: failure
            )
        }
        showNowPlaying()
    }

    /// Plays the song library from one song onward, as the phone's Songs page does.
    func playSongs(
        _ loaded: [LibraryTrack], from index: Int, nextStartIndex: Int, total: Int, sort: SongSort,
        source: LibrarySourceID
    ) {
        guard isCurrentAccount(source), loaded.indices.contains(index) else { return }
        let context = QueueContext(kind: .songs, id: UUID().uuidString, title: String(localized: "Songs"))
        guard !isOffline, let connection else {
            play(loaded.map(\.track), startingAt: index, context: context, source: source)
            return
        }
        let requestToken = player.beginPlaybackRequest()
        player.play([loaded[index].track], context: context, requestToken: requestToken)
        player.appendToContext(loaded.dropFirst(index + 1).map(\.track))
        runtime.playbackCoordinator.continueLoading(
            library: connection.musicLibrary, sort: sort, offset: nextStartIndex, total: total,
            seen: Set(loaded.map(\.id)), context: context, accounts: accounts, player: player,
            requestToken: requestToken
        ) { [weak self] in
            guard let self, self.isCurrentAccount(source), self.player.playbackRequestToken == requestToken else {
                return
            }
            self.showFailure(String(localized: "Couldn't load all songs"))
        }
        showNowPlaying()
    }

    // MARK: Downloads

    /// What the lists of music on this iPhone are made from; read in an observation, it is followed.
    struct OnPhoneKey: Equatable {
        let revision: UUID
        let collections: [String]
        let isOffline: Bool
    }

    var onPhoneKey: OnPhoneKey {
        OnPhoneKey(
            revision: OnPhoneLibrary.shared.revision(accountID: accounts.currentAccountId),
            collections: DownloadManager.shared.collections.map(\.id), isOffline: isOffline
        )
    }

    /// The current account's albums on this iPhone, grouped off the main actor once per change. Offline the songs
    /// kept from listening count as much as downloads, as on the phone's lists: they play, and the car said
    /// "Nothing downloaded yet" over them.
    func libraryOnPhone() async -> OfflineHomeLibrary {
        let key = onPhoneKey
        if let onPhoneCache, onPhoneCache.key == key { return onPhoneCache.library }
        let downloads = DownloadManager.shared
        let accountID = accounts.currentAccountId
        let tracks =
            if key.isOffline {
                OnPhoneLibrary.shared.tracks(accountID: accountID)
            } else {
                downloads.accountId == accountID ? downloads.downloadedItems.map(\.track) : []
            }
        let library = await Task.detached(priority: .userInitiated) { OfflineHomeLibrary(tracks: tracks) }.value
        if onPhoneKey == key { onPhoneCache = (key, library) }
        return library
    }

    /// Downloaded playlists and mixes with at least one song in `library`, as offline Home lists them.
    func downloadedPlaylists(in library: OfflineHomeLibrary) -> [DownloadCollection] {
        let downloads = DownloadManager.shared
        guard downloads.accountId == accounts.currentAccountId else { return [] }
        return downloads.collections.filter { $0.kind == .playlist && library.containsDownloadedItem(in: $0) }
    }
}

/// Follows a few observable fields outside SwiftUI: reads them, re-arms on every change, and reports only
/// real changes. Changes made in one turn of the main actor arrive together, as one report.
@MainActor
final class CarPlayObservation<Value: Equatable & Sendable> {
    private let read: @MainActor () -> Value
    private let changed: @MainActor (Value) -> Void
    private var last: Value?
    private var isCancelled = false

    init(_ read: @escaping @MainActor () -> Value, changed: @escaping @MainActor (Value) -> Void) {
        self.read = read
        self.changed = changed
        observe()
    }

    func cancel() { isCancelled = true }

    private func observe() {
        guard !isCancelled else { return }
        let value = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        guard value != last else { return }
        last = value
        changed(value)
    }
}

/// A list that ends in More… before the car cuts it off.
@MainActor
protocol CarPlayLimitedList: AnyObject {
    func limitChanged()
}

extension CarPlayContext: CPSessionConfigurationDelegate {
    func sessionConfiguration(
        _ sessionConfiguration: CPSessionConfiguration,
        limitedUserInterfacesChanged limitedUserInterfaces: CPLimitableUserInterface
    ) {
        for case let list as any CarPlayLimitedList in pagedLists.allObjects { list.limitChanged() }
    }
}

/// A row and what it plays, for the playing indicator, and the covers it shows.
struct CarPlayRow {
    let item: CPListItem
    let key: CarPlayItemKey?
    let artwork: [URL]
    let mixArtwork: CarPlayMixArtwork?
}

struct CarPlayListSection {
    var header: String?
    var rows: [CarPlayRow]
}

enum CarPlayRowImage {
    case none
    case symbol(String)
    case pastSearch
    case artwork([URL])
    case mix(AllstarrMix)
}

extension CarPlayContext {
    /// A list row. `action` receives the row's completion; until it's called CarPlay shows a spinner on the row.
    func row(
        _ text: String, detail: String? = nil, image: CarPlayRowImage = .none, key: CarPlayItemKey? = nil,
        opens: Bool = false, isEnabled: Bool = true,
        action: @escaping @MainActor (_ done: @escaping () -> Void) -> Void
    ) -> CarPlayRow {
        var loads: [URL] = []
        var mixArtwork: CarPlayMixArtwork?
        let picture: UIImage?
        switch image {
        case .none:
            picture = nil
        case .symbol(let name):
            picture = UIImage(systemName: name)
        case .pastSearch:
            picture = artwork.searchTile
        case .artwork(let covers):
            // A cover already decoded shows at once, so rows rebuilt by a refresh don't flicker.
            if let cached = artwork.cachedImage(for: covers) {
                picture = cached
            } else {
                picture = artwork.placeholder
                loads = covers
            }
        case .mix(let summary):
            if let connection = connection?.jellyfin, connection.isAllstarr {
                let request = MixArtworkRequest(
                    source: ForYouSourceID(
                        accountID: accounts.currentAccountId, connection: connection,
                        capabilities: accounts.currentCapabilities
                    ),
                    summary: summary
                )
                if let cached = artwork.cachedImage(for: request) {
                    picture = cached
                } else {
                    picture = artwork.placeholder
                    mixArtwork = CarPlayMixArtwork(request: request, connection: connection)
                }
            } else {
                picture = artwork.placeholder
            }
        }
        let item = CPListItem(
            text: text, detailText: detail, image: picture, accessoryImage: nil,
            accessoryType: opens ? .disclosureIndicator : .none
        )
        item.playingIndicatorLocation = .trailing
        item.isEnabled = isEnabled
        item.handler = { _, completion in action(completion) }
        return CarPlayRow(item: item, key: key, artwork: loads, mixArtwork: mixArtwork)
    }

    /// The last row of a list cut off by the car's limit or still paging.
    func moreRow(action: @escaping @MainActor (_ done: @escaping () -> Void) -> Void) -> CarPlayRow {
        row(
            String(localized: "More…", comment: "Last row of a long CarPlay list; shows the next songs or albums."),
            opens: true, action: action)
    }
}

/// A list template that updates its sections in place, skips updates that change nothing, and shows a
/// message instead of a blank list.
@MainActor
final class CarPlayList {
    let template: CPListTemplate
    private weak var context: CarPlayContext?
    private var version: AnyHashable?

    init(title: String?, context: CarPlayContext, asksSiri: Bool = false) {
        template = CPListTemplate(title: title, sections: [])
        self.context = context
        // The root lists offer Ask Siri; the media intents are handled elsewhere.
        if asksSiri {
            template.assistantCellConfiguration = CPAssistantCellConfiguration(
                position: .top, visibility: .always, assistantAction: .playMedia
            )
        }
        showEmpty(.loading)
    }

    /// Whether the list already shows the rows `version` names, so they needn't be built again.
    func isShowing(_ version: AnyHashable) -> Bool { self.version == version }

    /// Replaces the rows in place; passing the same `version` as last time changes nothing.
    func show(_ sections: [CarPlayListSection], version: AnyHashable? = nil, ifEmpty empty: CarPlayMessage) {
        if let version, version == self.version { return }
        let visible = sections.filter { !$0.rows.isEmpty }
        guard !visible.isEmpty else {
            showMessage(empty.title, subtitle: empty.subtitle)
            return
        }
        self.version = version
        template.showsSpinnerWhileEmpty = false
        template.updateSections(
            visible.map {
                CPListSection(items: $0.rows.map(\.item), header: $0.header, sectionIndexTitle: nil)
            })
        context?.playingRows.register(visible.map(\.rows), for: template)
        context?.artwork.load(visible.flatMap(\.rows))
    }

    func showEmpty(_ state: CarPlayEmptyState) {
        if state == .failed, let problem = context?.accountProblem {
            return showMessage(problem, subtitle: String(localized: "Music on this iPhone still plays."))
        }
        let message = CarPlayMessage(state)
        showMessage(message.title, subtitle: message.subtitle, isLoading: state == .loading)
    }

    func showMessage(_ title: String, subtitle: String? = nil, isLoading: Bool = false) {
        version = nil
        template.emptyViewTitleVariants = [title]
        template.emptyViewSubtitleVariants = subtitle.map { [$0] } ?? []
        template.showsSpinnerWhileEmpty = isLoading
        if template.itemCount > 0 || template.sectionCount > 0 { template.updateSections([]) }
    }
}

/// The words for each empty list.
struct CarPlayMessage {
    let title: String
    let subtitle: String?

    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    init(_ state: CarPlayEmptyState) {
        switch state {
        case .loading:
            title = String(localized: "Loading…")
            subtitle = nil
        case .failed:
            title = String(localized: "Couldn't load")
            subtitle = String(localized: "Check your connection and try again.")
        case .nothingPlayed:
            title = String(localized: "Play something and it'll show up here")
            subtitle = nil
        case .nothingDownloaded:
            title = String(localized: "Nothing downloaded yet")
            subtitle = String(localized: "Downloaded albums and playlists appear here.")
        case .offline:
            title = String(localized: "You're offline")
            subtitle = String(localized: "This needs a connection to your music server.")
        }
    }
}

extension String {
    /// Section headers in the car's style.
    var carPlayHeader: String { uppercased(with: .current) }
}
