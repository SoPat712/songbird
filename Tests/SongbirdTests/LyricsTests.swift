import AllstarrAPI
import Foundation
import HTTPTypes
import LyricsKit
import OpenAPIRuntime
import ServerKit
import Testing

struct LyricsTests {
    @Test func jellyfinCuesUseUTF16RangesAndAbsoluteTicks() {
        let lyrics = LyricsParser.jellyfin(lines: [
            .init(
                text: "Hi 🌙 moon", startTicks: 100_000_000,
                cues: [
                    .init(position: 0, endPosition: 2, startTicks: 100_000_000, endTicks: 105_000_000),
                    .init(position: 3, endPosition: 5, startTicks: 105_000_000, endTicks: 110_000_000),
                    .init(position: 6, endPosition: 10, startTicks: 110_000_000, endTicks: 125_000_000),
                ]),
            .init(text: "Next line", startTicks: 130_000_000),
        ])
        #expect(lyrics.timing == .word)
        #expect(lyrics.lines[0].start == 10)
        #expect(lyrics.lines[0].end == 13)
        #expect(
            lyrics.lines[0].words == [
                LyricWord(start: 10, end: 10.5, text: "Hi"),
                LyricWord(start: 10.5, end: 11, text: "🌙"),
                LyricWord(start: 11, end: 12.5, text: "moon"),
            ])
    }

    @Test func jellyfinInfersMissingCueAndLineEndsAndRejectsInvalidRanges() {
        let lyrics = LyricsParser.jellyfin(lines: [
            .init(
                text: "one two",
                cues: [
                    .init(position: 0, endPosition: nil, startTicks: 10_000_000, endTicks: nil),
                    .init(position: 4, endPosition: nil, startTicks: 20_000_000, endTicks: nil),
                    .init(position: -1, endPosition: 2, startTicks: 0, endTicks: nil),
                    .init(position: 100, endPosition: 110, startTicks: 0, endTicks: nil),
                ]),
            .init(text: "next", startTicks: 40_000_000),
        ])
        #expect(lyrics.lines[0].start == 1)
        #expect(lyrics.lines[0].end == 4)
        #expect(
            lyrics.lines[0].words == [
                LyricWord(start: 1, end: 2, text: "one "), LyricWord(start: 2, end: 4, text: "two"),
            ])
        let splitSurrogate = LyricsParser.jellyfin(lines: [
            .init(text: "🌙", startTicks: 0, cues: [.init(position: 0, endPosition: 1, startTicks: 0, endTicks: 1)])
        ])
        #expect(splitSurrogate.lines[0].words.isEmpty)
    }

    @Test func jellyfinDistinguishesLineAndPlainTiming() {
        #expect(LyricsParser.jellyfin(lines: [.init(text: "line", startTicks: 0)]).timing == .line)
        #expect(LyricsParser.jellyfin(lines: [.init(text: "plain")]).timing == .plain)
        #expect(LyricsParser.jellyfin(lines: []).lines.isEmpty)
        let offset = LyricsParser.jellyfin(lines: [.init(text: "line", startTicks: 10_000_000)], offsetTicks: 5_000_000)
        #expect(offset.lines[0].start == 1.5)
    }

    @Test func lrcSortsRepeatedTimesAndAppliesOffset() {
        let lyrics = LyricsParser.lrc(
            """
            [ar:Example]
            [ti:Song]
            [offset:-250]
            [00:05.50][00:10.500]Again
            [00:01.25]First
            [00:08.00]Between
            """, sourceName: "Library")
        #expect(lyrics.timing == .line)
        #expect(lyrics.sourceName == "Library")
        #expect(lyrics.lines.map(\.text) == ["First", "Again", "Between", "Again"])
        #expect(lyrics.lines.map(\.start) == [1, 5.25, 7.75, 10.25])
        #expect(lyrics.lines.map(\.end) == [5.25, 7.75, 10.25, nil])
        #expect(lyrics.lines.map(\.id) == [0, 1, 2, 3])
    }

    @Test func enhancedLRCMapsWordsAndTerminalTimestamp() {
        let lyrics = LyricsParser.lrc(
            """
            [offset:100]
            [00:10.00][00:20.00]<00:10.00>Hello <00:10.50>world<00:11.00>
            [00:25.00]Next
            """)
        #expect(lyrics.timing == .word)
        #expect(lyrics.lines[0].text == "Hello world")
        #expect(
            lyrics.lines[0].words == [
                LyricWord(start: 10.1, end: 10.6, text: "Hello "), LyricWord(start: 10.6, end: 11.1, text: "world"),
            ])
        #expect(lyrics.lines[0].end == 11.1)
        #expect(
            lyrics.lines[1].words == [
                LyricWord(start: 20.1, end: 20.6, text: "Hello "), LyricWord(start: 20.6, end: 21.1, text: "world"),
            ])
        #expect(lyrics.lines[1].end == 21.1)
    }

    @Test func enhancedLRCInfersFinalWordEndFromNextLine() {
        let lyrics = LyricsParser.lrc("[00:01]<00:01>one <00:02>two\n[00:04]next")
        #expect(lyrics.lines[0].words.last?.end == 4)
        let plain = LyricsParser.lrc("First line\n\nSecond <not a timestamp> line")
        #expect(plain.timing == .plain)
        #expect(plain.lines.map(\.text) == ["First line", "Second <not a timestamp> line"])
    }

    @Test func richLyricsPreserveBackgroundOverlapAndSinger() {
        let lyrics = LyricsParser.rich(
            lines: [
                .init(startMs: 1_000, text: "Lead", singer: "Juno", words: [.init(startMs: 1_000, text: "Lead")]),
                .init(
                    startMs: 1_500, endMs: 3_500, text: "Echo", part: .background, singer: "Ada",
                    words: [.init(startMs: 1_500, endMs: 3_500, text: "Echo")]),
                .init(startMs: 4_000, text: "Next", singer: "Ada"),
            ], timing: .word, sourceName: "lrc.red")
        #expect(lyrics.sourceName == "lrc.red")
        #expect(lyrics.lines[0].end == 4)
        #expect(lyrics.lines[0].words[0].end == 4)
        #expect(lyrics.lines[1].part == .background)
        #expect(lyrics.lines[1].singer == "Ada")
        let timeline = LyricsTimeline(lyrics: lyrics)
        #expect(timeline.currentLineIndex(at: 2) == 0)
        #expect(timeline.isLineActive(lineIndex: 1, at: 2))
        #expect(!timeline.isLineActive(lineIndex: 1, at: 3.5))
        #expect(timeline.currentLineIndex(at: 4) == 2)
    }

    @Test func timelineUsesHalfOpenIntervalsAndClampsProgress() {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(
                    id: 0, start: 1, end: 3, text: "One two",
                    words: [LyricWord(start: 1, end: 2, text: "One"), LyricWord(start: 2, end: 3, text: "two")]),
                LyricLine(id: 1, start: 4, end: 5, text: "Three", words: [LyricWord(start: 4, end: 4, text: "Three")]),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        #expect(timeline.currentLineIndex(at: 0.99) == nil)
        #expect(timeline.currentLineIndex(at: 1) == 0)
        #expect(timeline.currentLineIndex(at: 3) == nil)
        #expect(timeline.currentLineIndex(at: 4) == 1)
        #expect(timeline.currentLineIndex(at: 5) == nil)
        #expect(timeline.wordProgress(lineIndex: 0, at: 0) == [0, 0])
        #expect(timeline.wordProgress(lineIndex: 0, at: 1.5) == [0.5, 0])
        #expect(timeline.wordProgress(lineIndex: 0, at: 2) == [1, 0])
        #expect(timeline.wordProgress(lineIndex: 0, at: 99) == [1, 1])
        #expect(timeline.wordProgress(lineIndex: 1, at: 4) == [1])
        #expect(timeline.lineProgress(lineIndex: 0, at: 2) == 0.5)
        #expect(timeline.lineProgress(lineIndex: 0, at: 3) == 1)
        #expect(timeline.lineProgress(lineIndex: 0, at: -1) == 0)
        #expect(timeline.currentLineIndex(at: .nan) == nil)
        #expect(timeline.wordProgress(lineIndex: -1, at: 1).isEmpty)
        #expect(timeline.lineProgress(lineIndex: 99, at: 1) == 0)
    }

    @Test func timelineInfersEndsForDirectModelsAndRetainsSilence() {
        let timeline = LyricsTimeline(lyrics: LyricsParser.lrc("[00:01]First\n[00:03]\n[00:05]Next"))
        #expect(timeline.currentLineIndex(at: 2) == 0)
        #expect(timeline.currentLineIndex(at: 3) == nil)
        #expect(timeline.currentLineIndex(at: 4) == nil)
        #expect(timeline.currentLineIndex(at: 5) == 2)
        let direct = LyricsTimeline(
            lyrics: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 1, end: nil, text: "Lead"),
                    LyricLine(id: 1, start: 2, end: 4, text: "Echo", part: .background),
                    LyricLine(id: 2, start: 5, end: nil, text: "Next"),
                ]))
        #expect(direct.lineProgress(lineIndex: 0, at: 3) == 0.5)
        #expect(direct.currentLineIndex(at: 4.5) == 0)
        #expect(direct.currentLineIndex(at: 100) == 2)
        #expect(LyricsTimeline(lyrics: LyricsParser.lrc("Untimed")).currentLineIndex(at: 1) == nil)
    }

    @Test func backgroundCanOutlastLeadAndLatestOverlappingLeadWins() {
        let timeline = LyricsTimeline(
            lyrics: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 1, end: 3, text: "Lead"),
                    LyricLine(id: 1, start: 1.5, end: 5, text: "Echo", part: .background),
                    LyricLine(id: 2, start: 2, end: 4, text: "Duet"),
                ]))
        #expect(timeline.currentLineIndex(at: 1.5) == 0)
        #expect(timeline.currentLineIndex(at: 2) == 2)
        #expect(timeline.currentLineIndex(at: 4) == 1)
        #expect(timeline.currentLineIndex(at: 5) == nil)
        #expect(timeline.lineProgress(lineIndex: 1, at: 3.25) == 0.5)
    }

    /// The first singer's line went dark the moment the second one came in.
    @Test func bothVoicesOfADuetAreSungAtOnce() {
        let timeline = LyricsTimeline(
            lyrics: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 1, end: 5, text: "First voice", singer: "Juno"),
                    LyricLine(id: 1, start: 3, end: 8, text: "Second voice", singer: "Ada"),
                    LyricLine(id: 2, start: 8, end: 10, text: "Alone"),
                ]))
        #expect(timeline.linesSungAlong(at: 2).isEmpty)
        #expect(timeline.currentLineIndex(at: 3) == 1)
        #expect(timeline.linesSungAlong(at: 3) == [0])
        #expect(timeline.linesSungAlong(at: 5).isEmpty)
        #expect(timeline.linesSungAlong(at: 9).isEmpty)
    }

    /// Many files let a line end a little into the next one, or long after its last word. That is no second voice.
    @Test func looseLineEndsAreNoSecondVoice() {
        let timeline = LyricsTimeline(
            lyrics: Lyrics(
                timing: .word,
                lines: [
                    LyricLine(id: 0, start: 1, end: 3.3, text: "Loose"),
                    LyricLine(
                        id: 1, start: 3, end: 9, text: "Held", words: [LyricWord(start: 3, end: 4.9, text: "Held")]),
                    LyricLine(id: 2, start: 5, end: 8, text: "Next"),
                ]))
        #expect(timeline.linesSungAlong(at: 3.1).isEmpty)
        #expect(timeline.linesSungAlong(at: 5.5).isEmpty)
    }

    /// Short answers inside a held line took the page down, back up and down again, up to a second too early.
    @Test func thePageStaysWithAnAnswerInsideAHeldLine() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 14, end: 22, text: "Held", singer: "Juno"),
                LyricLine(id: 1, start: 15.5, end: 17.5, text: "Answer", singer: "Ada"),
                LyricLine(id: 2, start: 19, end: 20.5, text: "Second answer", singer: "Ada"),
                LyricLine(id: 3, start: 22.4, end: 25, text: "Next", singer: "Ada"),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let transition = LyricsLineTransition(lyrics: lyrics)
        func current(_ position: TimeInterval) -> Int? {
            let led = transition.selectionPosition(at: position)
            return timeline.currentLineIndex(at: led) ?? timeline.lastLeadIndex(at: led)
        }
        let seen = stride(from: 14.0, to: 25, by: 0.05).compactMap(current)
        #expect(seen == seen.sorted())
        #expect(current(18.9) == 1)
        #expect(current(19) == 2)
        #expect(current(21.9) == 2)
        #expect(current(22) == 3)
        #expect(timeline.linesSungAlong(at: 18) == [0])
        #expect(timeline.linesSungAlong(at: 21) == [0])
    }

    @Test func thePageGoesBackToAVoiceThatSingsOnAlone() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 1, end: 9, text: "Held"),
                LyricLine(id: 1, start: 2, end: 4, text: "Answer"),
                LyricLine(id: 2, start: 9.5, end: 12, text: "Next"),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let transition = LyricsLineTransition(lyrics: lyrics)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 2)) == 1)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 3.9)) == 1)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 4)) == 0)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 8.4)) == 0)
        // Between the two lines the held one stays, not the answer that began last.
        #expect(timeline.currentLineIndex(at: 9.2) == nil)
        #expect(timeline.lastLeadIndex(at: 9.2) == 0)
    }

    @Test func richRouteWinsAndUsesTheConnectionAuthentication() async throws {
        let transport = LyricsTestTransport(replies: [.init(json: richLyricsFixture)])
        let connection = lyricsConnection()
        let library = JellyfinLibrary(connection: connection, transport: transport)
        let lyrics = try #require(
            try await library.lyrics(itemId: "song-1", allstarrRich: true, richTransport: transport))
        #expect(lyrics.sourceName == "lrc.red")
        #expect(lyrics.timing == .word)
        #expect(lyrics.lines[0].start == 1)
        #expect(lyrics.lines[0].end == 4)
        #expect(lyrics.lines[0].words[0] == LyricWord(start: 1, end: 2, text: "Hello"))
        #expect(lyrics.lines[1].part == .background)
        #expect(lyrics.lines[1].singer == "Ada")
        #expect(lyrics.lines[2].singer == "second")
        let requests = await transport.requests
        #expect(requests.count == 1)
        #expect(requests[0].operationID == "getItemLyrics")
        #expect(requests[0].request.path == "/allstarr/v1/tracks/song-1/lyrics")
        #expect(requests[0].baseURL == connection.baseURL)
        #expect(requests[0].request.headerFields[.authorization] == connection.authorization)
        let titleMarkers = try #require(HTTPField.Name(AllstarrHeaders.titleMarkers))
        #expect(requests[0].request.headerFields[titleMarkers] == "none")
    }

    @Test(arguments: [
        LyricsTestReply(status: .notFound), .init(), .init(json: " \n\t"),
        .init(json: #"{"source":{"id":"library","name":"Library"},"format":"plain","lines":[]}"#),
    ])
    func missingRichLyricsFallBackToJellyfin(reply: LyricsTestReply) async throws {
        let transport = LyricsTestTransport(replies: [reply, .init(json: jellyfinLyricsFixture)])
        let library = JellyfinLibrary(connection: lyricsConnection(), transport: transport)
        let lyrics = try #require(
            try await library.lyrics(itemId: "song-1", allstarrRich: true, richTransport: transport))
        #expect(lyrics.sourceName == "your server")
        #expect(
            lyrics.lines[0].words == [
                LyricWord(start: 1, end: 2, text: "Hello"), LyricWord(start: 2, end: 3, text: "world"),
            ])
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["getItemLyrics", "GetLyrics"])
    }

    @Test func disablingRichRouteUsesOnlyJellyfinAndParsesRawLRC() async throws {
        let transport = LyricsTestTransport(replies: [
            .init(json: #"{"Lyrics":[{"Text":"[00:01.00]<00:01.00>Hello <00:02.00>world"},{"Text":"[00:03.00]Next"}]}"#)
        ])
        let library = JellyfinLibrary(connection: lyricsConnection(), transport: transport)
        let lyrics = try #require(try await library.lyrics(itemId: "song-1", allstarrRich: false))
        #expect(lyrics.timing == .word)
        #expect(lyrics.lines[0].text == "Hello world")
        #expect(lyrics.lines[0].words.last?.end == 3)
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["GetLyrics"])
    }

    /// allstarr's lyrics are read from their lyrics route alone: a server that doesn't announce it gives Jellyfin's
    /// lyrics, as a plain server does.
    @Test func withoutTheLyricsRouteOnlyJellyfinIsAsked() async throws {
        let transport = LyricsTestTransport(replies: [.init(json: jellyfinLyricsFixture)])
        let library = JellyfinLibrary(connection: lyricsConnection(trackLyrics: false), transport: transport)
        let lyrics = try #require(
            try await library.lyrics(itemId: "song-1", allstarrRich: true, richTransport: transport))
        #expect(lyrics.sourceName == "your server")
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["GetLyrics"])
    }

    @Test(arguments: [
        LyricsTestReply(status: .notFound), .init(json: #"{"Lyrics":[]}"#),
        .init(json: #"{"Lyrics":[{"Text":"   "}]}"#),
    ])
    func noLyricsReturnsNil(reply: LyricsTestReply) async throws {
        let transport = LyricsTestTransport(replies: [.init(status: .notFound), reply])
        let library = JellyfinLibrary(connection: lyricsConnection(), transport: transport)
        let lyrics = try await library.lyrics(itemId: "song-1", allstarrRich: true, richTransport: transport)
        #expect(lyrics == nil)
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["getItemLyrics", "GetLyrics"])
    }

    @Test func richAuthenticationErrorsDoNotFallBack() async throws {
        let transport = LyricsTestTransport(replies: [
            .init(status: .unauthorized, json: #"{"code":"Unauthorized","error":"Sign in"}"#)
        ])
        let library = JellyfinLibrary(connection: lyricsConnection(), transport: transport)
        await #expect(throws: (any Error).self) {
            _ = try await library.lyrics(itemId: "song-1", allstarrRich: true, richTransport: transport)
        }
        let requests = await transport.requests
        #expect(requests.count == 1)
    }

    /// A server between restarts said nothing about the song, so its lyrics are asked for again.
    @Test(arguments: [HTTPResponse.Status.serviceUnavailable, .badGateway], [false, true])
    func aBusyServersAnswerIsNoRefusal(status: HTTPResponse.Status, isRich: Bool) async throws {
        for json in [nil, #"{"code":"Unavailable","error":"Starting"}"#] {
            // The transport asks a few times before it hands the answer on.
            let transport = LyricsTestTransport(
                replies: Array(repeating: .init(status: status, json: json), count: 8))
            let library = JellyfinLibrary(connection: lyricsConnection(), transport: transport)
            do {
                _ = try await library.lyrics(itemId: "song-1", allstarrRich: isRich, richTransport: transport)
                Issue.record("A busy server gave lyrics")
            } catch {
                #expect(KeptLibraryWrites.isUnreachable(error), "\(error)")
            }
        }
    }

    /// The client hands a lost connection on wrapped in its own error.
    @Test func aLostConnectionIsToldFromARefusal() async throws {
        let transport = LyricsTestTransport(replies: [], failure: .notConnectedToInternet)
        let library = JellyfinLibrary(connection: lyricsConnection(), transport: transport)
        for isRich in [false, true] {
            do {
                _ = try await library.lyrics(itemId: "song-1", allstarrRich: isRich, richTransport: transport)
                Issue.record("Lyrics without a connection")
            } catch {
                #expect(error is ClientError)
                #expect(KeptLibraryWrites.isUnreachable(error))
            }
        }
    }
}

