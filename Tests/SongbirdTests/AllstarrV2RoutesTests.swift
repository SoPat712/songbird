import Foundation
import HTTPTypes
@testable import ServerKit
import SongbirdModels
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

    @Test func everythingElseStays() {
        let all = Set(AllstarrCapabilities.Feature.allCases)
        #expect(moved(.get, "/allstarr/v1/mixes", all) == nil)
        #expect(moved(.post, "/allstarr/v1/items/details", all) == nil)
        #expect(moved(.get, "/allstarr/v1/items/x/appearances", all) == nil)
        #expect(moved(.get, "/Items/abc", all) == nil)
        #expect(moved(.get, "/allstarr/v2/tracks/x/match", all) == nil)
    }

    @Test func aRouteMovesOnlyWhereTheServerAnnouncesIt() {
        let old = AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: ["stats": true])
        let new = AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: ["stats": true, "v2Stats": true])
        #expect(old.route(.v2Stats, v2: "allstarr/v2/me/stats", v1: "allstarr/v1/me/stats") == "allstarr/v1/me/stats")
        #expect(new.route(.v2Stats, v2: "allstarr/v2/me/stats", v1: "allstarr/v1/me/stats") == "allstarr/v2/me/stats")
    }
}
