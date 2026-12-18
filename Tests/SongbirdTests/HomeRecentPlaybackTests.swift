import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct HomeRecentPlaybackTests {
    @Test(arguments: ["library-song", "ext-allstarr-song-recording"])
    func recentSongPlaysWithoutAlbumOrQueueContext(id: String) async throws {
        let (recent, connection) = try await homeRecentPlaybackSong(id: id)
        let track = recent.song.track
        #expect(track.id == id)
        #expect(track.albumId == nil)
        #expect(track.container == nil)

        let log = PlayerTestStreamLog()
        let fixture = try PlayerRegressionFixture(
            tracks: [track],
            sources: playerTestSources([id: PlayerTestSourceSpec()], log: log),
            sourceResolver: JellyfinStreamResolver(connection: connection, networkKind: { .wifi })
        )
        defer { fixture.cleanUp() }

        fixture.controller.play([recent.song.track])
        try await fixture.audio.prepareForRendering()

        #expect(fixture.controller.queue.current?.track == track)
        #expect(fixture.controller.queue.context == nil)
        #expect(fixture.audio.currentTrack == track)
        #expect(fixture.controller.isPlaying)
        #expect(fixture.controller.playbackFailure == nil)
        #expect(fixture.controller.lastError == nil)

        let source = try #require(log.sources.first)
        guard case .file(let url, _, _) = source else {
            Issue.record("Expected the recent song's original stream")
            return
        }
        #expect(url.path(percentEncoded: false) == "/jellyfin/Audio/\(id)/stream")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first { $0.name == "mediaSourceId" }?.value == id)
    }

    @Test(arguments: ["library-song", "ext-allstarr-song-recording"], [false, true])
    func failedRecentSongPublishesPlaybackAlertOnEveryTap(id: String, withoutConnection: Bool) async throws {
        let (recent, connection) = try await homeRecentPlaybackSong(id: id)
        let track = recent.song.track
        let resolver: any StreamResolving
        if withoutConnection {
            resolver = PlayerStreamResolver(networkKind: { .wifi })
        } else {
            resolver = JellyfinStreamResolver(connection: connection, networkKind: { .wifi })
        }
        let fixture = try PlayerRegressionFixture(
            tracks: [track],
            sources: playerTestSources([id: PlayerTestSourceSpec(failsToOpen: !withoutConnection)]),
            sourceResolver: resolver
        )
        defer { fixture.cleanUp() }

        var previousFailureID: UUID?
        for _ in 0..<2 {
            fixture.controller.play([recent.song.track])
            try await fixture.audio.prepareForRendering()

            let failure = try #require(fixture.controller.playbackFailure)
            #expect(failure.message == "Couldn't play Recent song.")
            #expect(fixture.controller.lastError == failure.message)
            #expect(!fixture.controller.isPlaying)
            #expect(fixture.controller.queue.current?.track == track)
            #expect(fixture.controller.queue.context == nil)
            if let previousFailureID { #expect(failure.id != previousFailureID) }
            previousFailureID = failure.id
        }
    }
}

private func homeRecentPlaybackSong(id: String) async throws -> (RecentPlay, JellyfinConnection) {
    let connection = JellyfinConnection(
        baseURL: URL(string: "https://music.example/jellyfin")!,
        authorization: "test-authorization", deviceId: "device", userId: "listener",
        isAllstarr: id.hasPrefix("ext-")
    )
    let library = JellyfinLibrary(connection: connection, transport: HomeRecentPlaybackTransport(itemID: id))
    let recent = try await library.homeRecentPlays()
    return (try #require(recent.first), connection)
}

private struct HomeRecentPlaybackTransport: ClientTransport {
    let itemID: String

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(operationID == "GetItems")
        let json =
            #"{"Items":[{"Id":"\#(itemID)","Type":"Audio","Name":"Recent song","Artists":["Artist"],"RunTimeTicks":200000000,"UserData":{"LastPlayedDate":"2026-11-03T12:00:00Z","PlayCount":1}}]}"#
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