/// A connection to a server that announces a song's lyrics, unless `trackLyrics` is off.
private func lyricsConnection(trackLyrics: Bool = true) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
        deviceId: "device-1",
        userId: "user-1", isAllstarr: true, allstarrTrackLyrics: trackLyrics
    )
}

struct LyricsTestReply: Sendable {
    var status: HTTPResponse.Status = .ok
    var json: String?
}

private actor LyricsTestTransport: ClientTransport {
    struct Request: Sendable {
        let request: HTTPRequest
        let baseURL: URL
        let operationID: String
    }

    private var replies: [LyricsTestReply]
    private(set) var requests: [Request] = []

    private let failure: URLError.Code

    init(replies: [LyricsTestReply], failure: URLError.Code = .badServerResponse) {
        self.replies = replies
        self.failure = failure
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requests.append(Request(request: request, baseURL: baseURL, operationID: operationID))
        guard !replies.isEmpty else { throw URLError(failure) }
        let reply = replies.removeFirst()
        var response = HTTPResponse(status: reply.status)
        if let json = reply.json {
            response.headerFields[.contentType] = "application/json"
            return (response, HTTPBody(Data(json.utf8)))
        }
        return (response, nil)
    }
}

private let jellyfinLyricsFixture = #"""
    {"Metadata":{"Author":"Library"},"Lyrics":[
      {"Text":"Hello world","Start":10000000,"Cues":[
        {"Position":0,"EndPosition":5,"Start":10000000,"End":20000000},
        {"Position":6,"EndPosition":11,"Start":20000000,"End":30000000}
      ]},
      {"Text":"Next","Start":40000000}
    ]}
    """#

private let richLyricsFixture = #"""
    {"source":{"id":"lrc-red","name":"lrc.red"},"format":"word","lines":[
      {"startMs":1000,"text":"Hello world","part":"lead","singer":"Juno","words":[
        {"startMs":1000,"endMs":2000,"text":"Hello"},
        {"startMs":2000,"text":"world"}
      ]},
      {"startMs":1500,"endMs":3500,"text":"Echo","part":"background","singer":"Ada","words":[]},
      {"startMs":4000,"endMs":5000,"text":"Next","part":"lead","voice":"second","words":[]}
    ]}
    """#
