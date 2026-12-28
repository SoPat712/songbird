import Foundation
import Observation
import ServerKit
import SongbirdModels

/// The order of the songs on an artist's Songs page.
enum ArtistSongSort: String, CaseIterable {
    case popular, title, album

    static let key = "artist.songs.sort"

    var name: String {
        switch self {
        case .popular: String(localized: "Most popular", comment: "Library sort order.")
        case .title: String(localized: "Title", comment: "Library sort order.")
        case .album: String(localized: "Album", comment: "Library sort order.")
        }
    }

    /// `songs` come most popular first. Songs that compare the same keep that order, and so do those with no album,
    /// after the ones that have one.
    func sorted(_ songs: [LibraryTrack]) -> [LibraryTrack] {
        guard self != .popular else { return songs }
        return songs.enumerated().sorted { left, right in
            let (one, other) = (left.element.track, right.element.track)
            if self == .album {
                switch (MediaTitleFormatting.knownAlbum(one.album), MediaTitleFormatting.knownAlbum(other.album)) {
                case (nil, _?): return false
                case (_?, nil): return true
                case (let album?, let otherAlbum?):
                    let order = album.localizedStandardCompare(otherAlbum)
                    if order != .orderedSame { return order == .orderedAscending }
                    let place = (one.discNumber ?? 1, one.trackNumber ?? .max)
                    let otherPlace = (other.discNumber ?? 1, other.trackNumber ?? .max)
                    if place != otherPlace { return place < otherPlace }
                case (nil, nil): break
                }
            } else {
                let order = MediaTitleFormatting.song(one.title)
                    .localizedStandardCompare(MediaTitleFormatting.song(other.title))
                if order != .orderedSame { return order == .orderedAscending }
            }
            return left.offset < right.offset
        }.map(\.element)
    }
}

/// Whose songs a page is about, and which of a search's songs are the artist's.
struct ArtistSongCredit: Hashable {
    let name: String
    let ids: Set<String>

    /// Names alone never make a song the artist's where it names another artist by id: two artists can share a name. On a
    /// song led by somebody else the artist counts as a guest by name, which is all such a credit gives.
    func holds(_ song: LibraryTrack) -> Bool {
        if let id = song.track.artistId, ids.contains(id) { return true }
        let own = searchWords(name)
        let lead = searchWords(song.track.artist)
        if lead == own { return song.track.artistId == nil }
        let credited = song.track.artist.components(separatedBy: CharacterSet(charactersIn: ",&;")) + song.featuring
        return credited.contains { searchWords($0) == own }
    }
}

/// An artist's Songs page: what "Top songs" opens, and the magnifying glass on the artist's page.
struct ArtistSongsPage: Hashable {
    let artist: ArtistSummary
    /// What the artist's page shows already, so the list has something at once.
    let topSongs: [LibraryTrack]
    let services: [AllstarrArtistPage.Service]
    let credit: ArtistSongCredit
    let source: LibrarySourceID
    /// Opened to look for a title: the keyboard comes up with the page.
    var findsAtOnce = false
    /// Opened offline: `topSongs` are the artist's songs on the phone, which say nothing about the most popular ones.
    var isFromPhone = false

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.artist.id == rhs.artist.id && lhs.source == rhs.source }
    func hash(into hasher: inout Hasher) {
        hasher.combine(artist.id)
        hasher.combine(source)
    }
}

/// An artist's songs, and the ones a search of the artist's services adds to them.
@MainActor
@Observable
final class ArtistSongsModel {
    /// Most popular first, as far as the server says so.
    private(set) var songs: [LibraryTrack] = []
    private(set) var isLoading = true
    private(set) var hasError = false
    /// The services' songs for `foundWords`.
    private(set) var found: [LibraryTrack] = []
    private(set) var foundWords = ""
    private(set) var isFinding = false
    @ObservationIgnored private var loaded: LibrarySourceID?

    /// Reads the server's songs of the artist to the end, a service's popular ones after the library's own.
    func load(_ page: ArtistSongsPage, library: (any MusicLibraryClient)?, source: LibrarySourceID) async {
        guard loaded?.library != source.library || songs.isEmpty else { return }
        if songs.isEmpty { songs = page.topSongs }
        guard let library else {
            isLoading = false
            return
        }
        isLoading = true
        hasError = false
        defer { isLoading = false }
        let top = page.isFromPhone ? [] : page.topSongs
        do {
            var all = try await Self.songs(of: page.artist.id, from: library)
            try Task.checkCancellation()
            if let service = page.services.first, service.artistID != page.artist.id {
                // The library's own songs are there without a service's, which may not answer.
                all = Self.merged([top, all.sorted { $0.playCount > $1.playCount }])
                songs = all
                all += (try? await Self.songs(of: service.artistID, from: library)) ?? []
                try Task.checkCancellation()
            } else if page.services.isEmpty {
                all.sort { $0.playCount > $1.playCount }
            }
            songs = Self.merged([top, all])
            loaded = source
        } catch {
            guard !Task.isCancelled else { return }
            hasError = songs.isEmpty
        }
    }

