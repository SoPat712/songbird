import CarPlay
import CarPlayContent
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels

/// The songs a page plays from, shared by the page and any list it continues into.
@MainActor
final class CarPlayTracks {
    var tracks: [PlayableTrack]

    init(_ tracks: [PlayableTrack]) { self.tracks = tracks }

    /// Where a tapped row's song is in `tracks`. A list shows a song once however often it holds it, so after a
    /// repeat a row's own place is behind the song's, and the tap played another one.
    func index(of id: String, listedAt row: Int) -> Int {
        if tracks.indices.contains(row), tracks[row].id == id { return row }
        return tracks.firstIndex { $0.id == id } ?? row
    }
}

// MARK: Rows

extension CarPlayContext {
    func songRow(_ track: PlayableTrack, showsArtwork: Bool = true, play: @escaping @MainActor () -> Void) -> CarPlayRow
    {
        row(
            MediaTitleFormatting.song(track.title), detail: MediaTitleFormatting.artist(track.artist),
            image: showsArtwork ? .artwork([track.artworkURL].compactMap { $0 }) : .none, key: .song(track.id)
        ) { done in
            play()
            done()
        }
    }

    func albumRow(_ album: AlbumSummary) -> CarPlayRow {
        row(
            MediaTitleFormatting.album(album.title), detail: MediaTitleFormatting.artist(album.artist),
            image: .artwork([album.artworkURL].compactMap { $0 }), key: .collection(.album, album.id), opens: true
        ) { [weak self] done in
            guard let self else { return done() }
            self.openAlbum(id: album.id, title: album.title, then: done)
        }
    }

    func artistRow(_ artist: ArtistSummary) -> CarPlayRow {
        row(
            MediaTitleFormatting.artist(artist.name), image: .artwork([artist.artworkURL].compactMap { $0 }),
            key: .collection(.artist, artist.id), opens: true
        ) { [weak self] done in
            guard let self else { return done() }
            self.openArtist(id: artist.id, name: artist.name, then: done)
        }
    }

    func playlistRow(_ playlist: PlaylistSummary) -> CarPlayRow {
        row(
            playlist.name, detail: PlaylistFormatting.songs(playlist.songCount),
            image: .artwork([playlist.artworkURL].compactMap { $0 }), key: .collection(.playlist, playlist.id),
            opens: true
        ) { [weak self] done in
            guard let self else { return done() }
            self.openPlaylist(playlist, then: done)
        }
    }

    /// A mix's row, as Home shows it: "Mix · 50 songs" under its name.
    func mixRow(_ mix: Mix) -> CarPlayRow {
        row(
            mix.title, detail: Self.mixDetail(songs: mix.tracks.count), image: .artwork(mix.coverURLs),
            key: .collection(.mix, mix.id), opens: true
        ) { [weak self] done in
            guard let self else { return done() }
            self.openMix(mix, then: done)
        }
    }

    static func mixDetail(songs: Int) -> String {
        String(
            localized: "Mix · \(HomeFormatting.songCount(songs))",
            comment: "A CarPlay mix row's subtitle, such as Mix · 50 songs.")
    }
}

// MARK: Pages

extension CarPlayContext {
    /// An album's songs; tapping one plays the album from it. Offline, the album's songs on this iPhone.
    func openAlbum(id: String, title: String, then done: @escaping () -> Void) {
        let source = self.source
        let opening = startOpening()
        Task {
            if isOffline {
                let tracks = await albumOnPhone(id: id, source: source)
                guard isStillWanted(opening), isCurrentAccount(source) else { return done() }
                guard let tracks else {
                    done()
                    return showAlert(String(localized: "This album isn't on this iPhone."))
                }
                return showDownloadedAlbum(tracks, then: done)
            }
            let key = "album:\(id)"
            let cached = await ScreenResponseCache.load(AlbumDetail.self, accountID: source.accountID, key: key)
            var detail = cached
            if detail == nil, let library { detail = try? await library.album(id: id) }
            guard isStillWanted(opening), isCurrentAccount(source) else { return done() }
            guard let library, let detail else {
                // The connection can be gone well before a check of the server says so: what is on the phone opens.
                let tracks = await albumOnPhone(id: id, source: source)
                guard isStillWanted(opening), isCurrentAccount(source) else { return done() }
                if let tracks { return showDownloadedAlbum(tracks, then: done) }
                done()
                guard library != nil else { return showStillLooking() }
                return showFailure(String(localized: "Couldn't open this album. Try again."))
            }
            let songs = CarPlayTracks(detail.tracks.map(\.track))
            let albumContext = QueueContext(kind: .album, id: detail.id, title: detail.summary.title)
            let page = CarPlayPagedList(
                title: MediaTitleFormatting.album(detail.summary.title), context: self, items: detail.tracks,
                empty: CarPlayMessage(String(localized: "No songs in this album")), fetch: nil
            ) { context, song, index, _ in
                // Every song shares the album's cover, so album rows go without one.
                context.songRow(song.track, showsArtwork: false) { [weak context] in
                    context?.play(
                        songs.tracks, startingAt: songs.index(of: song.id, listedAt: index), context: albumContext,
                        source: source)
                }
            }
            push(page.list.template, owner: page, then: done)
            guard cached != nil else {
                return await ScreenResponseCache.save(detail, accountID: source.accountID, key: key)
            }
            // The cached copy showed at once; a fresh one replaces it in place if anything changed.
            guard let fresh = try? await library.album(id: id), source == self.source, fresh != cached else { return }
            songs.tracks = fresh.tracks.map(\.track)
            page.replace(fresh.tracks)
            await ScreenResponseCache.save(fresh, accountID: source.accountID, key: key)
        }
    }

