import Foundation
import HTTPTypes
import LyricsKit
import OpenAPIRuntime
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

@MainActor
@Suite(.serialized)
struct NowPlayingBatchFallbackTests {
    @Test func aColdSongChangeSharesTheBatchAcrossExistingConsumers() async throws {
        let before = try await songChange(batch: false)
        let after = try await songChange(batch: true)

        // Includes song detail, the album's three reads, match, Autoplay and next-song lyrics.
        #expect(before.total == 10)
        // Two batches: the playing song alone, so its lyrics don't wait for the next songs', then the songs after it.
        #expect(after.total == 7)
        #expect(after.batches == 2)
        #expect(after.operations["tracksFacts", default: 0] == 0)
        #expect(after.operations["getLyricsSources", default: 0] == 0)
        #expect(after.operations["getItemMatch", default: 0] == 0)
        #expect(after.operations["getItemLyrics", default: 0] == 0)
        #expect(after.operations["GetInstantMixFromItem", default: 0] == 0)
    }

    @Test func aFailedLyricsViewFallsBackWithoutReloadingOtherPieces() async throws {
        let result = try await songChange(batch: true, failedLyrics: true)

        #expect(result.total == 8)
        #expect(result.batches == 2)
        #expect(result.operations["getItemLyrics", default: 0] == 1)
        #expect(result.operations["tracksFacts", default: 0] == 0)
        #expect(result.operations["getLyricsSources", default: 0] == 0)
        #expect(result.operations["getItemMatch", default: 0] == 0)
    }

    @Test func aFailedNextTrackFallsBackForThatTracksNeededPieces() async throws {
        let result = try await songChange(batch: true, failedNext: true)

        #expect(result.total == 9)
        #expect(result.operations["getItemLyrics", default: 0] == 1)
        #expect(result.operations["tracksFacts", default: 0] == 1)
        #expect(result.operations["GetInstantMixFromItem", default: 0] == 0)
        #expect(result.detailIds == ["next-1"])
    }

    @Test func failedSourcesFallBackWithoutReloadingLyricsOrMatch() async throws {
        let result = try await songChange(batch: true, failedSources: true)

        #expect(result.total == 8)
        #expect(result.operations["getLyricsSources", default: 0] == 1)
        #expect(result.operations["tracksFacts", default: 0] == 0)
        #expect(result.operations["getItemLyrics", default: 0] == 0)
        #expect(result.operations["getItemMatch", default: 0] == 0)
    }

    @Test func malformedBatchJSONFallsBackToTheExistingConsumers() async throws {
        let result = try await songChange(batch: true, malformed: true)

        #expect(result.total == 11)
        #expect(result.operations["tracksFacts", default: 0] == 1)
        #expect(result.operations["getItemLyrics", default: 0] == 2)
    }

    @Test(arguments: [404, 500])
    func aFailedBatchKeepsTheIndividualLoadingPaths(status: Int) async throws {
        let result = try await songChange(batch: true, batchStatus: status)

        #expect(result.total == 11)
        // A server that refuses the playing song's batch isn't asked for the upcoming songs' as well.
        #expect(result.batches == 1)
        #expect(result.operations["tracksFacts", default: 0] == 1)
        #expect(result.operations["getLyricsSources", default: 0] == 1)
        #expect(result.operations["getItemMatch", default: 0] == 1)
        #expect(result.operations["getItemLyrics", default: 0] == 2)
    }

    @Test func anInvalidatedBatchCannotRestoreOldLyricsOrFacts() async throws {
        let result = try await songChange(batch: true, invalidate: true)

        #expect(result.operations["tracksFacts", default: 0] == 1)
        #expect(result.operations["getLyricsSources", default: 0] == 1)
        #expect(result.operations["getItemMatch", default: 0] == 1)
        #expect(result.operations["getItemLyrics", default: 0] == 1)
    }

    private struct Counts {
        let batches: Int
        let autoplayRequests: Int
        let operations: [String: Int]
        let detailIds: [String]
        var total: Int { batches + autoplayRequests + operations.values.reduce(0, +) }
    }

