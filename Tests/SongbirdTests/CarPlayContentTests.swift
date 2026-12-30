import CarPlayContent
import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

struct CarPlayLayoutTests {
    private let account = UUID()

    @Test func signedOutShowsNoTabs() {
        let state = CarPlayAccountState(accountID: nil, supportsForYou: true, isOffline: false)
        #expect(CarPlayLayout.tabs(for: state, maximumTabCount: 4).isEmpty)
    }

    @Test func jellyfinHasNoForYouTab() {
        let state = CarPlayAccountState(accountID: account, supportsForYou: false, isOffline: false)
        #expect(CarPlayLayout.tabs(for: state, maximumTabCount: 4) == [.home, .library, .search])
    }

    @Test func allstarrAddsForYouBeforeSearch() {
        let state = CarPlayAccountState(accountID: account, supportsForYou: true, isOffline: true)
        #expect(CarPlayLayout.tabs(for: state, maximumTabCount: 4) == [.home, .library, .forYou, .search])
        #expect(CarPlayLayout.tabs(for: state, maximumTabCount: 3) == [.home, .library, .forYou])
        #expect(CarPlayLayout.tabs(for: state, maximumTabCount: 0) == [.home])
    }

    @Test func offlineFollowsThePhonesRule() {
        #expect(
            CarPlayLayout.isOffline(
                downloadsMatchAccount: true, offlineMode: true, isCheckingServer: true, downloadsAreOffline: false))
        #expect(
            CarPlayLayout.isOffline(
                downloadsMatchAccount: true, offlineMode: false, isCheckingServer: false, downloadsAreOffline: true))
        // A check still running hasn't shown the server is gone.
        #expect(
            !CarPlayLayout.isOffline(
                downloadsMatchAccount: true, offlineMode: false, isCheckingServer: true, downloadsAreOffline: true))
        // Another account's downloads say nothing about this one.
        #expect(
            !CarPlayLayout.isOffline(
                downloadsMatchAccount: false, offlineMode: true, isCheckingServer: false, downloadsAreOffline: true))
    }

    @Test func homeStartsWithThePlayedLastAndDropsEmptySections() {
        let full = CarPlayHomeContent(mixes: 2, recentlyPlayed: 5, downloadedMixes: 1, downloadedAlbums: 3)
        #expect(CarPlayLayout.homeSections(full, isOffline: false) == [.recentlyPlayed, .madeForYou])
        #expect(CarPlayLayout.homeSections(full, isOffline: true) == [.downloadedMixes, .downloadedAlbums])
        let noMixes = CarPlayHomeContent(recentlyPlayed: 5, downloadedAlbums: 3)
        #expect(CarPlayLayout.homeSections(noMixes, isOffline: false) == [.recentlyPlayed])
        #expect(CarPlayLayout.homeSections(noMixes, isOffline: true) == [.downloadedAlbums])
        #expect(CarPlayLayout.homeEmptyState(full, isOffline: false) == nil)
        // A server without a listening history still fills Home from its albums.
        let albums = CarPlayHomeContent(recentlyAdded: 6, mostPlayed: 4)
        #expect(CarPlayLayout.homeSections(albums, isOffline: false) == [.recentlyAdded, .mostPlayed])
        #expect(CarPlayLayout.homeEmptyState(albums, isOffline: false) == nil)
    }

    @Test func emptyHomeSaysWhy() {
        #expect(CarPlayLayout.homeEmptyState(CarPlayHomeContent(isLoading: true), isOffline: false) == .loading)
        #expect(CarPlayLayout.homeEmptyState(CarPlayHomeContent(hasError: true), isOffline: false) == .failed)
        #expect(CarPlayLayout.homeEmptyState(CarPlayHomeContent(), isOffline: false) == .nothingPlayed)
        // Offline, online sections don't count and nothing is loading from the server.
        let online = CarPlayHomeContent(mixes: 3, recentlyPlayed: 2, isLoading: true)
        #expect(CarPlayLayout.homeEmptyState(online, isOffline: true) == .nothingDownloaded)
    }

    @Test func libraryPagesFollowThePhoneAndEndWithFavorites() {
        #expect(CarPlayLibraryCategory.allCases == [.playlists, .albums, .artists, .songs, .downloaded, .favorites])
    }
}

