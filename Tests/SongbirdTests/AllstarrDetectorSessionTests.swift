import Foundation
import SongbirdModels
import Synchronization
@testable import ServerKit
import Testing

struct AllstarrDetectorSessionTests {
    /// The session alone can say what v1's capabilities said: each of v1's names follows from a v2 feature.
    @Test func theSessionAnswersV1sFeatureNames() throws {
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
            .v2Tracks, .v2Batch, .v2TracksFacts, .v2MixRows, .v2TrackLyrics, .v2Releases, .v2ArtistFollow,
        ]
        for feature in on { #expect(capabilities.supports(feature), "\(feature.rawValue)") }
        // Off on the session stays off; v2 has no one-time dashboard link and no play-activity page.
        let off: [AllstarrCapabilities.Feature] = [.lyricsSearch, .historyRecheck, .karaokeModel, .dashboardLink, .playActivity]
        for feature in off { #expect(!capabilities.supports(feature), "\(feature.rawValue)") }
        #expect(capabilities.usesRankedSearch)
        #expect(capabilities.serverVersion == "2.4.0" && capabilities.build == "git-827f1058")
        #expect(capabilities.dashboard?.url == "https://music.test/dashboard")
        #expect(capabilities.library?.id == "jellyfin" && capabilities.library?.glyphUrl == nil)
        #expect(capabilities.libraryAdditions == .init(canAddDirectly: true, requiresApproval: false, defaultUnit: "album"))
        // Read beside v1's own list, the two agree on everything the app asks about.
        var v1 = capabilities
        v1.features["playActivity"] = true
        v1.features["playlistKinds"] = true
        #expect(session.differences(from: v1) == ["playActivity: v1 true, session false", "playlistKinds: v1 true, session absent"])
    }

    /// An account known to be on a server with v2 asks the session alone; v1's list is asked only when the session
    /// can't stand in for it.
    @Test(arguments: ["whole", "older", "absent"])
    func aKnownV2ServerIsAskedForItsSessionAlone(kind: String) async throws {
        let paths = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let path = try #require(request.url?.path(percentEncoded: false))
            paths.withLock { $0.append(path) }
            if path == "/allstarr/v1/capabilities" {
                return (try sessionResponse(request), Data(#"{"serverVersion":"2.0.0","apiVersion":1,"features":{"mixes":true,"v2Tracks":true}}"#.utf8))
            }
            if kind == "absent" { return (try sessionResponse(request, status: 404), Data()) }
            let extra = kind == "whole" ? #","library":{"id":"jellyfin","name":"Jellyfin","iconUrl":null,"glyphUrl":null},"libraryAdditions":null"# : ""
            let body = #"{"listener":{"id":"l","name":"L"},"serverVersion":"2.4.0","features":{"tracks":true,"mixes":true,"mixRows":true}\#(extra)}"#
            return (try sessionResponse(request), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        let found = try await AllstarrDetector(session: server.session).capabilities(
            at: server.address, authorization: "token", prefersSession: true
        )
        let capabilities = try #require(found)

        #expect(capabilities.supports(.mixes) && capabilities.supports(.v2Tracks))
        switch kind {
        case "whole":
            #expect(paths.withLock { $0 } == ["/allstarr/v2/session"])
            #expect(capabilities.supports(.v2MixRows) && capabilities.library?.id == "jellyfin" && capabilities.serverVersion == "2.4.0")
        case "older":
            // A session without the library's mark is an older server's: v1's list still answers, joined as before.
            #expect(paths.withLock { $0 } == ["/allstarr/v2/session", "/allstarr/v1/capabilities", "/allstarr/v2/session"])
            #expect(capabilities.supports(.v2MixRows) && capabilities.serverVersion == "2.0.0")
        default:
            #expect(paths.withLock { $0 } == ["/allstarr/v2/session", "/allstarr/v1/capabilities", "/allstarr/v2/session"])
        }
    }

    /// Allstarr dropped v1's list on 2026-11-22; a first sign-in then has only the session to go by.
    @Test func aServerWithoutV1sListIsReadFromItsSession() async throws {
        let paths = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let path = try #require(request.url?.path(percentEncoded: false))
            paths.withLock { $0.append(path) }
            if path == "/allstarr/v1/capabilities" { return (try sessionResponse(request, status: 404), Data()) }
            let body = #"{"listener":{"id":"l","name":"L"},"serverVersion":"2.5.0","features":{"tracks":true,"mixes":true,"lyricsSearch":true},"library":{"id":"jellyfin","name":"Jellyfin","iconUrl":null,"glyphUrl":null},"libraryAdditions":null}"#
            return (try sessionResponse(request), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        let found = try await AllstarrDetector(session: server.session).capabilities(at: server.address, authorization: "token")
        let capabilities = try #require(found)

        #expect(paths.withLock { $0 } == ["/allstarr/v1/capabilities", "/allstarr/v2/session"])
        #expect(capabilities.supports(.mixes) && capabilities.supports(.v2Tracks) && capabilities.supports(.lyricsSearch))
        #expect(capabilities.serverVersion == "2.5.0")
    }

    /// A known v2 account whose session couldn't be read just now is not a plain Jellyfin account: the failure is
    /// thrown, and the account keeps the features it had.
    @Test(arguments: [true, false])
    func aSessionThatFailsOnAServerWithoutV1sListIsAFailureNotAPlainServer(prefersSession: Bool) async throws {
        let server = ServerTestSession { request in
            let path = try #require(request.url?.path(percentEncoded: false))
            return (try sessionResponse(request, status: path == "/allstarr/v1/capabilities" ? 404 : 503), Data())
        }
        defer { withExtendedLifetime(server) {} }

        await #expect(throws: AllstarrServiceError.self) {
            _ = try await AllstarrDetector(session: server.session).capabilities(
                at: server.address, authorization: "token", prefersSession: prefersSession
            )
        }
    }

    @Test func v2SessionFeaturesJoinTheListUnderTheirV2Names() async throws {
        let paths = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let path = try #require(request.url?.path(percentEncoded: false))
            paths.withLock { $0.append(path) }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "token")
            let body = path == "/allstarr/v1/capabilities"
                ? #"{"serverVersion":"2.0.0","apiVersion":1,"features":{"mixes":true,"v2Tracks":true,"v2Batch":false}}"#
                : #"{"listener":{"id":"l","name":"L"},"serverVersion":"2.0.0","build":"git-1e4d7ef8","features":{"tracks":true,"batch":true,"myLibraries":true,"artists":false}}"#
            return (try sessionResponse(request), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        let found = try await AllstarrDetector(session: server.session).capabilities(at: server.address, authorization: "token")
        let capabilities = try #require(found)

        #expect(paths.withLock { $0 } == ["/allstarr/v1/capabilities", "/allstarr/v2/session"])
        #expect(capabilities.supports(.v2MyLibraries))
        // The build changes with every release; the version doesn't.
        #expect(capabilities.build == "git-1e4d7ef8")
        #expect(!capabilities.supports(.v2Artists))
        #expect(capabilities.supports(.mixes))
        // A key v1 already gave keeps v1's value.
        #expect(!capabilities.supports(.v2Batch))
    }

    @Test func serversWithoutV2AreNotAskedForASession() async throws {
        let paths = Mutex<[String]>([])
        let server = ServerTestSession { request in
            paths.withLock { $0.append(request.url?.path(percentEncoded: false) ?? "") }
            return (try sessionResponse(request), Data(#"{"serverVersion":"1.9.0","apiVersion":1,"features":{"mixes":true}}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        let found = try await AllstarrDetector(session: server.session).capabilities(at: server.address, authorization: "token")

        #expect(paths.withLock { $0 } == ["/allstarr/v1/capabilities"])
        #expect(found?.supports(.v2MyLibraries) == false)
    }

    @Test func aSessionThatCannotBeReadLeavesTheNewFeaturesOff() async throws {
        let server = ServerTestSession { request in
            let path = try #require(request.url?.path(percentEncoded: false))
            if path == "/allstarr/v2/session" { return (try sessionResponse(request, status: 503), Data()) }
            return (try sessionResponse(request), Data(#"{"serverVersion":"2.0.0","apiVersion":1,"features":{"v2Tracks":true}}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        let found = try await AllstarrDetector(session: server.session).capabilities(at: server.address, authorization: "token")

        #expect(found?.supports(.v2Tracks) == true)
        #expect(found?.supports(.v2MyLibraries) == false)
        #expect(found?.build == nil)
    }
}

private func sessionResponse(_ request: URLRequest, status: Int = 200) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    return try #require(HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
    ))
}
