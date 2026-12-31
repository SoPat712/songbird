import Foundation
import SongbirdModels
import Testing

/// Adding songs from the page of a playlist longer than the page has read.
@MainActor
struct PlaylistAddingTests {
    private let server = LongPlaylist(count: 450)

    private func adding(on page: PlaylistPageSongs) -> PlaylistAdding {
        let adding = PlaylistAdding()
        adding.open(
            PlaylistSummary(id: "night-drives", name: "Night Drives", songCount: 450, duration: 90_000),
            service: server.service)
        adding.show(page)
        return adding
    }

    private func openSheet(of adding: PlaylistAdding) async {
        adding.showsSheet = true
        await adding.readSongs()
    }

    /// In a reversed order the saved copy is the playlist's end, and says that no page is missing.
    private var savedEnd: PlaylistPageSongs {
        PlaylistPageSongs(entries: Array(server.entries.suffix(200)), isLoaded: false, hasLastPage: true)
    }

    @Test func theSavedEndOfAPlaylistIsNotTakenForAllOfIt() async {
        let adding = adding(on: savedEnd)
        await openSheet(of: adding)
        #expect(server.reads == [0])
        #expect(adding.mark(for: server.songs[3]) == .alreadyThere)
        adding.tap(server.songs[3])
        await adding.adds?.settle()
        #expect(server.songs.count == 450)
    }

    /// The end is shown first while the rest loads: what comes before it is unknown, not what comes after.
    @Test func aPlaylistShownFromItsEndIsReadFromItsBeginning() async {
        let adding = adding(
            on: PlaylistPageSongs(entries: Array(server.entries.suffix(200)), isLoaded: false, hasLastPage: false))
        await openSheet(of: adding)
        #expect(server.reads == [0])
        #expect(adding.mark(for: server.songs[0]) == .alreadyThere)
        #expect(adding.mark(for: server.songs[449]) == .alreadyThere)
    }

    @Test func aSongTappedBeforeThePlaylistIsReadIsNotAddedTwice() async {
        server.delay = 30
        let adding = adding(on: savedEnd)
        async let opening: Void = openSheet(of: adding)
        adding.tap(server.songs[3])
        adding.tap(server.newSong)
        #expect(adding.mark(for: server.songs[3]) == .added)
        await adding.adds?.settle()
        await opening
        #expect(adding.mark(for: server.songs[3]) == .alreadyThere)
        #expect(server.songs.map(\.id).suffix(2) == ["song-449", "new"])
        #expect(server.songs.count == 451)
    }

    @Test func withoutTheRestOfThePlaylistNothingIsAddedUntilItCouldBeRead() async {
        server.failsToRead = true
        let adding = adding(
            on: PlaylistPageSongs(entries: Array(server.entries.prefix(200)), isLoaded: true, hasLastPage: false))
        await openSheet(of: adding)
        // One of the songs on the page is known all the same.
        #expect(adding.mark(for: server.songs[7]) == .alreadyThere)
        let old = server.songs[300]
        adding.tap(old)
        adding.tap(server.newSong)
        await adding.adds?.settle()
        #expect(adding.mark(for: old) == .addFailed && adding.mark(for: server.newSong) == .addFailed)
        #expect(server.songs.count == 450)

        server.failsToRead = false
        adding.tap(old)
        adding.tap(server.newSong)
        await adding.adds?.settle()
        #expect(adding.mark(for: old) == .alreadyThere && adding.mark(for: server.newSong) == .added)
        #expect(server.songs.count == 451)
    }

    @Test func onlyThePagesThatAreMissingAreRead() async {
        let first = adding(
            on: PlaylistPageSongs(entries: Array(server.entries.prefix(200)), isLoaded: true, hasLastPage: false))
        await openSheet(of: first)
        #expect(server.reads == [200])
        #expect(first.mark(for: server.songs[449]) == .alreadyThere)

        let whole = adding(on: PlaylistPageSongs(entries: server.entries, isLoaded: true, hasLastPage: true))
        await openSheet(of: whole)
        #expect(server.reads == [200])
        #expect(whole.mark(for: server.songs[449]) == .alreadyThere)
    }

    /// Taken out on another device since the copy was saved.
    @Test func aSongOnlyTheSavedCopyHasCanBeAdded() async {
        let adding = adding(on: savedEnd)
        let gone = server.songs.removeLast()
        await openSheet(of: adding)
        #expect(adding.mark(for: gone) == .canAdd)
        adding.tap(gone)
        await adding.adds?.settle()
        #expect(server.songs.count == 450)
    }

