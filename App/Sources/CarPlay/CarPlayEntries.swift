import CarPlayContent
import Foundation
import SongbirdModels

// What each kind of music looks like in a car list, as a row, a tile or a cover, and what a tap on it does.
extension CarPlayContext {
    func songEntry(
        _ track: PlayableTrack, detail: String? = nil, showsArtwork: Bool = true, play: @escaping @MainActor () -> Void
    ) -> CarPlayEntry {
        CarPlayEntry(
            title: MediaTitleFormatting.song(track.title),
            detail: detail ?? MediaTitleFormatting.artist(track.artist),
            image: showsArtwork ? .artwork([track.artworkURL].compactMap { $0 }) : .none, key: .song(track.id)
        ) { done in
            play()
            done()
        }
    }

    func albumEntry(_ album: AlbumSummary, detail: String? = nil) -> CarPlayEntry {
        CarPlayEntry(
            title: MediaTitleFormatting.album(album.title),
            detail: detail ?? MediaTitleFormatting.artist(album.artist),
            image: .artwork([album.artworkURL].compactMap { $0 }), key: .collection(.album, album.id), opens: true
        ) { [weak self] done in
            guard let self else { return done() }
            self.openAlbum(id: album.id, title: album.title, then: done)
        }
    }

    func artistEntry(_ artist: ArtistSummary, detail: String? = nil) -> CarPlayEntry {
        CarPlayEntry(
            title: MediaTitleFormatting.artist(artist.name), detail: detail,
            image: .artwork([artist.artworkURL].compactMap { $0 }), key: .collection(.artist, artist.id),
            isRound: true, opens: true
        ) { [weak self] done in
            guard let self else { return done() }
            self.openArtist(id: artist.id, name: artist.name, then: done)
        }
    }

    func playlistEntry(_ playlist: PlaylistSummary, detail: String? = nil) -> CarPlayEntry {
        CarPlayEntry(
            title: playlist.name, detail: detail ?? PlaylistFormatting.songs(playlist.songCount),
            image: .artwork([playlist.artworkURL].compactMap { $0 }), key: .collection(.playlist, playlist.id),
            opens: true
        ) { [weak self] done in
            guard let self else { return done() }
            self.openPlaylist(playlist, then: done)
        }
    }

    /// A mix, as Home shows it: "Mix · 50 songs" under its name.
    func mixEntry(_ mix: Mix) -> CarPlayEntry {
        CarPlayEntry(
            title: mix.title, detail: Self.mixDetail(songs: mix.tracks.count), image: .artwork(mix.coverURLs),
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

    /// A row of covers under a heading that opens all of them as a list.
    func shelf<Item: Identifiable & Equatable & Sendable>(
        _ title: String, _ items: [Item], entry: @escaping @MainActor (CarPlayContext, Item) -> CarPlayEntry
    ) -> CarPlayRow where Item.ID == String {
        covers(
            CarPlayHeading(title: title) { [weak self] done in
                guard let self else { return done() }
                self.openList(title, items, entry: entry, then: done)
            }, items.prefix(Self.coversInRow).map { entry(self, $0) })
    }

    /// A list of its own for what a heading stands over.
    func openList<Item: Identifiable & Equatable & Sendable>(
        _ title: String, _ items: [Item], entry: @escaping @MainActor (CarPlayContext, Item) -> CarPlayEntry,
        then done: @escaping () -> Void
    ) where Item.ID == String {
        let page = CarPlayPagedList(
            title: title, context: self, items: items, empty: CarPlayMessage(.nothingPlayed), fetch: nil
        ) { context, item, _, _ in context.row(entry(context, item)) }
        push(page.list.template, owner: page, then: done)
    }
}
