import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct AllstarrDetectorSessionTests {
    /// The session says everything the app asks about: its features under their own names, and each older name
    /// the app still asks about from the feature that carries the same thing.
    @Test func theSessionAnswersTheOlderFeatureNames() throws {
        let json = #"""
            {"listener":{"id":"l","name":"L"},"serverVersion":"2.4.0","build":"git-827f1058",
             "features":{"tracks":true,"batch":true,"playback":true,"events":true,"tracksFacts":true,"trackFacts":true,
                         "lyricsSources":true,"trackLyrics":true,"trackMatch":true,"reports":true,"mixes":true,"mixRows":true,
                         "releases":true,"artistFollow":true,"lyricsSearch":false,"search":true,"appearances":true,
                         "similarAlbums":true,"libraryAdditions":true,"stats":true,"taste":true,"sound":true,"history":true,
                         "historyImports":true,"historyRecheck":false,"preferences":true,"karaokeModel":false},
             "dashboard":{"url":"https://music.test/dashboard"},
             "library":{"id":"jellyfin","name":"Jellyfin","iconUrl":"/allstarr/v1/providers/jellyfin/icon","glyphUrl":null},
             "libraryAdditions":{"canAddDirectly":true,"requiresApproval":false,"defaultUnit":"album"}}
            """#
        let session = try JSONDecoder().decode(AllstarrSession.self, from: Data(json.utf8))
        let capabilities = session.capabilities

        let on: [AllstarrCapabilities.Feature] = [
            .itemDetails, .playback, .lyricsRich, .lyricsSources, .lyricsVersions, .fixesMatch, .reports, .mixes,
            .releases, .follow, .searchStream, .searchStreamRanked, .searchStreamRankedLibrary, .events, .appearances,
            .similarAlbums, .libraryAdditions, .stats, .taste, .history, .playCounts, .historyImports, .preferences,
            .tracks, .batch, .tracksFacts, .mixRows, .trackLyrics, .artistFollow, .search, .sound,
        ]
        for feature in on { #expect(capabilities.supports(feature), "\(feature.rawValue)") }
        // Off on the session stays off, and so does what it doesn't name; the server has no one-time dashboard link
        // and no play-activity page.
        let off: [AllstarrCapabilities.Feature] = [
            .lyricsSearch, .historyRecheck, .karaokeModel, .myLibraries, .dashboardLink, .playActivity,
        ]
        for feature in off { #expect(!capabilities.supports(feature), "\(feature.rawValue)") }
        #expect(capabilities.serverVersion == "2.4.0" && capabilities.build == "git-827f1058")
        #expect(capabilities.dashboard?.url == "https://music.test/dashboard")
        #expect(capabilities.library?.id == "jellyfin" && capabilities.library?.glyphUrl == nil)
        #expect(
            capabilities.libraryAdditions == .init(canAddDirectly: true, requiresApproval: false, defaultUnit: "album"))
    }

    /// The session is the one request a sign-in makes: allstarr has no older list to ask any more.
    @Test func aServerIsReadFromItsSessionAlone() async throws {
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            let body =
                #"{"listener":{"id":"l","name":"L"},"serverVersion":"2.5.0","build":"git-1e4d7ef8","features":{"tracks":true,"mixes":true,"lyricsSearch":true,"myLibraries":true,"artists":false},"library":{"id":"jellyfin","name":"Jellyfin","iconUrl":null,"glyphUrl":null},"libraryAdditions":null}"#
            return (try sessionResponse(request), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        let found = try await AllstarrDetector(session: server.session).capabilities(
            at: server.address, authorization: "token",
            customHeaders: CustomHeaders([CustomHeader(name: "X-Gate", value: "open")])
        )
        let capabilities = try #require(found)

        let sent = requests.withLock { $0 }
        #expect(sent.map { $0.url?.path(percentEncoded: false) } == ["/allstarr/v1/session"])
        #expect(sent.first?.value(forHTTPHeaderField: "Authorization") == "token")
        #expect(sent.first?.value(forHTTPHeaderField: "X-Gate") == "open")
        #expect(capabilities.supports(.mixes) && capabilities.supports(.tracks) && capabilities.supports(.lyricsSearch))
        // Session features join the map under their own names.
        #expect(capabilities.supports(.myLibraries) && !capabilities.supports(.artists))
        // The build changes with every release; the version doesn't.
        #expect(capabilities.serverVersion == "2.5.0" && capabilities.build == "git-1e4d7ef8")
        #expect(capabilities.library?.id == "jellyfin")
    }

    /// A copy saved before the app named features as the session does kept each one under "v2" and its name. It reads
    /// under the session's names, so a phone that starts offline keeps what its server announced, and saves that way.
    @Test func aCopySavedUnderTheOlderKeysReadsUnderTheSessionsNames() throws {
        let saved = #"""
            {"serverVersion":"2.5.0","apiVersion":2,"build":"git-1e4d7ef8",
             "features":{"mixes":true,"v2Mixes":true,"v2MixRows":true,"v2MyLibraries":true,"v2Artists":false,
                         "lyricsSearch":false,"v2LyricsSearch":false,"titleMarkers":true,"itemDetails":true,"v2TracksFacts":true}}
            """#
        let capabilities = try JSONDecoder().decode(AllstarrCapabilities.self, from: Data(saved.utf8))
        let on: [AllstarrCapabilities.Feature] = [
            .mixes, .mixRows, .myLibraries, .titleMarkers, .itemDetails, .tracksFacts,
        ]
        for feature in on { #expect(capabilities.supports(feature), "\(feature.rawValue)") }
        #expect(!capabilities.supports(.artists) && !capabilities.supports(.lyricsSearch))
        #expect(!capabilities.features.keys.contains { $0.hasPrefix("v2") })
        #expect(capabilities.serverVersion == "2.5.0" && capabilities.build == "git-1e4d7ef8")

        let again = try JSONDecoder().decode(AllstarrCapabilities.self, from: JSONEncoder().encode(capabilities))
        #expect(again == capabilities)
    }
}

private func sessionResponse(_ request: URLRequest, status: Int = 200) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    return try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
}
