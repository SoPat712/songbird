import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

struct HomePlayNowCardTests {
    private let now = Date(timeIntervalSince1970: 1_793_635_200)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    @Test func theAppsOwnMixesComeFirstAndEachCardSaysWhatIsTrue() {
        let cards = cards(
            mixes: [mix(songs: 50)],
            playNow: HomePlayNow(
                songTotal: 151, favorites: .init(count: 28), notHeardLately: .init(albumIDs: ["old"])),
            albums: HomeAlbums(recentlyAdded: [album("new", added: now)]))
        #expect(
            cards.map(\.id) == ["mix-heavy-rotation", "all-songs", "favorites", "not-heard-lately", "newest"])
        #expect(cards.map(\.detail) == [.songs(50), .songs(151), .songs(28), .fromLibrary, .addedThisMonth])
    }

    @Test func aCardWithNothingBehindItIsMissing() {
        #expect(cards().isEmpty)
        #expect(cards(playNow: HomePlayNow(songTotal: 0)).isEmpty)
        #expect(cards(mixes: [mix(songs: 0)]).isEmpty)
        let some = cards(playNow: HomePlayNow(songTotal: 3, notHeardLately: .init()))
        #expect(some.map(\.id) == ["all-songs"])
    }

    @Test func aTotalTheServerDoesntSayIsLeftOut() {
        let cards = cards(albums: HomeAlbums(recentlyAdded: [album("new", added: nil)]))
        #expect(cards.map(\.id) == ["all-songs", "newest"])
        #expect(cards.map(\.detail) == [nil, .albums(1)])
    }

    @Test func newestSaysThisMonthOnlyWhenAllItsAlbumsAreFromIt() {
        let older = now.addingTimeInterval(-40 * 24 * 60 * 60)
        let mixed = cards(albums: HomeAlbums(recentlyAdded: [album("a", added: now), album("b", added: older)]))
        #expect(mixed.last?.detail == .albums(2))
    }

    @Test func offlineTheCardsPlayWhatIsOnTheDevice() {
        let here = [
            track("a1", album: "new", number: 2), track("a2", album: "new", number: 1), track("b1", album: "old"),
        ]
        let cards = HomePlayNowCard.cardsOnPhone(
            mixes: [mix(songs: 4)],
            playNow: HomePlayNow(songTotal: 900, favorites: .init(count: 40), notHeardLately: .init(albumIDs: ["old"])),
            albums: HomeAlbums(recentlyAdded: [album("new", added: now), album("gone", added: now)]),
            favorites: [track("b1", album: "old"), track("elsewhere", album: "x")],
            tracks: here, listed: here, index: OnPhoneIndex(tracks: here))
        #expect(cards.map(\.id) == ["all-songs", "favorites", "not-heard-lately", "newest"])
        #expect(cards.map(\.detail) == [.songs(3), .songs(1), .songs(1), .songs(2)])
        #expect(cards.last?.songs?.map(\.id) == ["a2", "a1"])
    }

    @Test func nothingOnTheDeviceLeavesNoCards() {
        let cards = HomePlayNowCard.cardsOnPhone(
            mixes: [mix(songs: 4)], playNow: HomePlayNow(songTotal: 900, favorites: .init(count: 40)),
            albums: HomeAlbums(recentlyAdded: [album("new", added: now)]), favorites: [track("b1", album: "old")],
            tracks: [], listed: [], index: OnPhoneIndex())
        #expect(cards.isEmpty)
    }

    /// A card is the one playing while the queue has its name, so no two may share one.
    @Test func everyQueueHasItsOwnName() {
        let cards = cards(
            mixes: [mix(songs: 2)],
            playNow: HomePlayNow(songTotal: 1, favorites: .init(count: 1), notHeardLately: .init(albumIDs: ["old"])),
            albums: HomeAlbums(recentlyAdded: [album("new", added: now)]))
        #expect(Set(cards.map(\.context)).count == cards.count)
    }

    private func cards(
        mixes: [Mix] = [], playNow: HomePlayNow? = nil, albums: HomeAlbums = HomeAlbums()
    ) -> [HomePlayNowCard] {
        HomePlayNowCard.cards(mixes: mixes, playNow: playNow, albums: albums, now: now, calendar: calendar)
    }

    private func mix(songs: Int) -> Mix {
        Mix(
            id: "heavy-rotation", title: "Heavy Rotation", reason: "",
            tracks: (0..<songs).map { track("mix-\($0)", album: "mix") }, coverURLs: [])
    }

    private func album(_ id: String, added: Date?) -> AlbumSummary {
        AlbumSummary(id: id, title: "Album", artist: "Artist", dateAdded: added)
    }

    private func track(_ id: String, album: String, number: Int? = nil) -> PlayableTrack {
        PlayableTrack(id: id, title: "Song", artist: "Artist", albumId: album, trackNumber: number)
    }
}