struct CarPlayPagingTests {
    @Test func aListEndsInMoreBeforeADrivingCarCutsItOff() {
        let standing = CarPlayPaging.itemLimit(maximumItemCount: 500, listsAreLimited: false)
        let driving = CarPlayPaging.itemLimit(maximumItemCount: 500, listsAreLimited: true)
        #expect(standing == 500)
        #expect(
            CarPlayPaging.layout(loaded: 100, total: 950, maximumItemCount: driving)
                == .init(visibleCount: 11, end: .continued))
        #expect(
            CarPlayPaging.layout(loaded: 12, total: 12, maximumItemCount: driving)
                == .init(visibleCount: 12, end: .none))
        #expect(CarPlayPaging.itemLimit(maximumItemCount: 8, listsAreLimited: true) == 8)
    }

    @Test func shortListsShowEverything() {
        #expect(
            CarPlayPaging.layout(loaded: 10, total: 10, maximumItemCount: 100) == .init(visibleCount: 10, end: .none))
        #expect(CarPlayPaging.layout(loaded: 0, total: 0, maximumItemCount: 100) == .init(visibleCount: 0, end: .none))
        #expect(
            CarPlayPaging.layout(loaded: 12, total: nil, maximumItemCount: 100) == .init(visibleCount: 12, end: .none))
        #expect(
            CarPlayPaging.layout(loaded: 500, total: 500, maximumItemCount: 500) == .init(visibleCount: 500, end: .none)
        )
    }

    @Test func moreLoadsIntoTheSameListWhileThereIsRoom() {
        #expect(
            CarPlayPaging.layout(loaded: 100, total: 250, maximumItemCount: 500) == .init(visibleCount: 100, end: .more)
        )
        #expect(
            CarPlayPaging.layout(loaded: 498, total: 1_000, maximumItemCount: 500)
                == .init(visibleCount: 498, end: .more))
        #expect(CarPlayPaging.nextPageLimit(loaded: 0, maximumItemCount: 500, pageSize: 100) == 100)
        #expect(CarPlayPaging.nextPageLimit(loaded: 450, maximumItemCount: 500, pageSize: 100) == 49)
        #expect(CarPlayPaging.nextPageLimit(loaded: 498, maximumItemCount: 500, pageSize: 100) == 1)
    }

    @Test func aFullListContinuesInANewOne() {
        // No room left for another page: More… opens the rest instead.
        #expect(
            CarPlayPaging.layout(loaded: 499, total: 1_000, maximumItemCount: 500)
                == .init(visibleCount: 499, end: .continued))
        #expect(CarPlayPaging.nextPageLimit(loaded: 499, maximumItemCount: 500, pageSize: 100) == 0)
        // An album longer than the car allows keeps its last row for More….
        #expect(
            CarPlayPaging.layout(loaded: 501, total: 501, maximumItemCount: 500)
                == .init(visibleCount: 499, end: .continued))
        #expect(
            CarPlayPaging.layout(loaded: 12, total: 40, maximumItemCount: 12)
                == .init(visibleCount: 11, end: .continued))
    }

    @Test func tinyLimitsStillLeaveARowAndMore() {
        #expect(
            CarPlayPaging.layout(loaded: 5, total: 5, maximumItemCount: 1) == .init(visibleCount: 1, end: .continued))
        #expect(CarPlayPaging.layout(loaded: 2, total: 2, maximumItemCount: 0) == .init(visibleCount: 2, end: .none))
    }

    @Test func sectionsFitTheCarsLimitsInOrder() {
        #expect(CarPlayPaging.fit([5, 0, 3], maximumItemCount: 6, maximumSectionCount: 3) == [5, 0, 1])
        // Empty sections don't use up a section.
        #expect(CarPlayPaging.fit([0, 2, 2, 2], maximumItemCount: 100, maximumSectionCount: 2) == [0, 2, 2, 0])
        #expect(CarPlayPaging.fit([4, 4], maximumItemCount: 0, maximumSectionCount: 5) == [0, 0])
        #expect(CarPlayPaging.fit([], maximumItemCount: 10, maximumSectionCount: 5).isEmpty)
    }
}