    /// Asks the artist's services for a title. The list has only the popular songs of a service, so what is missing from
    /// it is found by its name.
    func find(
        _ words: String, page: ArtistSongsPage, connection: JellyfinConnection?, capabilities: AllstarrCapabilities?
    ) async {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words != foundWords else { return }
        guard words.count > 1, let connection, !page.services.isEmpty else {
            found = []
            // Offline nobody was asked, so the same words are looked for once the server answers again.
            foundWords = connection == nil ? "" : words
            isFinding = false
            return
        }
        isFinding = true
        // A pause in typing, so a word isn't asked for letter by letter.
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let stream = AllstarrSearchStream(connection: connection)
        let query = String("\(page.artist.name) \(words)".prefix(200))
        let credit = page.credit
        try? await stream.search(
            query, sources: Array(Set(page.services.map(\.source))).sorted().prefix(20).map { $0 }, limit: 40,
            capabilities: capabilities
        ) { snapshot in
            let songs = snapshot.sections.songs.compactMap { hit -> LibraryTrack? in
                guard case .song(let song) = hit, credit.holds(song) else { return nil }
                return song
            }
            await self.show(songs, for: words)
        }
        guard !Task.isCancelled else { return }
        if foundWords != words { show([], for: words) }
        isFinding = false
    }

    private func show(_ songs: [LibraryTrack], for words: String) {
        guard !Task.isCancelled else { return }
        found = songs
        foundWords = words
    }

    /// The songs to list while something is typed: in the services' order once they have answered, then those of the
    /// page they left out. A title that is just the words comes before one that goes on, and both before an album's.
    func matches(_ words: String, in listed: [LibraryTrack]) -> [LibraryTrack] {
        let typed = searchWords(words)
        guard !typed.isEmpty else { return listed }
        func rank(_ song: LibraryTrack) -> Int? {
            guard Self.has(typed, in: song.track.title) else {
                return Self.has(typed, in: song.track.album ?? "") ? 3 : nil
            }
            let title = searchWords(song.track.title)
            if title == typed { return 0 }
            return title == searchWords(searchBaseTitle(song.track.title)) ? 1 : 2
        }
        let own = listed.enumerated().compactMap { index, song in
            rank(song).map { (rank: $0, index: index, song: song) }
        }
        .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map(\.song)
        // What was found for the words before stays only where it still fits them, until the new answer is there.
        return Self.merged([found.filter { rank($0) != nil }, own])
    }

    /// Every word typed begins a word of the name, as Search reads them.
    private static func has(_ typed: [String], in name: String) -> Bool {
        let words = searchWords(name)
        return typed.allSatisfy { word in words.contains { $0.hasPrefix(word) } }
    }

    private static func songs(of artist: String, from library: any MusicLibraryClient) async throws -> [LibraryTrack] {
        var all: [LibraryTrack] = []
        while true {
            let page = try await library.artistSongs(id: artist, startIndex: all.count, limit: 500)
            all += page.songs
            guard !page.songs.isEmpty, all.count < page.total else { return all }
        }
    }

    /// One list of several, each song once: by its id, and where a service's copy has another, by its title and length.
    static func merged(_ lists: [[LibraryTrack]]) -> [LibraryTrack] {
        var ids: Set<String> = []
        var lengths: [String: [TimeInterval]] = [:]
        return lists.flatMap { list -> [LibraryTrack] in
            let new = list.filter { song in
                guard !ids.contains(song.id) else { return false }
                guard let length = song.track.duration else { return true }
                let title = searchWords(song.track.title).joined(separator: " ")
                return lengths[title]?.contains { abs($0 - length) <= 2 } != true
            }
            // Two songs of one list are two songs: only another list's copy is left out.
            for song in new {
                ids.insert(song.id)
                guard let length = song.track.duration else { continue }
                lengths[searchWords(song.track.title).joined(separator: " "), default: []].append(length)
            }
            return new
        }
    }
}