    /// The album's songs on this iPhone. Songs kept from listening count as much as downloads, as on the phone's page.
    private func albumOnPhone(id: String, source: LibrarySourceID) async -> [PlayableTrack]? {
        if let kept = OnPhoneLibrary.shared.album(id: id, accountID: source.accountID) {
            return kept.tracks.map(\.track)
        }
        return await libraryOnPhone().albums.first { ($0.first?.albumId ?? $0.first?.id) == id }
    }

    private func playlistOnPhone(id: String) -> DownloadCollection? {
        guard DownloadManager.shared.accountId == accounts.currentAccountId else { return nil }
        return DownloadManager.shared.collections.first { $0.kind == .playlist && $0.itemId == id }
    }

    /// A playlist's songs, a page at a time; tapping one plays the playlist from it.
    func openPlaylist(_ summary: PlaylistSummary, then done: @escaping () -> Void) {
        let source = self.source
        let opening = startOpening()
        if isOffline {
            guard let collection = playlistOnPhone(id: summary.id) else {
                done()
                return showAlert(String(localized: "This playlist isn't on this iPhone."))
            }
            return showDownloadedPlaylist(collection, then: done)
        }
        Task {
            let key = "carplay.playlist:\(summary.id)"
            let cached = await ScreenResponseCache.load(PlaylistDetail.self, accountID: source.accountID, key: key)
            let limit = min(CarPlayPagedList<PlaylistDetail.Entry>.pageSize, max(1, maximumItemCount - 1))
            var detail = cached
            if detail == nil, let library {
                detail = try? await library.playlist(id: summary.id, entryLimit: limit)
            }
            guard isStillWanted(opening), isCurrentAccount(source) else { return done() }
            guard let library, let detail else {
                if let collection = playlistOnPhone(id: summary.id) {
                    return showDownloadedPlaylist(collection, then: done)
                }
                done()
                guard library != nil else { return showStillLooking() }
                return showFailure(String(localized: "Couldn't open this playlist. Try again."))
            }
            let id = summary.id
            let title = detail.summary.name
            let page = CarPlayPagedList(
                title: title, context: self, items: detail.entries, total: detail.summary.songCount,
                empty: CarPlayMessage(String(localized: "No songs in this playlist")),
                fetch: { [weak self] start, limit in
                    guard let self else { throw CancellationError() }
                    let library = try self.library(for: source)
                    if start == 0 {
                        let first = try await library.playlist(id: id, entryLimit: limit)
                        return (first.entries, first.summary.songCount)
                    }
                    let page = try await library.playlistEntries(id: id, startIndex: start, limit: limit)
                    return (page.entries, page.total)
                },
                join: { ($0 + $1).numberingCopies() }
            ) { context, entry, index, list in
                context.songRow(entry.song.track) { [weak context, weak list] in
                    guard let list else { return }
                    context?.playPlaylist(
                        id: id, title: title, entries: list.items, base: list.base, nextStart: list.nextStart,
                        total: list.total ?? list.nextStart, index: index, source: source
                    )
                }
            }
            page.onFirstPage = { entries, total in
                var first = detail
                first.entries = entries
                first.summary.songCount = total
                await ScreenResponseCache.save(first, accountID: source.accountID, key: key)
            }
            push(page.list.template, owner: page, then: done)
            if cached == nil {
                await ScreenResponseCache.save(detail, accountID: source.accountID, key: key)
            } else {
                page.refresh()
            }
        }
    }

