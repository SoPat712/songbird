import Foundation
import SongbirdModels
import Synchronization
@testable import ServerKit
import Testing

struct AllstarrDetectorSessionTests {
    /// The session says everything the app asks about: each older feature name follows from a v2 feature.
    @Test func theSessionAnswersTheOlderFeatureNames() throws {
        let json = #"""
        {"listener":{"id":"l","name":"L"},"serverVersion":"2.4.0","build":"git-827f1058",
         "features":{"tracks":true,"batch":true,"playback":true,"events":true,"tracksFacts":true,"trackFacts":true,
                     "lyricsSources":true,"trackLyrics":true,"trackMatch":true,"reports":true,"mixes":true,"mixRows":true,
                     "releases":true,"artistFollow":true,"lyricsSearch":false,"search":true,"appearances":true,
                     "similarAlbums":true,"libraryAdditions":true,"stats":true,"taste":true,"sound":true,"history":true,
                     "historyImports":true,"historyRecheck":false,"preferences":true,"karaokeModel":false},
         "dashboard":{"url":"https://music.test/dashboard"},
         "library":{"id":"jellyfin","name":"Jellyfin","iconUrl":"/allstarr/v2/providers/jellyfin/icon","glyphUrl":null},
         "libraryAdditions":{"canAddDirectly":true,"requiresApproval":false,"defaultUnit":"album"}}
        """#
        let session = try JSONDecoder().decode(AllstarrSession.self, from: Data(json.utf8))
        let capabilities = session.capabilities

        let on: [AllstarrCapabilities.Feature] = [
            .itemDetails, .playback, .lyricsRich, .lyricsSources, .lyricsVersions, .fixesMatch, .reports, .mixes,
            .releases, .follow, .searchStream, .searchStreamRanked, .searchStreamRankedLibrary, .events, .appearances,
            .similarAlbums, .libraryAdditions, .stats, .taste, .history, .playCounts, .historyImports, .preferences,
            .v2Tracks, .v2Batch, .v2TracksFacts, .v2MixRows, .v2TrackLyrics, .v2Releases, .v2ArtistFollow, .v2Search,
        ]
        for feature in on { #expect(capabilities.supports(feature), "\(feature.rawValue)") }
        // Off on the session stays off; v2 has no one-time dashboard link and no play-activity page.
        let off: [AllstarrCapabilities.Feature] = [
            .lyricsSearch, .v2LyricsSearch, .historyRecheck, .v2HistoryRecheck, .karaokeModel, .v2KaraokeModel,
            .dashboardLink, .playActivity,
        ]
        for feature in off { #expect(!capabilities.supports(feature), "\(feature.rawValue)") }
        #expect(capabilities.serverVersion == "2.4.0" && capabilities.build == "git-827f1058")
        #expect(capabilities.dashboard?.url == "https://music.test/dashboard")
        #expect(capabilities.library?.id == "jellyfin" && capabilities.library?.glyphUrl == nil)
        #expect(capabilities.libraryAdditions == .init(canAddDirectly: true, requiresApproval: false, defaultUnit: "album"))
    }

    /// The session is the one request a sign-in makes: allstarr has no v1 list to ask any more.
    @Test func aServerIsReadFromItsSessionAlone() async throws {
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            let body = #"{"listener":{"id":"l","name":"L"},"serverVersion":"2.5.0","build":"git-1e4d7ef8","features":{"tracks":true,"mixes":true,"lyricsSearch":true,"myLibraries":true,"artists":false},"library":{"id":"jellyfin","name":"Jellyfin","iconUrl":null,"glyphUrl":null},"libraryAdditions":null}"#
            return (try sessionResponse(request), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        let found = try await AllstarrDetector(session: server.session).capabilities(
            at: server.address, authorization: "token", customHeaders: CustomHeaders([CustomHeader(name: "X-Gate", value: "open")])
        )
        let capabilities = try #require(found)

        let sent = requests.withLock { $0 }
        #expect(sent.map { $0.url?.path(percentEncoded: false) } == ["/allstarr/v2/session"])
        #expect(sent.first?.value(forHTTPHeaderField: "Authorization") == "token")
        #expect(sent.first?.value(forHTTPHeaderField: "X-Gate") == "open")
        #expect(capabilities.supports(.mixes) && capabilities.supports(.v2Tracks) && capabilities.supports(.lyricsSearch))
        // Session features join the map under their v2 names.
        #expect(capabilities.supports(.v2MyLibraries) && !capabilities.supports(.v2Artists))
        // The build changes with every release; the version doesn't.
        #expect(capabilities.serverVersion == "2.5.0" && capabilities.build == "git-1e4d7ef8")
        #expect(capabilities.library?.id == "jellyfin")
    }
}

private func sessionResponse(_ request: URLRequest, status: Int = 200) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    return try #require(HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
    ))
}
