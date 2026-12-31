import Foundation
import SongbirdModels
import Testing

struct MixPresentationTests {
    @Test func emptyStoredMixesAreHidden() {
        let mixes = [storedMix("long-lost", state: .empty, count: 0)]

        #expect(mixes.filter(MixPresentation.showsOnHome).isEmpty)
        #expect([AllstarrMix]().filter(MixPresentation.showsOnHome).isEmpty)
    }

    @Test func storedMixFilteringPreservesReadyAndPendingMixesInOrder() {
        let mixes = [
            storedMix("empty-first", state: .empty, count: 0),
            storedMix("ready", state: .ready, count: 15),
            storedMix("building", state: .building, count: 0),
            storedMix("needs-listening", state: .needsListening, count: 0),
            storedMix("empty-last", state: .empty, count: 0),
        ]

        let visible = mixes.filter(MixPresentation.showsOnHome)

        #expect(visible.map(\.id) == ["ready", "building", "needs-listening"])
    }

    @Test(arguments: [
        "",
        " \t\n ",
        "Heavy Rotation",
        " heavy ROTATION ",
        "HeavyRotation",
        "Made for you · Heavy Rotation",
        "  MADE  FOR\tYOU · heavy\nrotation  ",
        "Made for you·Heavy\u{00A0}Rotation",
        "Made for you · ",
    ])
    func emptyAndRepeatedMixReasonsAreOmitted(reason: String) {
        #expect(MixPresentation.reason(reason, title: " Heavy  Rotation ") == nil)
    }

    @Test(arguments: [
        "Your most played, last 30 days",
        "Made for you · Your most played, last 30 days",
        "Heavy Rotation from last month",
        "More Heavy Rotation",
        "Favorites · Made for you · Heavy Rotation",
        "Made for you",
    ])
    func meaningfulMixReasonsArePreserved(reason: String) {
        #expect(MixPresentation.reason(reason, title: "Heavy Rotation") == reason)
    }

    @Test func meaningfulMixReasonsTrimSurroundingWhitespace() {
        #expect(
            MixPresentation.reason(
                " \nYour most played, last 30 days\t ", title: "Heavy Rotation"
            ) == "Your most played, last 30 days")
    }

    @Test func mosaicsNeedFourDifferentCoversOrShowOneBigCover() {
        let covers = (1...5).map { URL(string: "https://music.example/Items/album-\($0)/Images/Primary")! }

        #expect(MixPresentation.mosaicCovers(covers) == Array(covers.prefix(4)))
        #expect(
            MixPresentation.mosaicCovers([covers[0], covers[0], covers[1], covers[2], covers[0], covers[3]])
                == Array(covers.prefix(4)))
        // Three different covers, however often they repeat, make one big cover.
        #expect(MixPresentation.mosaicCovers([covers[1], covers[0], covers[1], covers[2], covers[0]]) == [covers[1]])
        #expect(MixPresentation.mosaicCovers([covers[2]]) == [covers[2]])
        #expect(MixPresentation.mosaicCovers([]).isEmpty)
    }

    @Test func anAlbumGivesOneCoverHoweverManyAddressesItsSongsHave() throws {
        func track(_ id: String, album: String?, cover: String? = nil) throws -> PlayableTrack {
            PlayableTrack(
                id: id, title: id, artist: "Ada Mirren", albumId: album,
                artworkURL: try #require(URL(string: "https://music.example.com/cover/\(cover ?? id)")))
        }
        let songs = [
            try track("one", album: "rivers"), try track("two", album: "rivers"), try track("three", album: "lanterns"),
            // Without an album only the address tells pictures apart.
            try track("four", album: nil, cover: "loose"), try track("five", album: nil, cover: "loose"),
            PlayableTrack(id: "six", title: "six", artist: "Ada Mirren", albumId: "bare"),
        ]

        #expect(MixPresentation.albumCovers(songs).map(\.lastPathComponent) == ["one", "three", "loose"])
    }

    /// Made for you is in a new order each day: the same all day and whoever asks, different on other days, locked
    /// mixes last, and Just Dropped stepping aside where New releases is on the page.
    @Test func madeForYouIsInANewOrderEachDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        func at(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
        }
        let kinds = [
            "on-repeat", "rewind", "release-radar", "discover-weekly", "chill", "focus", "workout", "party", "sleep",
        ]
        let mixes =
            kinds.map { storedMix($0, state: .ready, count: 30) } + [
                storedMix("locked", state: .needsListening, count: 0)
            ]
        func order(_ day: Date, releases: Bool = false) -> [String] {
            MixPresentation.madeForYou(mixes, showsNewReleases: releases, on: day, calendar: calendar) { $0 }.map(\.id)
        }

        let morning = order(at(19, 8))
        #expect(morning == order(at(19, 23)))
        #expect(Set(morning) == Set(kinds + ["locked"]) && morning.last == "locked")
        // Over a week the row leads with more than one mix, and no two days in a row read the same.
        let week = (19...25).map { order(at($0, 12)) }
        #expect(Set(week.map(\.first)).count >= 3)
        #expect(zip(week, week.dropFirst()).allSatisfy { $0 != $1 })
        // The rest keep their day's order when Just Dropped steps aside.
        #expect(order(at(19, 8), releases: true) == morning.filter { $0 != "release-radar" })
        #expect(MixPresentation.isNewReleasesMix(mixes[2]) && !MixPresentation.isNewReleasesMix(mixes[0]))
    }

    private func storedMix(_ id: String, state: AllstarrMix.State, count: Int, updatedAt: Date? = nil) -> AllstarrMix {
        AllstarrMix(
            id: id, kind: id, name: id, description: "Made for you · \(id)", state: state,
            itemCount: count, duration: 0, updatedAt: updatedAt, coverURL: nil, inApps: true, playlistId: nil
        )
    }
}
