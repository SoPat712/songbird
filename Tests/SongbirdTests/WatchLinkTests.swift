import Foundation
import Testing
import WatchLink

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let song = WatchSong(
    id: "s1", title: "Two Moons Over Ohio", artist: "Juno Reyes", album: "Paper Moons",
    artwork: "https://music.example/Items/s1/Images/Primary?fillWidth=600&tag=a", duration: 214
)
private let nextSong = WatchSong(id: "s2", title: "Long Lost", artist: "Ada Mirren")
private let entryID = UUID()

private func state(
    position: TimeInterval = 30, at date: Date = start, rate: Double = 1, sentAt: Date? = nil
) -> WatchPhoneState {
    WatchPhoneState(
        account: .ready,
        nowPlaying: WatchNowPlaying(
            song: song, entryID: UUID(uuidString: "6B1E6C3A-5D51-4C55-9C4B-3E0F0C6F0A11"), isPlaying: rate > 0,
            anchor: WatchPlaybackAnchor(position: position, date: date, rate: rate), isSaved: false,
            lyrics: .available(revision: "r1"), canGoNext: true, source: "Heavy Rotation"
        ),
        upNext: [WatchQueueEntry(id: entryID, song: nextSong)], upNextCount: 12, sentAt: sentAt ?? date
    )
}

struct WatchWireTests {
    @Test func stateRoundTrips() throws {
        let original = state()
        #expect(try WatchWire.decode(WatchPhoneState.self, from: WatchWire.encode(original)) == original)
    }

    @Test func whyNothingPlaysTravelsAndIsNews() throws {
        let playing = state()
        var waiting = playing
        waiting.nowPlaying?.trouble = .waitingForConnection
        #expect(try WatchWire.decode(WatchPhoneState.self, from: WatchWire.encode(waiting)) == waiting)
        #expect(!playing.isEquivalent(to: waiting))
        var publisher = WatchStatePublisher()
        #expect(try publisher.payload(for: playing) != nil)
        #expect(try publisher.payload(for: waiting) != nil)
        #expect(try publisher.payload(for: waiting) == nil)
    }

    @Test func signedOutStateRoundTrips() throws {
        let original = WatchPhoneState(account: .signedOut, sentAt: start)
        let decoded = try WatchWire.decode(WatchPhoneState.self, from: WatchWire.encode(original))
        #expect(decoded == original)
        #expect(decoded.nowPlaying == nil)
    }

    @Test(arguments: [
        WatchRequest.state,
        .command(.setPlaying(true)),
        .command(.setPlaying(false)),
        .command(.next(from: nil)),
        .command(.next(from: UUID(uuidString: "6B1E6C3A-5D51-4C55-9C4B-3E0F0C6F0A11"))),
        .command(.previous),
        .command(.seek(to: 61.5, songID: "s1")),
        .command(.jump(to: UUID(uuidString: "0F4D5A6E-1B2C-4D3E-8F9A-0B1C2D3E4F50")!)),
        .command(.setSaved(true, songID: "s1")),
        .command(
            .play(
                WatchCollection(kind: .playlist, id: "p1", title: "Heavy Rotation"), index: 3, songID: "s4",
                shuffle: false)),
        .command(
            .play(WatchCollection(kind: .album, id: "a1", title: "Paper Moons"), index: nil, songID: nil, shuffle: true)
        ),
        .browse(.playlists(offset: 0)),
        .browse(.albums(offset: 40)),
        .browse(.artists(offset: 80)),
        .browse(.album(id: "a1", offset: 0)),
        .browse(.playlist(id: "p1", offset: 40)),
        .browse(.artist(id: "r1", offset: 0)),
        .lyrics(songID: "s1"),
        .artwork(url: "https://music.example/Items/a1/Images/Primary", pixels: 80),
    ])
    func requestsAndCommandsDecodeAsSent(_ request: WatchRequest) throws {
        #expect(try WatchWire.decode(WatchRequest.self, from: WatchWire.encode(request)) == request)
    }

    @Test func repliesRoundTrip() throws {
        let page = WatchBrowsePage(
            items: [
                WatchBrowseItem(
                    collection: WatchCollection(kind: .album, id: "a1", title: "Paper Moons"), subtitle: "Juno Reyes")
            ],
            offset: 0, total: 1
        )
        for reply in [
            WatchReply.state(state()), .page(page), .lyricsLoading, .noLyrics, .failed(.offline),
            .failed(.signInExpired), .failed(.serverTooOld),
        ] {
            #expect(try WatchWire.decode(WatchReply.self, from: WatchWire.encode(reply)) == reply)
        }
    }