struct CarPlaySearchTests {
    private func song(_ id: String) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: "Song \(id)", artist: "Juno Reyes")))
    }

    private func album(_ id: String) -> SearchHit {
        .album(AlbumSummary(id: id, title: "Album \(id)", artist: "Juno Reyes"))
    }

    private func artist(_ id: String) -> SearchHit {
        .artist(ArtistSummary(id: id, name: "Artist \(id)"))
    }

    @Test func recentQueryOpensSongsAlbumsAndArtistsInRelevanceOrder() {
        let playlist = SearchHit.playlist(PlaylistSummary(id: "p", name: "Night Drives", songCount: 3, duration: 0))
        let results = SearchResults(
            top: album("a1"),
            merged: [album("a1"), song("s1"), artist("r1"), playlist, song("s2"), album("a2"), song("s1")]
        )
        let sections = CarPlaySearch.sections(results, maximumItemCount: 100, maximumSectionCount: 10)
        #expect(sections.map(\.kind) == [.songs, .albums, .artists])
        #expect(
            sections.map { $0.hits.map(\.id) } == [["song-s1", "song-s2"], ["album-a1", "album-a2"], ["artist-r1"]])
    }

    @Test func resultsFitTheCarsLimits() {
        let results = SearchResults(top: nil, merged: [song("s1"), song("s2"), album("a1"), album("a2"), artist("r1")])
        let byItems = CarPlaySearch.sections(results, maximumItemCount: 3, maximumSectionCount: 10)
        #expect(byItems.map { $0.hits.map(\.id) } == [["song-s1", "song-s2"], ["album-a1"]])
        let bySections = CarPlaySearch.sections(results, maximumItemCount: 100, maximumSectionCount: 1)
        #expect(bySections.map(\.kind) == [.songs])
    }

    @Test func noMatchesMeansNoSections() {
        #expect(
            CarPlaySearch.sections(SearchResults(top: nil, merged: []), maximumItemCount: 100, maximumSectionCount: 10)
                .isEmpty)
    }

    @Test func aTappedSongPlaysTheResultsSongsOnce() {
        let results = SearchResults(top: nil, merged: [song("s2"), album("a1"), song("s1"), song("s2")])
        #expect(CarPlaySearch.songs(in: results).map(\.id) == ["s2", "s1"])
    }
}

struct CarPlayPlayingRowTests {
    private let album = QueueContext(kind: .album, id: "paper-moons", title: "Paper Moons")

    @Test func songRowsFollowTheCurrentSong() {
        let nowPlaying = CarPlayNowPlaying(trackID: "two-moons", context: album)
        let keys: [CarPlayItemKey?] = [.song("intro"), .song("two-moons"), nil, .song("two-moons")]
        // A song listed twice marks only its first row.
        #expect(CarPlayPlayingRow.index(in: keys, nowPlaying: nowPlaying) == 1)
        #expect(CarPlayPlayingRow.index(in: [.song("intro"), nil], nowPlaying: nowPlaying) == nil)
    }

    @Test func collectionRowsFollowTheQueuesContext() {
        let nowPlaying = CarPlayNowPlaying(trackID: "two-moons", context: album)
        let keys: [CarPlayItemKey?] = [.collection(.playlist, "paper-moons"), .collection(.album, "paper-moons")]
        #expect(CarPlayPlayingRow.index(in: keys, nowPlaying: nowPlaying) == 1)
        #expect(!CarPlayPlayingRow.matches(.collection(.mix, "heavy-rotation"), nowPlaying))
    }

    @Test func nothingPlayingMarksNothing() {
        let idle = CarPlayNowPlaying(trackID: nil, context: album)
        #expect(CarPlayPlayingRow.index(in: [.collection(.album, "paper-moons")], nowPlaying: idle) == nil)
        #expect(!CarPlayPlayingRow.matches(.collection(.album, "paper-moons"), idle))
    }
}

struct CarPlayUpNextTests {
    private func tracks(_ ids: [String]) -> [PlayableTrack] {
        ids.map { PlayableTrack(id: $0, title: "Song \($0)", artist: "Juno Reyes") }
    }

    @Test func upNextKeepsTheQueuesSectionsInOrder() {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b", "c"]), at: 0, context: QueueContext(kind: .album, id: "x", title: "Paper Moons"))
        queue.playNext(tracks(["n1", "n2"]))
        queue.appendAutoplay(tracks(["auto"]))
        let sections = CarPlayUpNext.sections(queue, maximumItemCount: 100, maximumSectionCount: 10)
        #expect(sections.map(\.kind) == [.playingNext, .continuePlaying, .autoplay])
        #expect(sections.map { $0.entries.map(\.track.id) } == [["n1", "n2"], ["b", "c"], ["auto"]])
    }

    @Test func upNextFitsTheCarsLimits() {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b", "c", "d"]), at: 0)
        queue.playNext(tracks(["n1"]))
        let sections = CarPlayUpNext.sections(queue, maximumItemCount: 3, maximumSectionCount: 10)
        #expect(sections.map { $0.entries.map(\.track.id) } == [["n1"], ["b", "c"]])
        #expect(CarPlayUpNext.sections(PlayQueue(), maximumItemCount: 100, maximumSectionCount: 10).isEmpty)
    }
}
