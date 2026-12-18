import AllstarrAPI
import Foundation
import HTTPTypes
import LyricsKit
import OpenAPIRuntime
import SongbirdModels
import Testing

@testable import ServerKit

struct AllstarrVersionLyricsTests {
    @Test func sourceResponsesPreserveOptionalRankingAcrossBothSourceAPIs() async throws {
        let text = #"""
            {"sources":[
              {"sourceId":"ranked","format":"line","preview":"A line",
               "score":0.85,"rank":2,"reasons":["synced_lines","duration_fits","future_reason"]},
              {"sourceId":"manual","format":"word","preview":"Manual source",
               "score":null,"rank":null,"reasons":null},
              {"sourceId":"older","format":"plain","preview":"Older source"}
            ],"chosen":null,"revision":{"personal":null,"household":null}}
            """#
        let transport = VersionLyricsTransport(replies: [.init(text: text), .init(text: text)])
        let service = versionLyricsService(transport, features: versionLyricsFeatures)
        let versions = try #require(try await service.lyricsVersionSources(itemId: "song"))
        let sources = try #require(try await service.lyricsSources(itemId: "song"))
        #expect(versions.sources.map(\.id) == ["ranked", "manual", "older"])
        #expect(versions.sources.map(\.score) == [0.85, nil, nil])
        #expect(versions.sources.map(\.rank) == [2, nil, nil])
        #expect(versions.sources.map(\.reasons) == [["synced_lines", "duration_fits", "future_reason"], nil, nil])
        #expect(sources.sources.map(\.score) == versions.sources.map(\.score))
        #expect(sources.sources.map(\.rank) == versions.sources.map(\.rank))
        #expect(sources.sources.map(\.reasons) == versions.sources.map(\.reasons))
    }

    @Test func versionSourcesCarryTheServerStateAndIgnoreUnknownStates() async throws {
        let transport = VersionLyricsTransport(replies: [
            .init(
                text: #"""
                    {"sources":[
                      {"sourceId":"ready","format":"word","preview":"A line","state":"ready"},
                      {"sourceId":"pending","format":null,"preview":null,"state":"pending"},
                      {"sourceId":"missing","format":null,"preview":null,"state":"unavailable"},
                      {"sourceId":"future","format":null,"preview":null,"state":"queued"},
                      {"sourceId":"older","format":"plain","preview":"Older source"}
                    ],"chosen":null,"revision":{"personal":null,"household":null}}
                    """#)
        ])
        let service = versionLyricsService(transport, features: versionLyricsFeatures)
        let result = try #require(try await service.lyricsVersionSources(itemId: "song"))
        #expect(result.sources.map(\.state) == [.ready, .pending, .unavailable, nil, nil])
    }

    @Test func versionSourcesPreserveRecordingMetadataAndServerOrder() async throws {
        let transport = VersionLyricsTransport(replies: [
            .init(
                text: #"""
                    {"sources":[
                      {"sourceId":"lrclib:23076259","format":"line","preview":"Two moons",
                       "providerId":"lrclib","providerName":"LRCLIB","title":"Two Moons Over Ohio (Live)",
                       "artist":"Juno Reyes","album":"Night Drive (Live)","durationMs":271234},
                      {"sourceId":"lrclib:23076260","format":"plain","preview":"Another version"}
                    ],"chosen":{"sourceId":"lrclib:23076260","layer":"personal"},
                     "revision":{"personal":{"id":"pin","revision":7},"household":{"id":"home","revision":12}}}
                    """#)
        ])
        let service = versionLyricsService(transport, features: versionLyricsFeatures)
        let result = try #require(try await service.lyricsVersionSources(itemId: "song"))
        #expect(result.sources.map(\.id) == ["lrclib:23076259", "lrclib:23076260"])
        let source = try #require(result.sources.first)
        #expect(source.format == .line && source.preview == "Two moons")
        #expect(source.providerId == "lrclib" && source.providerName == "LRCLIB")
        #expect(source.title == "Two Moons Over Ohio (Live)" && source.artist == "Juno Reyes")
        #expect(source.album == "Night Drive (Live)" && source.duration == 271.234)
        #expect(result.chosen?.sourceId == "lrclib:23076260" && result.chosen?.layer == "personal")
        #expect(result.revision.personal == .init(id: "pin", revision: 7))
        #expect(result.revision.household == .init(id: "home", revision: 12))
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["getLyricsSources"])
    }

    @Test func versionListAsksForEveryVersionsLyricsAndFetchesOnlyTheOnesMissing() async throws {
        let transport = VersionLyricsTransport(replies: [
            .init(
                text: #"""
                    {"sources":[
                      {"sourceId":"lrclib:1","format":"word","preview":"Hello world","state":"ready",
                       "lyrics":{"source":{"id":"lrclib:1","name":"LRCLIB"},"format":"word","lines":[
                         {"startMs":1000,"endMs":2000,"text":"Hello world","part":"lead","words":[
                           {"startMs":1000,"endMs":1500,"text":"Hello"},{"startMs":1500,"endMs":2000,"text":"world"}]}]}},
                      {"sourceId":"lrclib:2","format":"line","preview":"Hello","state":"ready","lyrics":null},
                      {"sourceId":"lrc.red","format":null,"preview":null,"state":"pending","lyrics":null},
                      {"sourceId":"genius","format":null,"preview":null,"state":"unavailable"},
                      {"sourceId":"blank","format":"plain","preview":" ","state":"ready",
                       "lyrics":{"source":{"id":"blank","name":"Blank"},"format":"plain","lines":[{"text":" ","part":"lead","words":[]}]}},
                      {"sourceId":"older","format":"plain","preview":"Older source"}
                    ],"chosen":{"sourceId":"lrclib:1","layer":"automatic"},"revision":{"personal":null,"household":null}}
                    """#)
        ])
        let service = versionLyricsService(transport, features: versionLyricsFeatures)
        let result = try #require(try await service.lyricsVersionSources(itemId: "song"))

        let request = try #require(await transport.requests.first)
        let url = try #require(URL(string: "https://music.example" + (request.request.path ?? "")))
        #expect(url.path(percentEncoded: false) == "/allstarr/v1/tracks/song/lyrics/sources")
        #expect(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [
                URLQueryItem(name: "includeLyrics", value: "true")
            ])

        #expect(Set(result.lyrics.keys) == ["lrclib:1"])
        let inline = try #require(result.lyrics["lrclib:1"])
        #expect(inline.timing == .word && inline.sourceName == "LRCLIB")
        #expect(
            inline.lines.first?.words == [
                LyricWord(start: 1, end: 1.5, text: "Hello"), LyricWord(start: 1.5, end: 2, text: "world"),
            ])
        // Ready versions that came without lyrics (or with nothing readable) fall back to their own request;
        // pending and unavailable ones have nothing to fetch yet.
        #expect(result.idsNeedingLyrics == ["lrclib:2", "blank", "older"])
    }

    @Test func olderServersWithoutInlineLyricsFetchEveryReadyVersion() async throws {
        let transport = VersionLyricsTransport(replies: [
            .init(
                text: #"""
                    {"sources":[
                      {"sourceId":"lrclib:1","format":"word","preview":"Hello","state":"ready"},
                      {"sourceId":"lrc.red","format":"line","preview":"Hello"},
                      {"sourceId":"genius","format":null,"preview":null,"state":"unavailable"}
                    ],"chosen":null,"revision":{"personal":null,"household":null}}
                    """#)
        ])
        let service = versionLyricsService(transport, features: versionLyricsFeatures)
        let result = try #require(try await service.lyricsVersionSources(itemId: "song"))
        #expect(result.lyrics.isEmpty)
        #expect(result.idsNeedingLyrics == ["lrclib:1", "lrc.red"])
    }

    @Test(arguments: [
        #"{"sourceId":"lrcred","format":"word","preview":"A line"}"#,
        #"{"sourceId":"lrcred","format":"word","preview":"A line","providerId":null,"providerName":null,"title":null,"artist":null,"album":null,"durationMs":null}"#,
    ])
    func versionSourcesAcceptMissingAndNullMetadata(candidate: String) async throws {
        let text = "{\"sources\":[\(candidate)],\"chosen\":null,\"revision\":{\"personal\":null,\"household\":null}}"
        let transport = VersionLyricsTransport(replies: [.init(text: text), .init(text: text)])
        let service = versionLyricsService(transport, features: versionLyricsFeatures)
        let result = try #require(try await service.lyricsVersionSources(itemId: "song"))
        let source = try #require(result.sources.first)
        #expect(source.id == "lrcred" && source.format == .word && source.preview == "A line")
        #expect(source.providerId == nil && source.providerName == nil)
        #expect(source.title == nil && source.artist == nil && source.album == nil && source.duration == nil)
        #expect(source.score == nil && source.rank == nil && source.reasons == nil)
        let legacy = try #require(try await service.lyricsSources(itemId: "song"))
        #expect(legacy.sources == [.init(id: "lrcred", format: .word, preview: "A line")])
    }

    @Test func versionIdentifiersAndRevisionsPassUnchangedThroughPinAndClear() async throws {
        let transport = VersionLyricsTransport(replies: [
            .init(
                text:
                    #"{"chosen":{"sourceId":"lrclib:23076259","layer":"personal"},"revision":{"personal":{"id":"pin","revision":8},"household":null}}"#
            ),
            .init(
                text:
                    #"{"chosen":{"sourceId":"backend","layer":"automatic"},"revision":{"personal":null,"household":null}}"#
            ),
        ])
        let service = versionLyricsService(transport, features: versionLyricsFeatures)
        let revision = AllstarrLyricsRevision(personal: .init(id: "pin", revision: 7), household: nil)
        let pinned = try #require(
            try await service.pinLyricsSource(itemId: "song", sourceId: "lrclib:23076259", revision: revision))
        _ = try await service.clearLyricsSource(itemId: "song", revision: pinned.revision)
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["setLyricsSource", "clearLyricsSource"])
        let pin = try JSONDecoder().decode(VersionLyricsSelectionWrite.self, from: requests[0].body)
        #expect(pin.sourceId == "lrclib:23076259" && pin.expectedRevision == revision)
        let clear = try JSONDecoder().decode(VersionLyricsSelectionWrite.self, from: requests[1].body)
        #expect(clear.sourceId == nil && clear.expectedRevision == pinned.revision)
    }

    @Test func requestedVersionUsesAnAuthenticatedGETWithoutChangingSelection() async throws {
        let transport = VersionLyricsTransport(replies: [.init(text: versionLyricsFixture)])
        let connection = versionLyricsConnection()
        let service = versionLyricsService(transport)
        let sourceId = "lrc.red:recording/42+live?edit=1&v=2"
        let lyrics = try #require(try await service.lyrics(itemId: "song-1", sourceId: sourceId))
        #expect(lyrics.sourceName == "lrc.red")
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.operationID == "getItemLyrics")
        #expect(request.request.method == .get)
        #expect(request.body.isEmpty)
        let path = try #require(request.request.path)
        let url = try #require(URL(string: "https://music.example" + path))
        #expect(url.path(percentEncoded: false) == "/allstarr/v1/tracks/song-1/lyrics")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query == [URLQueryItem(name: "sourceId", value: sourceId)])
        #expect(request.baseURL == connection.baseURL)
        #expect(request.request.headerFields[.authorization] == connection.authorization)
        let titleMarkers = try #require(HTTPField.Name(AllstarrHeaders.titleMarkers))
        #expect(request.request.headerFields[titleMarkers] == "none")
    }

    @Test func richVersionPreservesTimingWordsAndOverlappingSingers() async throws {
        let transport = VersionLyricsTransport(replies: [.init(text: versionLyricsFixture)])
        let lyrics = try #require(
            try await versionLyricsService(transport).lyrics(itemId: "song", sourceId: "version-42"))
        #expect(lyrics.timing == .word)
        #expect(lyrics.sourceName == "lrc.red")
        #expect(lyrics.lines.count == 3)
        #expect(lyrics.lines[0].text == "Hello world")
        #expect(lyrics.lines[0].start == 1 && lyrics.lines[0].end == 4)
        #expect(lyrics.lines[0].part == .lead && lyrics.lines[0].singer == "Juno")
        #expect(
            lyrics.lines[0].words == [
                LyricWord(start: 1, end: 2, text: "Hello"),
                LyricWord(start: 2, end: 4, text: "world"),
            ])
        #expect(lyrics.lines[1].start == 1.5 && lyrics.lines[1].end == 3.5)
        #expect(lyrics.lines[1].part == .background && lyrics.lines[1].singer == "Ada")
        #expect(lyrics.lines[2].start == 4 && lyrics.lines[2].end == 5)
        #expect(lyrics.lines[2].singer == "second")
        let timeline = LyricsTimeline(lyrics: lyrics)
        #expect(timeline.currentLineIndex(at: 2) == 0)
        #expect(timeline.isLineActive(lineIndex: 1, at: 2))
    }

    @Test func unknownFormatInfersTimingAndEmptySourceNameUsesServerLabel() async throws {
        let transport = VersionLyricsTransport(replies: [
            .init(
                text: #"""
                    {"source":{"id":"version","name":" \n "},"format":"future-format","lines":[
                      {"startMs":1250,"endMs":2750,"text":"A line","part":"lead","singer":" ","voice":" first ","words":[]}
                    ]}
                    """#)
        ])
        let lyrics = try #require(try await versionLyricsService(transport).lyrics(itemId: "song", sourceId: "version"))
        #expect(lyrics.timing == .line)
        #expect(lyrics.sourceName == "your server")
        #expect(lyrics.lines[0].start == 1.25 && lyrics.lines[0].end == 2.75)
        #expect(lyrics.lines[0].singer == "first")
    }

    @Test(arguments: [
        #"{"source":{"id":"version","name":"Library"},"format":"plain","lines":[]}"#,
        #"{"source":{"id":"version","name":"Library"},"format":"line","lines":[{"startMs":1000,"text":" \t ","part":"lead","words":[]}]}"#,
    ])
    func emptyVersionsReturnNil(text: String) async throws {
        let transport = VersionLyricsTransport(replies: [.init(text: text)])
        #expect(try await versionLyricsService(transport).lyrics(itemId: "song", sourceId: "missing-version") == nil)
        #expect(await transport.requests.count == 1)
    }

    @Test(
        arguments: [
            nil,
            #"{"code":"not_found","error":"Unknown version."}"#,
            "",
            "<html><body>Not found</body></html>",
        ] as [String?])
    func missingVersionReturnsNilWithoutFetchingTheChosenVersion(text: String?) async throws {
        let transport = VersionLyricsTransport(replies: [
            .init(
                status: .notFound, text: text,
                contentType: text?.hasPrefix("<") == true ? "text/html" : "application/json"
            )
        ])
        #expect(try await versionLyricsService(transport).lyrics(itemId: "song", sourceId: "missing-version") == nil)
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["getItemLyrics"])
    }

    @Test(
        arguments: [
            nil,
            #"{"code":"not_found","error":"Unknown streamed item."}"#,
            "",
            "<html><body>Not found</body></html>",
        ] as [String?])
    func missingSourcesMeanNoAlternativesForBothSourceAPIs(text: String?) async throws {
        let reply = VersionLyricsTransport.Reply(
            status: .notFound, text: text, contentType: text?.hasPrefix("<") == true ? "text/html" : "application/json"
        )
        let transport = VersionLyricsTransport(replies: [reply, reply])
        let service = versionLyricsService(transport, features: versionLyricsFeatures)

        let sources = try await service.lyricsSources(itemId: "deezer:streamed")
        let versions = try await service.lyricsVersionSources(itemId: "deezer:streamed")

        #expect(sources == nil)
        #expect(versions == nil)
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["getLyricsSources", "getLyricsSources"])
    }

    @Test func versionErrorsUseTheServiceErrorFlowWithoutFallback() async throws {
        let transport = VersionLyricsTransport(replies: [
            .init(
                status: .forbidden, text: #"{"code":"forbidden","error":"Listener token required."}"#
            )
        ])
        await #expect(
            throws: AllstarrServiceError.server(statusCode: 403, code: "forbidden", message: "Listener token required.")
        ) {
            try await versionLyricsService(transport).lyrics(itemId: "song", sourceId: "version")
        }
        #expect(await transport.requests.count == 1)
    }

    @Test func versionBrowsingRequiresItsOwnAdvertisedCapability() async throws {
        let transport = VersionLyricsTransport(replies: [])
        // Versions need both their own name and the lyric routes': allstarr's lyrics are read from those routes alone.
        let featureSets: [[String: Bool]?] = [
            nil, [:], ["lyricsSources": true], ["lyricsVersions": false], ["lyricsVersions": true],
            ["lyricsVersions": true, "trackLyrics": false],
        ]
        for features in featureSets {
            let service = versionLyricsService(transport, features: features)
            #expect(try await service.lyrics(itemId: "song", sourceId: "version") == nil)
            #expect(try await service.lyricsVersionSources(itemId: "song") == nil)
        }
        let plain = versionLyricsService(transport, isAllstarr: false)
        #expect(try await plain.lyrics(itemId: "song", sourceId: "version") == nil)
        #expect(try await plain.lyricsVersionSources(itemId: "song") == nil)
        #expect(try await versionLyricsService(transport).lyricsVersionSources(itemId: "song") == nil)
        #expect(await transport.requests.isEmpty)
    }
}

private struct VersionLyricsSelectionWrite: Decodable {
    let sourceId: String?
    let expectedRevision: AllstarrLyricsRevision
}

private func versionLyricsConnection(isAllstarr: Bool = true) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
        deviceId: "device-1", userId: "user-1", isAllstarr: isAllstarr
    )
}

/// Version browsing, with its sources and a song's lyrics on their current routes.
private let versionLyricsFeatures = ["lyricsSources": true, "lyricsVersions": true, "trackLyrics": true]

private func versionLyricsService(
    _ transport: VersionLyricsTransport,
    features: [String: Bool]? = ["lyricsVersions": true, "trackLyrics": true],
    isAllstarr: Bool = true
) -> AllstarrService {
    AllstarrService(
        connection: versionLyricsConnection(isAllstarr: isAllstarr),
        capabilities: features.map { .init(serverVersion: "2", apiVersion: 2, features: $0) },
        transport: transport
    )
}

private actor VersionLyricsTransport: ClientTransport {
    struct Request: Sendable {
        let request: HTTPRequest
        let body: Data
        let baseURL: URL
        let operationID: String
    }

    struct Reply: Sendable {
        var status: HTTPResponse.Status = .ok
        var text: String?
        var contentType: String? = "application/json"
    }

    private var replies: [Reply]
    private(set) var requests: [Request] = []

    init(replies: [Reply]) {
        self.replies = replies
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let data = if let body { try await Data(collecting: body, upTo: 64 * 1024) } else { Data() }
        requests.append(Request(request: request, body: data, baseURL: baseURL, operationID: operationID))
        guard !replies.isEmpty else { throw URLError(.badServerResponse) }
        let reply = replies.removeFirst()
        var response = HTTPResponse(status: reply.status)
        response.headerFields[.contentType] = reply.contentType
        return (response, reply.text.map { HTTPBody(Data($0.utf8)) })
    }
}

private let versionLyricsFixture = #"""
    {"source":{"id":"version-42","name":" lrc.red "},"format":"word","lines":[
      {"startMs":1000,"text":"Hello world","part":"lead","singer":" Juno ","voice":"ignored","words":[
        {"startMs":1000,"endMs":2000,"text":"Hello"},
        {"startMs":2000,"text":"world"}
      ]},
      {"startMs":1500,"endMs":3500,"text":"Echo","part":"background","singer":"Ada","words":[]},
      {"startMs":4000,"endMs":5000,"text":"Next","part":"lead","singer":"  ","voice":" second ","words":[]}
    ]}
    """#