    /// The second time the sheet opens, a song added the first time is one the playlist has. It can still be taken out
    /// and put back.
    @Test func aSongAddedEarlierCanBeTakenOutAndPutBack() async {
        let adding = adding(on: PlaylistPageSongs(entries: server.entries, isLoaded: true, hasLastPage: true))
        await openSheet(of: adding)
        adding.tap(server.newSong)
        await adding.adds?.settle()
        adding.showsSheet = false
        adding.show(PlaylistPageSongs(entries: server.entries, isLoaded: true, hasLastPage: true))
        await openSheet(of: adding)
        #expect(adding.mark(for: server.newSong) == .added)
        adding.tap(server.newSong)
        await adding.adds?.settle()
        #expect(server.songs.count == 450)
        adding.tap(server.newSong)
        await adding.adds?.settle()
        #expect(server.songs.last?.id == "new" && adding.mark(for: server.newSong) == .added)
    }

    private var wholePage: PlaylistPageSongs {
        PlaylistPageSongs(entries: server.entries, isLoaded: true, hasLastPage: true)
    }

    @Test func thePageIsReadAgainOnceWhenTheSheetCloses() async {
        let adding = adding(on: wholePage)
        await openSheet(of: adding)
        for song in [server.newSong, server.otherSong] {
            adding.tap(song)
            await adding.adds?.settle()
        }
        try? await Task.sleep(for: .milliseconds(900))
        #expect(server.announcements == 0 && adding.changes == 0)
        adding.showsSheet = false
        #expect(server.announcements == 1 && adding.changes == 1)

        await openSheet(of: adding)
        adding.showsSheet = false
        #expect(server.announcements == 1 && adding.changes == 1)
    }

    @Test func aSongStillBeingSentWhenTheSheetClosesIsWaitedFor() async {
        let adding = adding(on: wholePage)
        await openSheet(of: adding)
        adding.tap(server.newSong)
        adding.showsSheet = false
        #expect(server.announcements == 0)
        await adding.adds?.settle()
        try? await Task.sleep(for: .milliseconds(900))
        #expect(server.announcements == 1 && adding.changes == 1)
    }

    @Test func aSuggestionAddedOnThePageShowsUpWithoutTheSheet() async {
        let adding = adding(on: wholePage)
        adding.tap(server.newSong)
        await adding.adds?.settle()
        try? await Task.sleep(for: .milliseconds(900))
        #expect(server.announcements == 1 && adding.changes == 1)
    }

    /// The page asks whenever the end comes near.
    @Test func afterSuggestionsFailedTheNextRowsDoNotAskAgain() async {
        server.failsToSuggest = true
        let adding = adding(on: wholePage)
        adding.rowAppeared(440)
        #expect(adding.isNearEnd)
        await adding.loadSuggestions()
        #expect(adding.suggestions.hasError && adding.isNearEnd)

        server.failsToSuggest = false
        await adding.loadSuggestions()
        #expect(adding.suggestions.shown.map(\.id) == ["new"])
    }
}

/// A server with one long playlist.
@MainActor
private final class LongPlaylist {
    var songs: [LibraryTrack]
    let newSong = LibraryTrack(track: PlayableTrack(id: "new", title: "Night Ferry", artist: "Ada Mirren"))
    let otherSong = LibraryTrack(track: PlayableTrack(id: "other", title: "Harbor Lights", artist: "Ada Mirren"))
    var failsToRead = false
    var failsToSuggest = false
    /// Milliseconds before the songs come.
    var delay = 0
    /// The places the playlist was read from.
    private(set) var reads: [Int] = []
    private(set) var announcements = 0

    init(count: Int) {
        songs = (0..<count).map {
            LibraryTrack(track: PlayableTrack(id: "song-\($0)", title: "Title \($0)", artist: "Juno Reyes"))
        }
    }

    var entries: [PlaylistDetail.Entry] { songs.map { PlaylistDetail.Entry(id: "entry-\($0.id)", song: $0) } }

    var service: PlaylistAddingService {
        PlaylistAddingService(
            changes: .init(
                add: { self.songs.append($0) },
                takeOut: { song in self.songs.removeAll { $0.id == song.id } },
                holds: { song in self.songs.contains { $0.id == song.id } }),
            similar: { _, _ in
                if self.failsToSuggest { throw URLError(.timedOut) }
                return [self.newSong.track]
            },
            songs: { start in
                self.reads.append(start)
                try await Task.sleep(for: .milliseconds(self.delay))
                if self.failsToRead { throw URLError(.timedOut) }
                return self.songs.dropFirst(start).map(\.track)
            },
            recent: { [] }, favorites: { [] }, announce: { self.announcements += 1 }, say: { _ in })
    }
}
