import Foundation
import HTTPTypes
@testable import ServerKit
import SongbirdModels
import Synchronization
import Testing

/// The generated client's v1 calls go to v2 where the server announces the feature, and nowhere else.
struct AllstarrV2RoutesTests {
    private func moved(
        _ method: HTTPRequest.Method, _ path: String, _ features: Set<AllstarrCapabilities.Feature>
    ) -> AllstarrV2Routes.Route? {
        AllstarrV2Routes.moved(method: method, path: path) { features.contains($0) }
    }

    @Test func lyricSourcesAndTheChoiceMove() {
        let on: Set<AllstarrCapabilities.Feature> = [.v2LyricsSources]
        #expect(moved(.get, "/allstarr/v1/items/abc/lyrics/sources?includeLyrics=true", on)
            == .init(method: .get, path: "/allstarr/v2/tracks/abc/lyrics/sources?includeLyrics=true"))
        #expect(moved(.put, "/allstarr/v1/items/abc/lyrics/source", on)
            == .init(method: .put, path: "/allstarr/v2/tracks/abc/lyrics/source"))
        // Clearing was a POST to its own route; v2 deletes the choice.
        #expect(moved(.post, "/allstarr/v1/items/abc/lyrics/source/clear", on)
            == .init(method: .delete, path: "/allstarr/v2/tracks/abc/lyrics/source"))
        // The lyrics themselves are another feature's.
        #expect(moved(.get, "/allstarr/v1/items/abc/lyrics", on) == nil)
        #expect(moved(.get, "/allstarr/v1/items/abc/lyrics/sources", []) == nil)
    }

    /// v2's track read answers lyrics in another shape and took twice v1's time; its lyrics-only route answers as v1.
    @Test func aSongsLyricsMoveToTheLyricsOnlyRoute() {
        let on: Set<AllstarrCapabilities.Feature> = [.v2TrackLyrics]
        #expect(moved(.get, "/music/allstarr/v1/items/ext-deezer-song-1/lyrics", on)
            == .init(method: .get, path: "/music/allstarr/v2/tracks/ext-deezer-song-1/lyrics"))
        #expect(moved(.get, "/allstarr/v1/items/abc/lyrics?sourceId=lrclib%3A42", on)
            == .init(method: .get, path: "/allstarr/v2/tracks/abc/lyrics?sourceId=lrclib%3A42"))
        #expect(moved(.get, "/allstarr/v1/items/abc/lyrics/sources", on) == nil)
        #expect(moved(.put, "/allstarr/v1/items/abc/lyrics", on) == nil)
    }

    @Test func theMatchMoves() {
        let on: Set<AllstarrCapabilities.Feature> = [.v2TrackMatch]
        for method in [HTTPRequest.Method.get, .put, .delete] {
            #expect(moved(method, "/allstarr/v1/items/ext-deezer-song-1/match", on)
                == .init(method: method, path: "/allstarr/v2/tracks/ext-deezer-song-1/match"))
        }
        #expect(moved(.post, "/allstarr/v1/items/x/match/reject", on)
            == .init(method: .post, path: "/allstarr/v2/tracks/x/match/reject"))
        #expect(moved(.get, "/allstarr/v1/items/x/match", [.v2LyricsSources]) == nil)
    }

    @Test func reportsAndIconsMoveAndTheMountIsKept() {
        #expect(moved(.post, "/music/allstarr/v1/reports", [.v2Reports])
            == .init(method: .post, path: "/music/allstarr/v2/reports"))
        #expect(moved(.get, "/allstarr/v1/providers/deezer/icon?variant=glyph&format=png&size=46", [.v2ProviderIcons])
            == .init(method: .get, path: "/allstarr/v2/providers/deezer/icon?variant=glyph&format=png&size=46"))
        #expect(moved(.get, "/allstarr/v1/providers/deezer/icon", []) == nil)
    }

    @Test func everythingElseHasNoV2Route() {
        let all = Set(AllstarrCapabilities.Feature.allCases)
        #expect(moved(.get, "/allstarr/v1/mixes", all) == nil)
        #expect(moved(.post, "/allstarr/v1/items/details", all) == nil)
        #expect(moved(.get, "/allstarr/v1/items/x/appearances", all) == nil)
        #expect(moved(.get, "/Items/abc", all) == nil)
        #expect(moved(.get, "/allstarr/v2/tracks/x/match", all) == nil)
    }

    /// allstarr has no v1 routes: the client's call goes to its v2 route where the server announces it, is never
    /// sent anywhere else, and other routes pass through as they are.
    @Test func theMiddlewareSendsNothingToV1() async throws {
        let sent = Mutex<[String]>([])
        let middleware = AllstarrV2RouteMiddleware(capabilities: AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2, features: ["v2TrackMatch": true]
        ))
        func send(_ method: HTTPRequest.Method, _ path: String) async throws {
            let request = HTTPRequest(method: method, scheme: nil, authority: nil, path: path)
            _ = try await middleware.intercept(
                request, body: nil, baseURL: URL(string: "https://music.example")!, operationID: "test"
            ) { request, _, _ in
                sent.withLock { $0.append("\(request.method.rawValue) \(request.path ?? "")") }
                return (HTTPResponse(status: .ok), nil)
            }
        }

        try await send(.get, "/allstarr/v1/items/x/match")
        try await send(.get, "/Items/x")
        try await send(.get, "/allstarr/v2/tracks/x/facts")
        for path in ["/allstarr/v1/items/x/lyrics/sources", "/allstarr/v1/mixes", "/allstarr/v1/items/details"] {
            await #expect(throws: AllstarrServiceError.notFound) { try await send(.get, path) }
        }
        let unannounced = AllstarrV2RouteMiddleware(capabilities: nil)
        await #expect(throws: AllstarrServiceError.notFound) {
            _ = try await unannounced.intercept(
                HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/allstarr/v1/items/x/match"), body: nil,
                baseURL: URL(string: "https://music.example")!, operationID: "test"
            ) { _, _, _ in
                sent.withLock { $0.append("unannounced") }
                return (HTTPResponse(status: .ok), nil)
            }
        }

        #expect(sent.withLock { $0 } == ["GET /allstarr/v2/tracks/x/match", "GET /Items/x", "GET /allstarr/v2/tracks/x/facts"])
    }
}