    @Test func coversTravelAsRawBytes() throws {
        var generator = SystemRandomNumberGenerator()
        // JPEG data barely compresses; random bytes stand in for it.
        let jpeg = Data((0..<4_000).map { _ in UInt8.random(in: 0...255, using: &generator) })
        let encoded = try WatchWire.encode(WatchReply.artwork(jpeg))

        #expect(encoded.count < jpeg.count + 200)
        #expect(try WatchWire.decode(WatchReply.self, from: encoded) == .artwork(jpeg))
    }

    @Test func largePayloadsAreCompressed() throws {
        let lines = (0..<200).map {
            WatchLyrics.Line(
                start: Double($0) * 3,
                pieces: [WatchLyrics.Piece("Line \($0): meet me by the river, watch the evening turn to gold")])
        }
        let reply = WatchReply.lyrics(WatchLyrics(songID: "s1", timing: .line, lines: lines))
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let plain = try encoder.encode(reply)
        let encoded = try WatchWire.encode(reply)

        #expect(encoded.first.map { $0 & 0x0F } == 1)
        #expect(encoded.count < plain.count / 2)
        #expect(try WatchWire.decode(WatchReply.self, from: encoded) == reply)
    }

    @Test func otherProtocolVersionsAreRefused() throws {
        var data = try WatchWire.encode(WatchRequest.state)
        data[data.startIndex] = (WatchLink.version + 1) << 4

        #expect(throws: WatchWireError.unsupportedVersion(WatchLink.version + 1)) {
            try WatchWire.decode(WatchRequest.self, from: data)
        }
    }

    @Test func emptyAndGarbledMessagesAreRefused() {
        #expect(throws: WatchWireError.malformed) { try WatchWire.decode(WatchRequest.self, from: Data()) }
        #expect(throws: WatchWireError.malformed) {
            try WatchWire.decode(WatchRequest.self, from: Data([WatchLink.version << 4 | 1, 1, 2, 3]))
        }
        #expect(throws: (any Error).self) {
            try WatchWire.decode(WatchRequest.self, from: Data([WatchLink.version << 4, 1, 2, 3]))
        }
    }
}

struct WatchCommandTests {
    @Test func playStartsFromTheRowThatStillHoldsTheSong() {
        #expect(WatchCommand.startIndex(2, songID: "c", in: ["a", "b", "c"]) == 2)
        #expect(WatchCommand.startIndex(1, songID: nil, in: ["a", "b", "c"]) == 1)
    }

    @Test func playFollowsASongThatMoved() {
        #expect(WatchCommand.startIndex(0, songID: "c", in: ["a", "b", "c"]) == 2)
        #expect(WatchCommand.startIndex(9, songID: "b", in: ["a", "b", "c"]) == 1)
    }

    @Test func playWithoutARowStartsWherever() {
        #expect(WatchCommand.startIndex(nil, songID: nil, in: ["a", "b"]) == nil)
        #expect(WatchCommand.startIndex(5, songID: nil, in: ["a", "b"]) == nil)
        #expect(WatchCommand.startIndex(0, songID: "gone", in: ["a", "b"]) == nil)
    }
}

struct WatchStatePublisherTests {
    @Test func unchangedStateSendsNothing() throws {
        var publisher = WatchStatePublisher()
        #expect(try publisher.payload(for: state()) != nil)
        #expect(try publisher.payload(for: state()) == nil)
    }

    @Test func aLaterStateOnTheSameCourseSendsNothing() throws {
        var publisher = WatchStatePublisher()
        _ = try publisher.payload(for: state())
        // Five seconds on, the playhead is where the first anchor says it would be.
        #expect(try publisher.payload(for: state(position: 35, at: start + 5)) == nil)
        // Paused, a later state with the same position is the same.
        _ = try publisher.payload(for: state(rate: 0))
        #expect(try publisher.payload(for: state(rate: 0, sentAt: start + 60)) == nil)
    }

    @Test func driftWithinAQuarterSecondSendsNothing() throws {
        var publisher = WatchStatePublisher()
        _ = try publisher.payload(for: state())
        #expect(try publisher.payload(for: state(position: 35.2, at: start + 5)) == nil)
    }

