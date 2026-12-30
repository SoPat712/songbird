import Foundation
import LyricsKit
import SongbirdModels
import Testing

struct LinerNotesFactsTests {
    @Test func fullSleeveIncludesAlbumPositionLabelYearAndOrderedFacts() throws {
        var detail = makeDetail()
        detail.albumTitle = "Funk Wav Bounces Vol. 1"
        detail.trackNumber = 8
        detail.trackCount = 10
        detail.labels = ["Columbia", "Other label"]
        detail.year = 2017
        detail.releaseDate = try date(2017, 6, 30)
        detail.duration = 223
        detail.genres = ["Funk", "Pop"]
        detail.song.playCount = 70
        detail.lastPlayed = try date(2026, 11, 6)
        detail.dateAdded = try date(2026, 10, 12)
        detail.credits = [
            Credit(role: "Written by", names: ["Calvin Harris", "Pharrell Williams", "Katy Perry", "Big Sean"]),
            Credit(role: "Produced by", names: ["Calvin Harris"]),
        ]

        let facts = try makeFacts(detail)

        #expect(facts.album == "Funk Wav Bounces Vol. 1")
        #expect(facts.sleeveLine == "Track 8 of 10 · Columbia · 2017")
        #expect(facts.items.map(\.id) == [.length, .genre, .released, .yourPlays, .lastPlayed, .added])
        #expect(facts.items.map(\.label) == ["Length", "Genre", "Released", "Your plays", "Last played", "Added"])
        #expect(facts.items.map(\.value) == ["3:43", "Funk · Pop", "Jun 30, 2017", "70", "Nov 6", "Oct 12, 2026"])
        #expect(facts.credits.map(\.role) == ["Written by", "Produced by"])
        #expect(
            facts.credits.map(\.names) == ["Calvin Harris, Pharrell Williams, Katy Perry, Big Sean", "Calvin Harris"])
    }

    @Test func theShortTableNamesTheAlbumFirstAndTheGenreLast() throws {
        var detail = makeDetail()
        detail.albumTitle = "Funk Wav Bounces Vol. 1"
        detail.year = 2017
        detail.genres = ["Funk", "Pop"]
        detail.credits = [
            Credit(role: "Written by", names: ["Calvin Harris", "Katy Perry"]),
            Credit(role: "Produced by", names: ["Calvin Harris"]),
        ]

        let facts = try makeFacts(detail).mainFacts(locale: locale)

        #expect(facts.map(\.label) == ["Album", "Released", "Written by", "Produced by", "Genre"])
        #expect(
            facts.map(\.value) == [
                "Funk Wav Bounces Vol. 1", "2017", "Calvin Harris, Katy Perry", "Calvin Harris", "Funk · Pop",
            ])
        detail.albumTitle = nil
        detail.year = nil
        detail.genres = []
        detail.credits = []
        #expect(try makeFacts(detail).mainFacts(locale: locale).isEmpty)
    }

    @Test func playsStillOnTheirWayShowADashInsteadOfANumber() throws {
        var detail = makeDetail()
        detail.song.playCount = 5
        detail.lastPlayed = try date(2026, 11, 6)

        let facts = LinerNotesFacts(
            detail: detail, track: detail.song.track, now: try date(2026, 11, 7), calendar: calendar, locale: locale,
            awaitsPlays: true)

        #expect(facts.items.first { $0.id == .yourPlays }?.value == "—")
        #expect(facts.items.first { $0.id == .lastPlayed }?.value == "—")
    }

    @Test func creditsUseReadableRolesWithoutTheHeaderArtists() throws {
        var detail = makeDetail()
        detail.credits = [
            Credit(role: "AlbumArtist", names: ["Bruno Mars"]),
            Credit(role: "Artist", names: ["Bruno Mars"]),
            Credit(role: "Engineer", names: ["Ari Levine"]),
            Credit(role: "RemixArtist", names: ["Someone"]),
        ]

        let facts = try makeFacts(detail)

        #expect(facts.credits.map(\.role) == ["Engineered by", "Remix Artist"])
    }

    @Test func soundLoudnessAndLyricsFillTheThirdRow() throws {
        var detail = makeDetail()
        detail.quality = AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 44_100)
        detail.loudness = .lufs(-7.2)
        var lyrics = Lyrics(timing: .word, lines: [LyricLine(id: 0, start: 1, end: 2, text: "Stay")])
        lyrics.sourceName = "lrc.red"
        let now = try date(2026, 11, 7)

        let facts = LinerNotesFacts(
            detail: detail, track: detail.song.track, now: now, calendar: calendar, locale: locale, lyrics: lyrics)

        #expect(facts.items.suffix(3).map(\.id) == [.sound, .loudness, .lyrics])
        #expect(facts.items.suffix(3).map(\.value) == ["FLAC 24/44.1", "-7.2 LUFS", "Word-timed · lrc.red"])
    }

    @Test func lossySoundShowsTheBitrateAndGainIsSigned() throws {
        var detail = makeDetail()
        detail.quality = AudioQuality(codec: "aac", isLossless: false, bitrate: 256_000)
        detail.loudness = .gain(2.3)

        let facts = try makeFacts(detail)

        #expect(facts.items.first { $0.id == .sound }?.value == "AAC 256 kbps")
        #expect(facts.items.first { $0.id == .loudness }?.value == "+2.3 dB")
        #expect(!facts.items.contains { $0.id == .lyrics })
    }

    @Test func sleeveOmitsUnknownTrackCount() throws {
        var detail = makeDetail()
        detail.trackNumber = 8
        detail.labels = ["Columbia"]
        detail.year = 2017

        let facts = try makeFacts(detail)

        #expect(facts.sleeveLine == "Track 8 · Columbia · 2017")
    }

    @Test func sleeveOmitsUnknownLabel() throws {
        var detail = makeDetail()
        detail.trackNumber = 8
        detail.trackCount = 10
        detail.year = 2017

        let facts = try makeFacts(detail)

        #expect(facts.sleeveLine == "Track 8 of 10 · 2017")
    }

    @Test func sleeveOmitsUnknownYear() throws {
        var detail = makeDetail()
        detail.trackNumber = 8
        detail.trackCount = 10
        detail.labels = ["Columbia"]

        let facts = try makeFacts(detail)

        #expect(facts.sleeveLine == "Track 8 of 10 · Columbia")
    }

    @Test func sleeveHidesWhenAllPartsAreMissing() throws {
        var detail = makeDetail()
        detail.trackCount = 10
        detail.labels = [" "]

        let facts = try makeFacts(detail)

        #expect(facts.sleeveLine == nil)
        #expect(facts.album == nil)
    }

    @Test func albumPositionAndLengthFallBackToThePlayingTrack() throws {
        let track = PlayableTrack(
            id: "feels", title: "Feels", artist: "Calvin Harris",
            album: "Funk Wav Bounces Vol. 1", trackNumber: 8, duration: 223
        )
        var detail = makeDetail()
        detail.trackCount = 10

        let facts = try makeFacts(detail, track: track)

        #expect(facts.album == "Funk Wav Bounces Vol. 1")
        #expect(facts.sleeveLine == "Track 8 of 10")
        #expect(facts.items.first?.id == .length)
        #expect(facts.items.first?.value == "3:43")

        detail.albumTitle = "Album from details"
        detail.trackNumber = 3
        detail.duration = 180
        let preferred = try makeFacts(detail, track: track)

        #expect(preferred.album == "Album from details")
        #expect(preferred.sleeveLine == "Track 3 of 10")
        #expect(preferred.items.first?.value == "3:00")
    }

    @Test func missingGridItemsFlowInOrderAndListeningFactsRemain() throws {
        var detail = makeDetail()
        detail.genres = ["Funk", "Pop"]
        detail.dateAdded = try date(2026, 10, 12)

        let partial = try makeFacts(detail)

        #expect(partial.items.map(\.id) == [.genre, .yourPlays, .lastPlayed, .added])

        detail.genres = []
        detail.dateAdded = nil
        let minimal = try makeFacts(detail)

        #expect(minimal.items.map(\.id) == [.yourPlays, .lastPlayed])
        #expect(minimal.items.map(\.value) == ["0", "Not yet"])
    }

    @Test func lastPlayedUsesNotYetWithoutAPlayDate() throws {
        let facts = try makeFacts(makeDetail())

        #expect(facts.items.first { $0.id == .lastPlayed }?.value == "Not yet")
    }

    @Test func aPlayedSongWithoutADateSaysNothingAboutItsLastPlay() throws {
        var detail = makeDetail()
        detail.song.playCount = 31

        let facts = try makeFacts(detail)

        #expect(facts.items.map(\.id) == [.yourPlays])
        #expect(facts.items.map(\.value) == ["31"])
    }

    @Test func lastPlayedOmitsTheCurrentYear() throws {
        var detail = makeDetail()
        detail.lastPlayed = try date(2026, 11, 6)

        let facts = try makeFacts(detail)

        #expect(facts.items.first { $0.id == .lastPlayed }?.value == "Nov 6")
    }

    @Test func lastPlayedIncludesOtherYears() throws {
        var detail = makeDetail()
        detail.lastPlayed = try date(2025, 11, 6)

        let facts = try makeFacts(detail)

        #expect(facts.items.first { $0.id == .lastPlayed }?.value == "Nov 6, 2025")
    }

    @Test func lastPlayedUsesTheInjectedCalendarTimeZone() throws {
        var calendar = self.calendar
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: -5 * 3_600))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12)))
        var detail = makeDetail()
        detail.lastPlayed = try #require(ISO8601DateFormatter().date(from: "2026-01-01T01:00:00Z"))

        let facts = LinerNotesFacts(
            detail: detail, track: detail.song.track, now: now, calendar: calendar, locale: locale)

        #expect(facts.items.first { $0.id == .lastPlayed }?.value == "Dec 31, 2025")
    }

    @Test func releasedFallsBackToTheYear() throws {
        var detail = makeDetail()
        detail.year = 2017

        let facts = try makeFacts(detail)

        #expect(facts.sleeveLine == "2017")
        #expect(facts.items.first { $0.id == .released }?.value == "2017")
    }

    @Test func sleeveYearFallsBackToTheReleaseDate() throws {
        var detail = makeDetail()
        detail.releaseDate = try date(2017, 6, 30)

        let facts = try makeFacts(detail)

        #expect(facts.sleeveLine == "2017")
        #expect(facts.items.first { $0.id == .released }?.value == "Jun 30, 2017")

        detail.year = 2018
        let preferred = try makeFacts(detail)

        #expect(preferred.sleeveLine == "2018")
        #expect(preferred.items.first { $0.id == .released }?.value == "Jun 30, 2017")
    }

    @Test(arguments: [
        (0.0, "0:00"), (223.9, "3:43"), (3_599.0, "59:59"),
        (3_600.0, "1:00:00"), (3_723.0, "1:02:03"), (36_005.0, "10:00:05"),
    ])
    func lengthsIncludeHoursWhenNeeded(duration: TimeInterval, expected: String) throws {
        var detail = makeDetail()
        detail.duration = duration

        let facts = try makeFacts(detail)

        #expect(facts.items.first { $0.id == .length }?.value == expected)
    }

    @Test func playsUseTheInjectedLocale() throws {
        var detail = makeDetail()
        detail.song.playCount = 7_209
        let now = try date(2026, 11, 7)
        let facts = LinerNotesFacts(
            detail: detail, track: detail.song.track, now: now, calendar: calendar,
            locale: Locale(identifier: "de_DE")
        )

        #expect(facts.items.first { $0.id == .yourPlays }?.value == "7.209")
    }

    private var locale: Locale { Locale(identifier: "en_US") }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }

    private func makeDetail() -> SongDetail {
        SongDetail(
            song: LibraryTrack(track: PlayableTrack(id: "feels", title: "Feels", artist: "Calvin Harris")),
            albumTitle: nil, year: nil, quality: AudioQuality(codec: nil, isLossless: false),
            lastPlayed: nil, credits: [], genres: [], tags: []
        )
    }

    private func makeFacts(_ detail: SongDetail, track: PlayableTrack? = nil) throws -> LinerNotesFacts {
        let now = try date(2026, 11, 7)
        return LinerNotesFacts(
            detail: detail, track: track ?? detail.song.track, now: now, calendar: calendar, locale: locale)
    }
}