    /// An artist's albums, newest first.
    func openArtist(id: String, name: String, then done: @escaping () -> Void) {
        let source = self.source
        let opening = startOpening()
        guard !isOffline else {
            if showArtistOnPhone(id: id, name: name, source: source, then: done) { return }
            done()
            return showAlert(String(localized: "Nothing by this artist is on this iPhone."))
        }
        Task {
            let key = "artist:\(id)"
            let cached = await ScreenResponseCache.load(ArtistDetail.self, accountID: source.accountID, key: key)
            var detail = cached
            if detail == nil, let library { detail = try? await library.artist(id: id) }
            guard isStillWanted(opening), isCurrentAccount(source) else { return done() }
            guard let library, let detail else {
                if showArtistOnPhone(id: id, name: name, source: source, then: done) { return }
                done()
                guard library != nil else { return showStillLooking() }
                return showFailure(String(localized: "Couldn't open this artist. Try again."))
            }
            let page = CarPlayPagedList(
                title: MediaTitleFormatting.artist(detail.summary.name), context: self, items: detail.albums,
                empty: CarPlayMessage(String(localized: "No albums by this artist")), fetch: nil
            ) { context, album, _, _ in context.albumRow(album) }
            push(page.list.template, owner: page, then: done)
            guard cached != nil else {
                return await ScreenResponseCache.save(detail, accountID: source.accountID, key: key)
            }
            guard let fresh = try? await library.artist(id: id), source == self.source, fresh != cached else { return }
            page.replace(fresh.albums)
            await ScreenResponseCache.save(fresh, accountID: source.accountID, key: key)
        }
    }

    /// The artist's albums on this iPhone, as the phone's page shows offline. False when there are none.
    private func showArtistOnPhone(
        id: String, name: String, source: LibrarySourceID, then done: @escaping () -> Void
    ) -> Bool {
        let here = OnPhoneLibrary.shared.artist(ArtistSummary(id: id, name: name), accountID: source.accountID)
        guard let here, !here.albums.isEmpty else { return false }
        let page = CarPlayPagedList(
            title: MediaTitleFormatting.artist(name), context: self, items: here.albums,
            empty: CarPlayMessage(.nothingDownloaded), fetch: nil
        ) { context, album, _, _ in context.albumRow(album) }
        push(page.list.template, owner: page, then: done)
        return true
    }

    /// A mix's songs; tapping one plays the mix from it. `refreshes` asks the server for them again behind a copy
    /// kept from the last time: a mix is renewed under the same id, and the car went on showing and playing its old
    /// songs until it was opened on the phone.
    func openMix(_ mix: Mix, refreshes: Bool = false, then done: @escaping () -> Void) {
        let source = self.source
        let mixContext = QueueContext(kind: .mix, id: mix.id, title: mix.title)
        let songs = CarPlayTracks(mix.tracks)
        let page = CarPlayPagedList(
            title: mix.title, context: self, items: mix.tracks,
            empty: CarPlayMessage(String(localized: "No songs in this mix yet")), fetch: nil
        ) { context, track, index, _ in
            context.songRow(track) { [weak context] in
                context?.play(
                    songs.tracks, startingAt: songs.index(of: track.id, listedAt: index), context: mixContext,
                    source: source)
            }
        }
        push(page.list.template, owner: page, then: done)
        guard refreshes, !isOffline, let jellyfin = connection?.jellyfin, jellyfin.isAllstarr,
            let capabilities = accounts.currentCapabilities, capabilities.supports(.mixes)
        else { return }
        Task {
            let service = AllstarrService(connection: jellyfin, capabilities: capabilities)
            guard let tracks = try? await service.mixItems(mixId: mix.id), !tracks.isEmpty, tracks != mix.tracks,
                source == self.source
            else { return }
            songs.tracks = tracks
            page.replace(tracks)
            let fresh = Mix(id: mix.id, title: mix.title, reason: mix.reason, tracks: tracks, coverURLs: mix.coverURLs)
            await SavedMixes.keep(fresh, accountID: source.accountID)
        }
    }

    /// An album's songs on this iPhone, as offline Home plays them.
    func showDownloadedAlbum(_ tracks: [PlayableTrack], then done: @escaping () -> Void) {
        guard let first = tracks.first else { return done() }
        let source = self.source
        let albumContext = QueueContext(kind: .album, id: first.albumId ?? first.id, title: first.album ?? first.title)
        let page = CarPlayPagedList(
            title: MediaTitleFormatting.album(first.album ?? first.title), context: self, items: tracks,
            empty: CarPlayMessage(.nothingDownloaded), fetch: nil
        ) { context, track, _, _ in
            context.songRow(track, showsArtwork: false) { [weak context] in
                // Only songs on this iPhone play, as offline Home does; one removed since stays out.
                let tapped = tracks.firstIndex { $0.id == track.id }
                guard let context,
                    let here = OfflinePages.onPhone(tracks, startingAt: tapped, accountID: source.accountID),
                    let start = here.start
                else { return }
                context.play(here.tracks, startingAt: start, context: albumContext, source: source)
            }
        }
        push(page.list.template, owner: page, then: done)
    }