    @Test func seekPauseAndSongChangesSend() throws {
        var publisher = WatchStatePublisher()
        _ = try publisher.payload(for: state())
        #expect(try publisher.payload(for: state(position: 90, at: start + 5)) != nil)
        #expect(try publisher.payload(for: state(position: 90, at: start + 5, rate: 0)) != nil)

        var saved = state(position: 90, at: start + 5, rate: 0)
        saved.nowPlaying?.isSaved = true
        #expect(try publisher.payload(for: saved) != nil)

        var otherSong = saved
        otherSong.nowPlaying?.song = nextSong
        #expect(try publisher.payload(for: otherSong) != nil)

        var lyricsLoaded = otherSong
        lyricsLoaded.nowPlaying?.lyrics = .available(revision: "r2")
        #expect(try publisher.payload(for: lyricsLoaded) != nil)
    }

    @Test func queueChangesSend() throws {
        var publisher = WatchStatePublisher()
        _ = try publisher.payload(for: state())
        var shorter = state()
        shorter.upNext = []
        #expect(try publisher.payload(for: shorter) != nil)
        var count = shorter
        count.upNextCount = 3
        #expect(try publisher.payload(for: count) != nil)
    }

    @Test func signingOutSendsOnce() throws {
        var publisher = WatchStatePublisher()
        _ = try publisher.payload(for: state())
        #expect(try publisher.payload(for: WatchPhoneState(account: .signedOut, sentAt: start)) != nil)
        #expect(try publisher.payload(for: WatchPhoneState(account: .signedOut, sentAt: start + 30)) == nil)
    }

    @Test func anotherAccountIsNews() throws {
        var publisher = WatchStatePublisher()
        var mine = state()
        mine.accountID = UUID()
        _ = try publisher.payload(for: mine)
        #expect(try publisher.payload(for: mine) == nil)
        var theirs = mine
        theirs.accountID = UUID()
        #expect(try publisher.payload(for: theirs) != nil)
    }

    @Test func resetSendsTheSameStateAgain() throws {
        var publisher = WatchStatePublisher()
        _ = try publisher.payload(for: state())
        publisher.reset()
        #expect(try publisher.payload(for: state()) != nil)
    }
}

struct WatchKnownMusicTests {
    @Test func musicEndsAfterTheSongAndEveryKnownOneBehindIt() {
        var state = state(position: 200)
        state.upNext = [WatchQueueEntry(id: entryID, song: song), WatchQueueEntry(id: UUID(), song: song)]
        #expect(state.knownMusicEnds == start + 14 + 214 + 214)
        state.upNext = []
        #expect(state.knownMusicEnds == start + 14)
    }

    @Test func nothingIsSaidWithoutEveryLengthOrWhilePaused() {
        #expect(state().knownMusicEnds == nil)
        #expect(state(rate: 0).knownMusicEnds == nil)
    }
}

struct WatchLyricChangeTests {
    /// A date keeps less than the position it stands for: half of all lines came back a hair before their own start,
    /// where the line before them is still the current one.
    @Test func everyChangeWakesInsideItsOwnLine() {
        let lines = (0..<400).map { WatchLyrics.Line(start: Double($0) * 1.0371, pieces: [WatchLyrics.Piece("la")]) }
        let lyrics = WatchLyrics(
            songID: "s1", timing: .line, lines: lines,
            cues: lines.indices.map { WatchLyrics.Cue(at: Double($0) * 1.0371, line: $0) })
        let anchor = WatchPlaybackAnchor(position: 0.3713, date: start + 0.1234567, rate: 1)
        let dates = lyrics.changeDates(from: anchor.date, anchor: anchor)
        #expect(dates.count == lines.count)
        for (index, date) in dates.enumerated() {
            #expect(lyrics.moment(at: anchor.position(at: date)) == .line(index))
        }
    }

    @Test func pausedLyricsAreDrawnOnce() {
        let lyrics = WatchLyrics(
            songID: "s1", timing: .line, lines: [WatchLyrics.Line(start: 5, pieces: [WatchLyrics.Piece("la")])],
            cues: [WatchLyrics.Cue(at: 5, line: 0)])
        let anchor = WatchPlaybackAnchor(position: 1, date: start, rate: 0)
        #expect(lyrics.changeDates(from: start, anchor: anchor) == [start])
    }
}

