import CarPlay
import CarPlayContent
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels

/// An artist: Play and Shuffle, their top songs, then their albums, newest first.
@MainActor
final class CarPlayArtistPage {
    let list: CarPlayList
    private weak var context: CarPlayContext?
    private let top: CarPlayPageTop
    private let source: LibrarySourceID
    /// As many as the phone's page shows before "Top songs" is opened.
    private static let topSongs = 5

    init(_ detail: ArtistDetail, context: CarPlayContext, source: LibrarySourceID) {
        self.context = context
        self.source = source
        list = CarPlayList(title: MediaTitleFormatting.artist(detail.summary.name), context: context)
        top = CarPlayPageTop(Self.facts(of: detail), context: context)
        let artist = detail.summary
        top.play = { [weak context] shuffled in context?.playArtist(artist, shuffled: shuffled, source: source) }
        show(detail)
    }

    func show(_ detail: ArtistDetail) {
        guard let context else { return }
        guard !detail.topSongs.isEmpty || !detail.albums.isEmpty else {
            return list.showMessage(String(localized: "No albums by this artist"))
        }
        top.update(Self.facts(of: detail))
        top.attach(to: list.template)
        let source = source
        let artist = detail.summary
        let songs = detail.topSongs.map(\.track)
        let songContext = QueueContext(
            kind: .artist, id: artist.id,
            title: String(localized: "\(MediaTitleFormatting.artist(artist.name)) · Top songs"))
        var songRows = detail.topSongs.prefix(Self.topSongs).enumerated().map { index, song in
            context.row(
                context.songEntry(song.track, detail: song.track.album.map(MediaTitleFormatting.album)) {
                    [weak context] in
                    context?.play(songs, startingAt: index, context: songContext, source: source)
                })
        }
        if !songRows.isEmpty {
            songRows.append(
                context.moreRow { [weak context] done in
                    guard let context else { return done() }
                    context.openArtistSongs(artist, source: source, then: done)
                })
        }
        let isAllstarr = context.connection?.isAllstarr == true
        var sections = [
            CarPlayListSection(rows: top.rows),
            CarPlayListSection(header: String(localized: "Top songs"), rows: songRows),
        ]
        if !detail.albums.isEmpty {
            sections.append(
                CarPlayListSection(rows: [
                    context.shelf(String(localized: "Albums", comment: "Browse or filter label."), detail.albums) {
                        context, album in
                        context.albumEntry(album, detail: AlbumFormatting.shelfLine(album, isAllstarr: isAllstarr))
                    }
                ]))
        }
        list.show(sections, version: AnyHashable(detail), ifEmpty: CarPlayMessage(.nothingPlayed))
    }

    private static func facts(of artist: ArtistDetail) -> CarPlayPageTop.Facts {
        CarPlayPageTop.Facts(
            title: MediaTitleFormatting.artist(artist.summary.name),
            subtitle: artist.albums.isEmpty ? nil : AlbumFormatting.albumCount(artist.albums.count),
            covers: [artist.summary.artworkURL].compactMap { $0 })
    }
}

extension CarPlayContext {
    /// All of an artist's songs, a page at a time; tapping one plays them from it.
    func openArtistSongs(_ artist: ArtistSummary, source: LibrarySourceID, then done: @escaping () -> Void) {
        let page = CarPlayPagedList<LibraryTrack>(
            title: MediaTitleFormatting.artist(artist.name), context: self,
            empty: CarPlayMessage(String(localized: "No songs")),
            fetch: { [weak self] start, limit in
                guard let self else { throw CancellationError() }
                let page = try await self.library(for: source).artistSongs(
                    id: artist.id, startIndex: start, limit: limit)
                return (page.songs, page.total)
            }
        ) { context, song, index, list in
            context.row(
                context.songEntry(song.track, detail: song.track.album.map(MediaTitleFormatting.album)) {
                    [weak context, weak list] in
                    guard let list else { return }
                    context?.playArtist(
                        artist, songs: list.items.map(\.track), from: index - list.base, nextStart: list.nextStart,
                        total: list.total ?? list.nextStart, source: source)
                })
        }
        page.refresh()
        push(page.list.template, owner: page, then: done)
    }

    /// Plays an artist's songs from one of those loaded, and loads the rest behind it.
    func playArtist(
        _ artist: ArtistSummary, songs: [PlayableTrack], from index: Int?, nextStart: Int, total: Int,
        source: LibrarySourceID
    ) {
        guard isCurrentAccount(source), !songs.isEmpty else { return }
        let context = QueueContext(kind: .artist, id: artist.id, title: artist.name)
        guard !isOffline, let library else {
            return playAll(songs, from: index, shuffled: index == nil, context: context, source: source)
        }
        let requestToken = player.beginPlaybackRequest()
        player.play(songs, startingAt: index, context: context, shuffle: index == nil, requestToken: requestToken)
        runtime.playbackCoordinator.continueLoading(
            library: library, artistID: artist.id, offset: nextStart, total: total, seen: Set(songs.map(\.id)),
            context: context, accounts: accounts, player: player, requestToken: requestToken
        ) { [weak self] in
            guard let self, self.isCurrentAccount(source), self.player.playbackRequestToken == requestToken else {
                return
            }
            self.showFailure(String(localized: "Couldn't load all songs"))
        }
        showNowPlaying()
    }

    /// Play and Shuffle on an artist's page: the same songs as on the phone's.
    func playArtist(_ artist: ArtistSummary, shuffled: Bool, source: LibrarySourceID) {
        guard isCurrentAccount(source) else { return }
        guard !isOffline, let library else {
            let here = OnPhoneLibrary.shared.songs(by: artist, accountID: source.accountID)
            return playAll(
                here, shuffled: shuffled, context: QueueContext(kind: .artist, id: artist.id, title: artist.name),
                source: source, onPhoneOnly: true)
        }
        let opening = startOpening()
        let request = player.playbackRequestToken
        Task {
            let page = try? await library.artistSongs(id: artist.id, startIndex: 0, limit: 200)
            // Something else picked while the songs were asked for is what plays.
            guard isLatest(opening), player.playbackRequestToken == request else { return }
            guard let page, !page.songs.isEmpty else {
                return showFailure(String(localized: "Couldn't load the artist's songs. Try again."))
            }
            var seen: Set<String> = []
            playArtist(
                artist, songs: page.songs.map(\.track).filter { seen.insert($0.id).inserted },
                from: shuffled ? nil : 0, nextStart: page.songs.count, total: page.total, source: source)
        }
    }
}