    private func songChange(
        batch: Bool, failedLyrics: Bool = false, failedNext: Bool = false, batchStatus: Int = 200,
        invalidate: Bool = false, failedSources: Bool = false, malformed: Bool = false
    ) async throws -> Counts {
        let batches = Mutex(0)
        let autoplayRequests = Mutex(0)
        let transport = BatchFallbackTransport()
        let server = ServerTestSession { request in
            if request.url?.path.hasSuffix("/allstarr/v1/tracks/facts") == true {
                let url = try #require(request.url)
                let ids =
                    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "ids" }?.value?.split(separator: ",").map(String.init) ?? []
                let body = await transport.facts(ids)
                let response = try #require(
                    HTTPURLResponse(
                        url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    ))
                return (response, Data(body.utf8))
            }
            if request.url?.path.hasSuffix("/autoplay") == true {
                autoplayRequests.withLock { $0 += 1 }
                let url = try #require(request.url)
                let response = try #require(
                    HTTPURLResponse(
                        url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:]
                    ))
                let body = #"{"tracks":[\#(fallbackTrackJSON("recommendation"))],"next":null}"#
                return (response, Data(body.utf8))
            }
            batches.withLock { $0 += 1 }
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: batchStatus, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                ))
            let body =
                #"{"responses":{"track-0":{"status":200,"body":\#(fallbackTrackResponse("song", failedLyrics: failedLyrics, failedSources: failedSources))},"track-1":{"status":\#(failedNext ? 503 : 200),"body":\#(fallbackTrackResponse("next-1"))},"track-2":{"status":200,"body":\#(fallbackTrackResponse("next-2"))}}}"#
            return (response, Data((malformed ? "{" : body).utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let connection = JellyfinConnection(
            baseURL: server.address, authorization: "test-authorization", deviceId: "device", userId: "user",
            isAllstarr: true,
            allstarrTrackLyrics: true
        )
        let capabilities = AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2,
            features: [
                "tracks": batch, "batch": batch, "tracksFacts": true, "lyricsRich": true, "trackLyrics": true,
                "lyricsSources": true, "trackMatch": true,
            ]
        )
        let service = AllstarrService(
            connection: connection, capabilities: capabilities, transport: transport, session: server.session
        )
        let library = JellyfinLibrary(connection: connection, transport: transport)
        let store = ItemFactsStore(service: service)
        let prefetcher = LyricsPrefetcher(loader: { connection, id, rich in
            try await JellyfinLibrary(connection: connection, transport: transport).lyrics(
                itemId: id, allstarrRich: rich, richTransport: transport
            )
        })
        prefetcher.use(accountId: nil, connection: connection)
        let loader = AllstarrNowPlayingLoader.shared
        loader.prepare(
            track: fallbackTrack("song"), next: [fallbackTrack("next-1"), fallbackTrack("next-2")],
            accountId: nil, connection: connection, capabilities: capabilities, isOffline: false,
            session: server.session
        )
        defer {
            loader.prepare(
                track: nil, next: [], accountId: nil, connection: nil, capabilities: nil, isOffline: true
            )
        }
        if invalidate { loader.invalidate(["song"], connection: connection) }
        store.prefetch(["song", "next-1", "next-2"])
        store.setCurrentItem("song")
        async let supplemental: Void = store.loadSupplemental(for: "song", includesMatch: true)
        async let lyrics = prefetcher.lyrics(itemId: "song", allstarrRich: true)
        async let detail = library.songDetail(id: "song")
        async let album = library.album(id: "album")
        async let autoplay = library.freshAllstarrAutoplay(to: "song", limit: 20, session: server.session)
        let (_, loadedLyrics, loadedDetail, loadedAlbum, loadedAutoplay) = try await (
            supplemental, lyrics, detail, album, autoplay
        )
        await store.finishDetails()
        await store.playbackCompletion?.value
        let nextLyrics = try await prefetcher.lyrics(itemId: "next-1", allstarrRich: true)

        #expect(loadedLyrics?.lines.first?.text == "Lyrics")
        #expect(nextLyrics?.lines.first?.text == "Lyrics")
        #expect(loadedDetail.song.id == "song")
        #expect(loadedAlbum.songCount == 1)
        #expect(loadedAutoplay.map(\.id) == ["recommendation"])
        #expect(store.facts(for: "song")?.id == "song")
        #expect(store.lyricsSources(for: "song") != nil)
        #expect(store.match(for: "song") != nil)
        if batch, !failedNext, batchStatus == 200, !malformed {
            #expect(
                prefetcher.cachedLyrics(itemId: "next-2", allstarrRich: true)?.lyrics?.lines.first?.text == "Lyrics")
            #expect(store.facts(for: "next-2")?.id == "next-2")
        }
        #expect(autoplayRequests.withLock { $0 } == 1)
        return Counts(
            batches: batches.withLock { $0 }, autoplayRequests: autoplayRequests.withLock { $0 },
            operations: await transport.operations, detailIds: await transport.detailIds
        )
    }
}