    /// A downloaded playlist or mix's songs that are on this iPhone.
    func showDownloadedPlaylist(_ collection: DownloadCollection, then done: @escaping () -> Void) {
        let source = self.source
        let here = OnPhoneLibrary.shared.index(accountID: source.accountID).songIDs
        let tracks = collection.tracks.filter { here.contains($0.id) }
        let songs = CarPlayTracks(tracks)
        let playlistContext = QueueContext(kind: .playlist, id: collection.itemId, title: collection.title)
        let page = CarPlayPagedList(
            title: collection.title, context: self, items: tracks,
            empty: CarPlayMessage(.nothingDownloaded), fetch: nil
        ) { context, track, index, _ in
            context.songRow(track) { [weak context] in
                context?.play(
                    songs.tracks, startingAt: songs.index(of: track.id, listedAt: index), context: playlistContext,
                    source: source)
            }
        }
        push(page.list.template, owner: page, then: done)
    }

    /// Downloaded playlists, then the albums on this iPhone, for offline Home, the Library's Downloaded page and
    /// offline Library: in `list` when a tab shows them itself. The car trims a long list without a word, so both
    /// kinds end in More…. Nil, with `list` as it was, when `isWanted` says so once the albums are grouped.
    func musicOnPhone(
        title: String?, in list: CarPlayList? = nil, isWanted: @MainActor () -> Bool = { true }
    ) async -> CarPlayPagedList<CarPlayPhoneAlbum>? {
        let library = await libraryOnPhone()
        guard isWanted() else { return nil }
        // Every downloaded playlist is here, mixes saved as playlists among them.
        let playlists = CarPlayListSection(
            header: String(localized: "Downloaded playlists").carPlayHeader,
            rows: playlistOnPhoneRows(downloadedPlaylists(in: library))
        )
        return CarPlayPagedList(
            title: title, in: list, context: self, items: library.albums.compactMap(CarPlayPhoneAlbum.init),
            header: String(localized: "On this iPhone").carPlayHeader, leading: [playlists],
            empty: CarPlayMessage(.nothingDownloaded), fetch: nil
        ) { context, album, _, _ in
            context.row(
                MediaTitleFormatting.album(album.first.album ?? album.first.title),
                detail: MediaTitleFormatting.artist(album.first.artist),
                image: .artwork([album.first.artworkURL].compactMap { $0 }), key: .collection(.album, album.id),
                opens: true
            ) { [weak context] done in
                guard let context else { return done() }
                context.showDownloadedAlbum(album.tracks, then: done)
            }
        }
    }

    /// At most half of the list, so the albums after them have room too; the rest are behind a More… of their own.
    private func playlistOnPhoneRows(_ playlists: [DownloadCollection]) -> [CarPlayRow] {
        let room = max(2, maximumItemCount / 2)
        guard playlists.count > room else { return playlists.map(playlistOnPhoneRow) }
        let rest = Array(playlists.dropFirst(room - 1))
        return playlists.prefix(room - 1).map(playlistOnPhoneRow) + [
            moreRow { [weak self] done in
                guard let self else { return done() }
                let page = CarPlayPagedList(
                    title: String(localized: "Downloaded playlists"), context: self, items: rest,
                    empty: CarPlayMessage(.nothingDownloaded), fetch: nil
                ) { context, playlist, _, _ in context.playlistOnPhoneRow(playlist) }
                self.push(page.list.template, owner: page, then: done)
            }
        ]
    }

    private func playlistOnPhoneRow(_ playlist: DownloadCollection) -> CarPlayRow {
        row(
            playlist.title, detail: playlist.subtitle, image: .artwork([playlist.artworkURL].compactMap { $0 }),
            key: .collection(.playlist, playlist.itemId), opens: true
        ) { [weak self] done in
            guard let self else { return done() }
            self.showDownloadedPlaylist(playlist, then: done)
        }
    }
}

/// An album's songs on this iPhone, for a paged list.
struct CarPlayPhoneAlbum: Identifiable, Equatable, Sendable {
    let id: String
    let first: PlayableTrack
    let tracks: [PlayableTrack]

    init?(_ tracks: [PlayableTrack]) {
        guard let first = tracks.first else { return nil }
        id = first.albumId ?? first.id
        self.first = first
        self.tracks = tracks
    }
}
