#if DEBUG
import Foundation
@testable import ServerKit
import Testing

struct NetworkLogTests {
    @Test func retainsOnlySafePagingAndSortingValues() {
        let path = NetworkLog.redactedPath(
            "/Items?IncludeItemTypes=Audio,MusicAlbum&SortBy=Album,IndexNumber&StartIndex=40&Limit=20&SearchTerm=private%20search&api_key=secret&UserId=listener"
        )
        #expect(path == "/Items?IncludeItemTypes=Audio,MusicAlbum&SortBy=Album,IndexNumber&StartIndex=40&Limit=20")
    }

    @Test func generatedQueryCasingKeepsTheSameSafeValues() {
        #expect(
            NetworkLog.redactedPath(
                "/Items?includeItemTypes=Playlist&sortBy=DateCreated&startIndex=0&limit=2&searchTerm=private&userId=listener"
            ) == "/Items?IncludeItemTypes=Playlist&SortBy=DateCreated&StartIndex=0&Limit=2")
    }

    @Test func stripsAuthorityUserInfoFragmentAndDynamicPathValues() {
        let path = NetworkLog.redactedPath(
            "https://listener:password@private.example/custom-prefix/Users/private-user/Items?token=secret&Limit=50#private-fragment"
        )
        #expect(path == "/[redacted]/Users/[redacted]/Items?Limit=50")
    }

    @Test func redactsNamesAndEncodedPathSegments() {
        #expect(NetworkLog.redactedPath("/Artists/private%20name") == "/Artists/[redacted]")
        #expect(
            NetworkLog.redactedPath("/Audio/private%2Ftoken/stream.mp3?api_key=secret")
                == "/Audio/[redacted]/stream.mp3")
        #expect(
            NetworkLog.redactedPath("/allstarr/v1/search/lyrics?q=private%20lyrics") == "/allstarr/v1/search/lyrics")
    }

    @Test func unknownPathsAreWithheld() {
        #expect(NetworkLog.redactedPath("/private-user/private-token?Password=secret") == "/[redacted]")
        #expect(NetworkLog.redactedPath(nil) == "/[redacted]")
    }

    @Test func unsafeValuesCannotUseAllowedQueryNamesToEscapeRedaction() {
        let path = NetworkLog.redactedPath(
            "/Items?Limit=private-token&StartIndex=0%0Apassword&SortBy=private-user&IncludeItemTypes=Audio%26token%3Dsecret&Name=private-name"
        )
        #expect(path == "/Items?Limit=[redacted]&StartIndex=[redacted]&SortBy=[redacted]&IncludeItemTypes=[redacted]")
    }

    @Test func specificRoutesPrecedeDynamicIdentifiers() {
        #expect(NetworkLog.redactedPath("/allstarr/v1/tracks/facts?ids=private") == "/allstarr/v1/tracks/facts")
        #expect(
            NetworkLog.redactedPath("/allstarr/v1/tracks/private-song/lyrics/sources")
                == "/allstarr/v1/tracks/[redacted]/lyrics/sources")
        #expect(NetworkLog.redactedPath("/allstarr/v1/playback/private-request") == "/allstarr/v1/playback/[redacted]")
        #expect(NetworkLog.redactedPath("/allstarr/v1/playback/resolve") == "/allstarr/v1/playback/resolve")
        #expect(NetworkLog.redactedPath("/Artists/AlbumArtists") == "/Artists/AlbumArtists")
    }
}
#endif