struct WatchPlaybackAnchorTests {
    private let anchor = WatchPlaybackAnchor(position: 30, date: start, rate: 1)

    @Test func playheadMovesWithTheClock() {
        #expect(anchor.position(at: start + 12.5) == 42.5)
    }

    @Test func aWatchClockBehindThePhoneDoesNotRewind() {
        #expect(anchor.position(at: start - 2) == 30)
    }

    @Test func pausedPlayheadStays() {
        let paused = anchor.moving(false, from: start + 10)
        #expect(paused.rate == 0)
        #expect(paused.position(at: start + 100) == 40)
        #expect(paused.date(reaching: 50) == nil)
        #expect(paused.moving(true, from: start + 100).position(at: start + 101) == 41)
    }

    @Test func datesWhenThePlayheadReachesAPosition() {
        #expect(anchor.date(reaching: 45) == start + 15)
        #expect(anchor.date(reaching: 10) == start)
    }

    @Test func badValuesAreClamped() {
        let anchor = WatchPlaybackAnchor(position: -.infinity, date: start, rate: .nan)
        #expect(anchor.position == 0)
        #expect(anchor.rate == 0)
    }
}

struct WatchPagingTests {
    private let items = (0..<100).map {
        WatchBrowseItem(collection: WatchCollection(kind: .playlist, id: "p\($0)", title: "Mix \($0)"))
    }

    @Test func firstPagePointsAtTheNext() {
        let page = WatchPaging.page(items: items, offset: 0)
        #expect(page.items.map(\.collection.id) == (0..<40).map { "p\($0)" })
        #expect(page.total == 100)
        #expect(page.nextOffset == 40)
    }

    @Test func lastPageEndsTheList() {
        let page = WatchPaging.page(items: items, offset: 80)
        #expect(page.items.count == 20)
        #expect(page.nextOffset == nil)
    }

    @Test func offsetsOutsideTheListAreSafe() {
        #expect(WatchPaging.page(items: items, offset: 140).rowCount == 0)
        #expect(WatchPaging.page(items: items, offset: 140).nextOffset == nil)
        #expect(WatchPaging.page(items: items, offset: -5).items.first?.collection.id == "p0")
        #expect(WatchPaging.rows(of: [1, 2, 3], offset: 1, limit: 0).isEmpty)
    }

    @Test func serverPagedRepliesNeverStall() {
        let page = WatchBrowsePage(songs: [nextSong], offset: 40, total: 85)
        #expect(page.nextOffset == 41)
        // An empty page before the reported end means the list shrank; paging stops rather than asking forever.
        #expect(WatchBrowsePage(offset: 40, total: 85).nextOffset == nil)
    }

    @Test func requestsContinueFromAnOffset() {
        #expect(WatchBrowseRequest.playlist(id: "p1", offset: 0).from(40) == .playlist(id: "p1", offset: 40))
        #expect(WatchBrowseRequest.albums(offset: 0).from(80).offset == 80)
    }

    @Test func pagesShrinkToFitTheMessageBudget() throws {
        // Unique, barely compressible titles make every row cost real bytes.
        let songs = (0..<40).map { index in
            WatchSong(id: "s\(index)", title: (0..<40).map { _ in UUID().uuidString }.joined(), artist: "Ada Mirren")
        }
        let page = WatchBrowsePage(songs: songs, offset: 40, total: 200)
        let fitted = WatchPaging.fitting(page, budget: 8 * 1_024)

        #expect(fitted.rowCount > 0)
        #expect(fitted.rowCount < songs.count)
        #expect(try WatchWire.encode(WatchReply.page(fitted)).count <= 8 * 1_024)
        #expect(fitted.songs == Array(songs.prefix(fitted.rowCount)))
        #expect(fitted.nextOffset == 40 + fitted.rowCount)
    }

    @Test func aPageKeepsOneRowEvenWhenItIsTooLarge() {
        let page = WatchBrowsePage(
            songs: [WatchSong(id: "s", title: String(repeating: "x", count: 4_000), artist: "")], offset: 0, total: 2)
        #expect(WatchPaging.fitting(page, budget: 64).rowCount == 1)
    }

    @Test func smallPagesAreUntouched() {
        let page = WatchPaging.page(items: items, offset: 0)
        #expect(WatchPaging.fitting(page) == page)
    }
}
