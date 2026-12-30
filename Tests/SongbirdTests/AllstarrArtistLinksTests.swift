import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct AllstarrArtistLinksTests {
    private static let body = #"""
        {"links":[{"id":"art_1","aliases":["ext-deezer-artist-9"],"source":"deezer","sourceName":"Deezer","by":"songs","scope":null},{"id":"art_2","source":"apple","by":"fix","scope":"household"},{"source":"broken"}],"notSame":[{"id":"art_3","aliases":["ext-tidal-artist-4"],"source":"tidal","by":"fix","scope":"you"}]}
        """#

    @Test func linksDecodeAndSkipMalformedEntries() throws {
        let links = try JSONDecoder().decode(AllstarrArtistLinks.self, from: Data(Self.body.utf8))

        #expect(
            links.links == [
                AllstarrArtistLink(
                    id: "art_1", aliases: ["ext-deezer-artist-9"], source: "deezer", sourceName: "Deezer"),
                AllstarrArtistLink(id: "art_2", source: "apple", basis: .fix, scope: .household),
            ])
        #expect(
            links.notSame == [
                AllstarrArtistLink(
                    id: "art_3", aliases: ["ext-tidal-artist-4"], source: "tidal", basis: .fix, scope: .you)
            ])
        #expect(links.links[0].matches("ext-deezer-artist-9"))
        #expect(links.links[0].matches("art_1"))
        #expect(!links.links[0].matches("ext-tidal-artist-4"))
    }

    /// Links can name the shared album that proved them, and list same-named artists nothing proves yet.
    @Test func candidatesAndAnAlbumsProofDecode() throws {
        let body = #"""
            {"links":[{"id":"art_1","aliases":["ext-spotify-artist-9"],"source":"spotify","sourceName":"Spotify","by":"albums","album":"Smoochies"}],
             "notSame":[],
             "candidates":[
               {"id":"art_7","aliases":["ext-spotiflac-apple-music-artist-721130075"],"source":"spotiflac-apple-music","sourceName":"Apple Music",
                "name":"Ashnikko","artwork":{"url":"/allstarr/v1/artwork/ash"},"reason":"Same name. No matched song or shared album yet."},
               {"id":"art_8","source":"deezer","name":"Ashnikko","artwork":null},
               {"id":"art_bad"}
             ]}
            """#
        let links = try JSONDecoder().decode(AllstarrArtistLinks.self, from: Data(body.utf8))

        #expect(links.links.first?.basis == .albums && links.links.first?.album == "Smoochies")
        #expect(links.candidates.map(\.id) == ["art_7", "art_8"])
        let first = try #require(links.candidates.first)
        #expect(first.pageID == "ext-spotiflac-apple-music-artist-721130075" && first.sourceName == "Apple Music")
        #expect(first.artworkPath == "/allstarr/v1/artwork/ash" && first.reason?.hasPrefix("Same name") == true)
        #expect(links.candidates[1].pageID == "art_8" && links.candidates[1].artworkPath == nil)
        // An older server's answer has no candidates.
        #expect(try JSONDecoder().decode(AllstarrArtistLinks.self, from: Data(Self.body.utf8)).candidates.isEmpty)
    }

    /// While the server compares, the page waits instead of asking. A server that doesn't say so is done.
    @Test func aServerStillComparingSaysSo() throws {
        func checking(_ field: String) throws -> Bool {
            try JSONDecoder().decode(
                AllstarrArtistLinks.self, from: Data(#"{"links":[],"notSame":[],"candidates":[]\#(field)}"#.utf8)
            ).checking
        }
        #expect(try checking(#","checking":true"#))
        #expect(try !checking(#","checking":false"#))
        #expect(try !checking(#","checking":null"#))
        #expect(try !checking(""))
    }

    /// An artist proven by its page on MusicBrainz, or by something newer than this app, is a proven one like any other:
    /// only a person's answer can be taken back.
    @Test func aLinkFromMusicBrainzIsProven() throws {
        let body = #"""
            {"links":[{"id":"art_1","source":"tidal","by":"musicbrainz"},{"id":"art_2","source":"qobuz","by":"newer"}],"notSame":[]}
            """#
        let links = try JSONDecoder().decode(AllstarrArtistLinks.self, from: Data(body.utf8))

        #expect(links.links.map(\.basis) == [.musicbrainz, .songs])
        #expect(links.links.allSatisfy { $0.basis != .fix })
    }

    /// A same-named artist can come with what tells it apart: counts, genres, a few albums and what the two share.
    /// Each part is optional, and a malformed one is left out without losing the artist.
    @Test func candidatesCarryWhatTellsThemApart() throws {
        let body = #"""
            {"candidates":[
               {"id":"art_7","source":"deezer","sourceName":"Deezer","name":"2Pac","albumCount":41,"songCount":455,"genres":["Rap"],
                "albums":[{"title":"All Eyez on Me","year":1996,"artwork":{"url":"/allstarr/v1/artwork/aeom"}},{"title":"Greatest Hits"},{"year":1991}],
                "inCommon":{"albums":["Me Against the World"],"songs":3}},
               {"id":"art_8","source":"tidal","name":"2Pac","albumCount":"many","inCommon":{"albums":[],"songs":0}},
               {"id":"art_9","source":"apple","name":"2Pac"}
             ]}
            """#
        let candidates = try JSONDecoder().decode(AllstarrArtistLinks.self, from: Data(body.utf8)).candidates
        #expect(candidates.map(\.id) == ["art_7", "art_8", "art_9"])

        let deezer = candidates[0].facts
        #expect(deezer.albumCount == 41 && deezer.songCount == 455 && deezer.genres == ["Rap"])
        #expect(
            deezer.albums == [
                .init(title: "All Eyez on Me", year: 1996, artworkPath: "/allstarr/v1/artwork/aeom"),
                .init(title: "Greatest Hits"),
            ])
        #expect(deezer.sharedAlbums == ["Me Against the World"] && deezer.matchedSongs == 3 && deezer.hasCommonGround)
        // Nothing in common is still an answer, which the sheet shows as such.
        #expect(candidates[1].facts.albumCount == nil && candidates[1].facts.hasCommonGround)
        #expect(candidates[1].facts.sharedAlbums == [] && candidates[1].facts.matchedSongs == 0)
        // An older server says nothing, and the sheet falls back to the server's sentence.
        #expect(candidates[2].facts == AllstarrArtistFacts() && !candidates[2].facts.hasCommonGround)

        // Albums the server hadn't read yet are unknown, which isn't the same as none in common.
        #expect(candidates[0].facts.sharedAlbums != nil)
        let unread = #"{"candidates":[{"id":"art_1","source":"deezer","name":"2Pac","inCommon":{"songs":0}}]}"#
        let late = try #require(
            try JSONDecoder().decode(AllstarrArtistLinks.self, from: Data(unread.utf8)).candidates.first)
        #expect(late.facts.sharedAlbums == nil && late.facts.matchedSongs == 0 && late.facts.hasCommonGround)

        // What a candidate shares with a service that is already the library artist's.
        let throughDeezer = #"""
            {"candidates":[
               {"id":"art_1","source":"tidal","name":"2Pac","inCommon":{"albums":[],"songs":0,
                "linked":{"source":"deezer","sourceName":"Deezer","albumCount":12,"albums":["Me Against the World"]}}},
               {"id":"art_2","source":"tidal","name":"2Pac","inCommon":{"albums":[],"songs":0,"linked":"many"}}]}
            """#
        let linked = try JSONDecoder().decode(AllstarrArtistLinks.self, from: Data(throughDeezer.utf8)).candidates
        #expect(linked.first?.facts.linked == .init(source: "deezer", sourceName: "Deezer", albumCount: 12))
        #expect(linked.last?.facts.linked == nil && linked.last?.facts.matchedSongs == 0)

        let identity = #"""
            {"couldBe":[{"name":"2Pac","libraryId":"lib-artist","albumCount":4,"songCount":7,"inCommon":{"songs":2}}]}
            """#
        let couldBe = try #require(
            try JSONDecoder().decode(AllstarrArtistIdentity.self, from: Data(identity.utf8)).couldBe.first)
        #expect(couldBe.facts == AllstarrArtistFacts(albumCount: 4, songCount: 7, matchedSongs: 2))
    }

    /// A service artist says which library artist it is proven to be, or could be.
    @Test func aServiceArtistsIdentityDecodes() throws {
        let proven = #"""
            {"artist":{"id":"art_7","name":"Ashnikko"},
             "libraryArtist":{"id":"art_1","name":"Ashnikko","artwork":{"url":"/Items/lib-artist/Images/Primary"},"libraryId":"lib-artist","by":"albums"}}
            """#
        let identity = try JSONDecoder().decode(AllstarrArtistIdentity.self, from: Data(proven.utf8))
        #expect(
            identity.libraryArtist
                == .init(
                    libraryId: "lib-artist", name: "Ashnikko", artworkPath: "/Items/lib-artist/Images/Primary",
                    by: "albums"
                ))
        #expect(identity.couldBe.isEmpty)

        let unsure = #"""
            {"couldBe":[{"id":"art_1","name":"Ashnikko","artwork":null,"libraryId":"lib-artist","reason":"Same name. No matched song or shared album yet."},
                        {"id":"art_2","name":"No library id"}]}
            """#
        let maybe = try JSONDecoder().decode(AllstarrArtistIdentity.self, from: Data(unsure.utf8))
        #expect(maybe.libraryArtist == nil && maybe.couldBe.map(\.libraryId) == ["lib-artist"])
        #expect(maybe.couldBe.first?.reason?.hasPrefix("Same name") == true)
    }

    @Test func aFixSendsItsAnswerToTheLinkRouteWithTheAccountsAuthorization() async throws {
        let recorder = LinkRequestRecorder()
        let server = ServerTestSession { request in
            recorder.record(request)
            return (try linksResponse(request, status: 200), Data(Self.body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let service = AllstarrService(
            connection: linksTestConnection(server), capabilities: linksTestCapabilities(true))

        let links = try await service.setArtistLink(
            libraryArtistID: "lib-1", serviceArtistID: "ext-deezer-artist-9", same: false, session: server.session
        )

        #expect(links?.notSame.first?.source == "tidal")
        let request = try #require(recorder.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(
            request.url?.path(percentEncoded: false).hasSuffix("/allstarr/v1/artists/lib-1/links/ext-deezer-artist-9")
                == true)
        #expect(
            request.value(forHTTPHeaderField: "Authorization") == #"MediaBrowser Client="Songbird", Token="test-token""#
        )
        #expect(recorder.bodies.first == #"{"same":false}"#)
    }

    @Test func aListenerUndoingTheHouseholdsFixIsTold() async {
        let server = ServerTestSession { request in
            (try linksResponse(request, status: 403), Data(#"{"code":"household_fix"}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let service = AllstarrService(
            connection: linksTestConnection(server), capabilities: linksTestCapabilities(true))

        await #expect(throws: AllstarrLinkError.householdFix) {
            try await service.clearArtistLink(
                libraryArtistID: "lib-1", serviceArtistID: "ext-apple-artist-2", session: server.session)
        }
    }

    @Test func serversWithoutArtistLinksAreNeverAsked() async throws {
        let recorder = LinkRequestRecorder()
        let server = ServerTestSession { request in
            recorder.record(request)
            return (try linksResponse(request, status: 200), Data(Self.body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let service = AllstarrService(
            connection: linksTestConnection(server), capabilities: linksTestCapabilities(false))

        #expect(try await service.artistLinks(libraryArtistID: "lib-1", session: server.session) == nil)
        #expect(recorder.requests.isEmpty)
    }
}

/// The same three answers about albums (`albumLinks`).
struct AllstarrAlbumLinksTests {
    private static let body = #"""
        {"links":[{"id":"alb_a","title":"Paper Moons","artwork":null,"provider":{"id":"orbit","name":"Orbit"},
                   "aliases":["ext-orbit-album-1"],"year":2024,"songCount":12,"by":"titles"},
                  {"id":"alb_b","title":"Paper Moons","artwork":null,"provider":{"id":"comet","name":"Comet"},"by":"fix","scope":"you"},
                  {"id":"alb_c","title":"Paper Moons","artwork":null,"by":"a later word"}],
         "notSame":[{"id":"alb_d","title":"Paper Moons","artwork":null,"by":"fix","scope":"household"}],
         "candidates":[{"id":"alb_e","title":"Paper Moons (Deluxe)","artwork":null,"reason":"Has 4 of the 12 songs here.",
                        "onlyHere":[{"title":"Glasshouse","durationMs":261000},{"durationMs":1}],
                        "onlyThere":[{"title":"Glasshouse (Remix)"}]},
                       {"title":"No id"}]}
        """#

    @Test func theAnswersAndWhatTheyAreAboutDecode() throws {
        let links = try AllstarrAlbumLinks.decode(
            Data(Self.body.utf8),
            connection: JellyfinConnection(
                baseURL: #require(URL(string: "https://jfm.example.com")), authorization: "test", deviceId: "device",
                userId: "user", isAllstarr: true))

        #expect(links.links.map(\.basis) == [.titles, .fix, nil])
        #expect(links.links.first?.pageID == "ext-orbit-album-1")
        #expect(links.notSame.map(\.id) == ["alb_d"])
        let candidate = try #require(links.candidates.first)
        #expect(links.candidates.count == 1 && candidate.reason == "Has 4 of the 12 songs here.")
        #expect(candidate.onlyHere == [.init(title: "Glasshouse", durationMs: 261_000)])
        #expect(candidate.onlyThere == [.init(title: "Glasshouse (Remix)")])
    }

    @Test func anAnswerIsGivenAndTakenBackOnTheAlbumsRoute() async throws {
        let recorder = LinkRequestRecorder()
        let server = ServerTestSession { request in
            recorder.record(request)
            return (try linksResponse(request, status: 200), Data(Self.body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let service = AllstarrService(
            connection: linksTestConnection(server), capabilities: linksTestCapabilities(true, "albumLinks"))

        try await service.setAlbumLink(
            libraryAlbumID: "lib-1", serviceAlbumID: "alb_e", same: true, session: server.session)
        try await service.clearAlbumLink(libraryAlbumID: "lib-1", serviceAlbumID: "alb_e", session: server.session)

        #expect(recorder.requests.map(\.httpMethod) == ["PUT", "DELETE"])
        for request in recorder.requests {
            #expect(
                request.url?.path(percentEncoded: false).hasSuffix("/allstarr/v1/albums/lib-1/links/alb_e") == true)
        }
        #expect(recorder.bodies == [#"{"same":true}"#])
    }

    @Test func aServerWithoutAlbumLinksIsNeverAsked() async throws {
        let recorder = LinkRequestRecorder()
        let server = ServerTestSession { request in
            recorder.record(request)
            return (try linksResponse(request, status: 200), Data(Self.body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let service = AllstarrService(
            connection: linksTestConnection(server), capabilities: linksTestCapabilities(true))

        #expect(try await service.albumLinks(libraryAlbumID: "lib-1", session: server.session) == nil)
        #expect(recorder.requests.isEmpty)
    }
}

private final class LinkRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var recordedBodies: [String] = []

    var requests: [URLRequest] { lock.withLock { recorded } }
    var bodies: [String] { lock.withLock { recordedBodies } }

    func record(_ request: URLRequest) {
        let body =
            request.httpBody
            ?? request.httpBodyStream.map { stream in
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                return data
            }
        lock.withLock {
            recorded.append(request)
            if let body { recordedBodies.append(String(decoding: body, as: UTF8.self)) }
        }
    }
}

private func linksTestConnection(_ server: ServerTestSession) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: server.address, authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
        deviceId: "device", userId: "user", isAllstarr: true
    )
}

private func linksTestCapabilities(_ supportsLinks: Bool, _ feature: String = "artistLinks") -> AllstarrCapabilities {
    AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: [feature: supportsLinks])
}

private func linksResponse(_ request: URLRequest, status: Int) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    return try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
}