private func fallbackTrack(_ id: String) -> PlayableTrack {
    PlayableTrack(id: id, title: id, artist: "Artist", album: "Album", albumId: "album")
}

private let fallbackRichLyrics =
    #"{"source":{"id":"server","name":"Server"},"format":"line","lines":[{"startMs":0,"endMs":1000,"text":"Lyrics","part":"lead","words":[]}]}"#
private let fallbackSources = #"{"sources":[],"chosen":null,"revision":{"personal":null,"household":null}}"#
private let fallbackMatch =
    #"{"state":"matched","confidence":1,"authority":"personal","current":null,"candidates":[],"revision":"one"}"#

private func fallbackTrackJSON(_ id: String) -> String {
    #"{"id":"trk_\#(id)","aliases":["\#(id)"],"libraryItemId":"\#(id)","isExternal":false,"provider":null,"externalIds":{},"title":"Song","artists":[{"id":"artist","name":"Artist"}],"albumArtists":[],"featuring":[],"album":{"id":"album","name":"Album"},"disc":1,"track":1,"durationMs":1000,"year":2026,"explicit":false,"artwork":null,"format":null,"trackGainDb":null,"albumGainDb":null,"saved":false,"playCount":0,"lastPlayedAt":null,"keep":{"state":"none","progress":null},"match":null,"lyrics":{"available":true,"format":"line","source":"server"}}"#
}

private func fallbackTrackResponse(_ id: String, failedLyrics: Bool = false, failedSources: Bool = false) -> String {
    #"{"track":\#(fallbackTrackJSON(id)),"views":{"lyrics":\#(failedLyrics ? "null" : fallbackRichLyrics),"lyricsSources":\#(failedSources ? "null" : fallbackSources),"match":\#(fallbackMatch),"autoplay":{"tracks":[\#(fallbackTrackJSON("recommendation"))],"next":null}},"viewStatus":{"lyrics":"\#(failedLyrics ? "failed" : "ok")","lyricsSources":"\#(failedSources ? "failed" : "ok")"}}"#
}

private actor BatchFallbackTransport: ClientTransport {
    private(set) var operations: [String: Int] = [:]
    private(set) var detailIds: [String] = []

    /// Songs' facts, read beside the generated client's calls; counted as "tracksFacts".
    func facts(_ ids: [String]) -> String {
        operations["tracksFacts", default: 0] += 1
        detailIds.append(contentsOf: ids)
        return AllstarrTestServer.Reply.tracks(
            ids.map { id in
                AllstarrTestServer.track(
                    id, ["explicit": false, "lyrics": ["available": true, "format": "line", "source": "server"]])
            }
        ).body
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        operations[operationID, default: 0] += 1
        let text: String
        switch operationID {
        case "getLyricsSources": text = fallbackSources
        case "getItemMatch": text = fallbackMatch
        case "getItemLyrics": text = fallbackRichLyrics
        case "GetItem":
            if request.path?.contains("/Items/album") == true {
                text =
                    #"{"Id":"album","Name":"Album","Type":"MusicAlbum","AlbumArtists":[{"Id":"artist","Name":"Artist"}]}"#
            } else {
                text = Self.song("song")
            }
        case "GetInstantMixFromItem":
            text = #"{"Items":[\#(Self.song("recommendation"))],"TotalRecordCount":1}"#
        case "GetItems":
            if request.path?.lowercased().contains("parentid=album") == true {
                text = #"{"Items":[\#(Self.song("song"))],"TotalRecordCount":1}"#
            } else {
                text = #"{"Items":[],"TotalRecordCount":0}"#
            }
        default:
            throw URLError(.unsupportedURL)
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(text.utf8)))
    }

    private static func song(_ id: String) -> String {
        #"{"Id":"\#(id)","Name":"Song","Type":"Audio","Artists":["Artist"],"Album":"Album","AlbumId":"album","RunTimeTicks":10000000}"#
    }
}
