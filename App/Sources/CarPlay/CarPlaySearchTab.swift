import CarPlay
import CarPlayContent
import PlaybackEngine
import ServerKit
import SongbirdModels
import UIKit

/// Search (a provisional default): CarPlay audio apps can't show a keyboard, so this lists the
/// phone's recent searches. A recent query opens its songs, albums and artists; any other recent opens or
/// plays what it names. Kept to this file and one tab entry so it can be dropped in one small change.
@MainActor
final class CarPlaySearchTab: CarPlayTabContent {
    private let list: CarPlayList
    private weak var context: CarPlayContext?
    private var state: CarPlayTabState?
    private var recentJSON: String?

    var template: CPListTemplate { list.template }

    init(context: CarPlayContext) {
        self.context = context
        list = CarPlayList(title: String(localized: "Search"), context: context, asksSiri: true)
        list.template.tabTitle = String(localized: "Search")
        list.template.tabImage = UIImage(systemName: "magnifyingglass")
    }

    func update(_ state: CarPlayTabState) {
        guard state != self.state else { return }
        self.state = state
        recentJSON = nil
        showRecents()
    }

    /// The phone may have searched since; recents are re-read whenever the tab opens.
    func didSelect() { showRecents() }

    private func showRecents() {
        guard let context, let state else { return }
        // Offline the recents stay: a query searches the songs on this iPhone, as the phone's Search does, and
        // albums and playlists open from what was kept.
        // The phone's Search tab keeps them per account (SearchView).
        let key = "search.recent.\(state.account.accountID?.uuidString ?? "none")"
        let json = UserDefaults.standard.string(forKey: key) ?? "[]"
        guard json != recentJSON else { return }
        recentJSON = json
        let rows = SearchRecent.decode(json).prefix(context.maximumItemCount).map { recentRow($0, context: context) }
        list.show(
            [CarPlayListSection(header: String(localized: "Recent searches").carPlayHeader, rows: Array(rows))],
            ifEmpty: CarPlayMessage(
                String(localized: "No recent searches"),
                subtitle: String(localized: "Your searches appear here.")
            ))
    }

    private func recentRow(_ recent: SearchRecent, context: CarPlayContext) -> CarPlayRow {
        let key: CarPlayItemKey? =
            switch recent.kind {
            case .query: nil
            case .song: .song(recent.id)
            case .album: .collection(.album, recent.id)
            case .artist: .collection(.artist, recent.id)
            case .playlist: .collection(.playlist, recent.id)
            }
        let image: CarPlayRowImage =
            recent.kind == .query
            ? .symbol("magnifyingglass", besideCovers: true) : .artwork([recent.artworkURL].compactMap { $0 })
        return context.row(
            recent.displayTitle, detail: recent.displaySubtitle, image: image, key: key, opens: recent.kind != .song
        ) { [weak self] done in
            guard let self else { return done() }
            self.open(recent, then: done)
        }
    }

    private func open(_ recent: SearchRecent, then done: @escaping () -> Void) {
        guard let context else { return done() }
        switch recent.hit {
        case nil: search(recent.title, then: done)
        case .album(let album)?: context.openAlbum(id: album.id, title: album.title, then: done)
        case .artist(let artist)?: context.openArtist(id: artist.id, name: artist.name, then: done)
        case .playlist(let playlist)?: context.openPlaylist(playlist, then: done)
        case .song?: playSong(recent, then: done)
        }
    }

    /// A recent song plays on its own, as the phone's recents do.
    private func playSong(_ recent: SearchRecent, then done: @escaping () -> Void) {
        guard let context else { return done() }
        if context.isOffline {
            defer { done() }
            guard
                let track = OnPhoneLibrary.shared.tracks(accountID: context.accounts.currentAccountId)
                    .first(where: { $0.id == recent.id })
            else {
                return context.showAlert(String(localized: "This song isn't downloaded"))
            }
            return context.playNow(
                track, context: QueueContext(kind: .search, title: recent.title), source: context.source)
        }
        guard let library = context.library else {
            done()
            return context.showStillLooking()
        }
        let source = context.source
        let opening = context.startOpening()
        let request = context.player.playbackRequestToken
        Task {
            defer { done() }
            let song = try? await library.songDetail(id: recent.id).song
            // Something else picked while this one was looked up is what plays.
            guard context.isLatest(opening), context.player.playbackRequestToken == request else { return }
            guard let song else {
                return context.showFailure(String(localized: "Couldn't play this song. Try again."))
            }
            context.playNow(song.track, context: QueueContext(kind: .search, title: recent.title), source: source)
        }
    }

    private func search(_ query: String, then done: @escaping () -> Void) {
        guard let context else { return done() }
        let source = context.source
        if context.isOffline {
            let results = OnPhoneSearch.results(
                for: query, in: OnPhoneLibrary.shared.listedTracks(accountID: context.accounts.currentAccountId)
            )
            let page = CarPlayList(title: query, context: context)
            page.show(
                Self.sections(for: results, query: query, source: source, context: context),
                ifEmpty: CarPlayMessage(
                    String(localized: "No results"),
                    subtitle: String(localized: "Nothing on this iPhone matches “\(query)”.")
                ))
            return context.push(page.template, owner: page, then: done)
        }
        guard let library = context.library else {
            done()
            return context.showStillLooking()
        }
        let opening = context.startOpening()
        Task {
            let results = try? await library.search(query, limit: 40)
            guard context.isStillWanted(opening) else { return done() }
            guard let results else {
                done()
                return context.showFailure(String(localized: "Couldn't search. Check your connection and try again."))
            }
            guard context.isCurrentAccount(source) else { return done() }
            let page = CarPlayList(title: query, context: context)
            let sections = Self.sections(for: results, query: query, source: source, context: context)
            page.show(
                sections,
                ifEmpty: CarPlayMessage(
                    String(localized: "No results"),
                    subtitle: String(localized: "Nothing in your library matches “\(query)”.")
                ))
            context.push(page.template, owner: page, then: done)
        }
    }

    /// A query's songs, albums and artists; a song plays now and the queue stays, as on the phone.
    private static func sections(
        for results: SearchResults, query: String, source: LibrarySourceID, context: CarPlayContext
    ) -> [CarPlayListSection] {
        let searchContext = QueueContext(kind: .search, title: query)
        return CarPlaySearch.sections(
            results, maximumItemCount: context.maximumItemCount, maximumSectionCount: context.maximumSectionCount
        ).map { section in
            CarPlayListSection(
                header: header(section.kind),
                rows: section.hits.compactMap { hit -> CarPlayRow? in
                    switch hit {
                    case .song(let song):
                        context.songRow(song.track) { [weak context] in
                            context?.playNow(song.track, context: searchContext, source: source)
                        }
                    case .album(let album): context.albumRow(album)
                    case .artist(let artist): context.artistRow(artist)
                    case .playlist: nil
                    }
                })
        }
    }

    private static func header(_ kind: CarPlaySearchSection.Kind) -> String {
        switch kind {
        case .songs: String(localized: "Songs", comment: "Browse or filter label.").carPlayHeader
        case .albums: String(localized: "Albums", comment: "Browse or filter label.").carPlayHeader
        case .artists: String(localized: "Artists", comment: "Browse or filter label.").carPlayHeader
        }
    }
}
