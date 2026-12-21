import Foundation
import JellyfinAPI
import Testing

@testable import ServerKit

struct JellyfinVersionSupportTests {
    @Test(
        arguments: [
            ("10.8.13", true), ("10.8", true), ("9.0.1", true), ("10.9.0", false), ("10.10.7", false),
            ("10.11.11", false),
            ("12.4", false), ("nightly", false), (nil, false),
        ] as [(String?, Bool)])
    func versionsBeforeTheMinimumAreTooOld(version: String?, isTooOld: Bool) {
        #expect(JellyfinVersion.isTooOld(version) == isTooOld)
    }

    @Test func findingAnOldServerSaysItsVersionInsteadOfUnreachable() async throws {
        let server = answering(version: "10.8.13", product: "Jellyfin Server", session: (404, ""))
        defer { withExtendedLifetime(server) {} }

        await #expect(throws: ServerError.jellyfinTooOld(version: "10.8.13")) {
            _ = try await ServerProbe(session: server.session).firstDetected([server.address])
        }
        #expect(
            ServerError.jellyfinTooOld(version: "10.8.13").localizedDescription
                == "This server runs Jellyfin 10.8.13. Songbird needs 10.9 or newer.")
    }

    /// allstarr may give its own version in Jellyfin's place.
    @Test func allstarrIsNotJudgedByJellyfinsVersion() async throws {
        let server = answering(version: "1.9.0", product: "allstarr", session: (404, ""))
        defer { withExtendedLifetime(server) {} }
        let detected = try await ServerProbe(session: server.session).firstDetected([server.address])
        #expect(detected.kind == .allstarr)
    }

    /// A proxy that turns away paths it doesn't know used to make a plain server look like allstarr.
    @Test(arguments: [401, 403])
    func aProxysOwnRefusalIsNotAllstarr(status: Int) async throws {
        let server = answering(version: "10.10.7", product: "Jellyfin Server", session: (status, "<html></html>"))
        defer { withExtendedLifetime(server) {} }
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        #expect(detected.kind == .jellyfin)
    }

    @Test func anAccountTheServerWontLetInHasItsOwnMessage() async throws {
        let server = ServerTestSession { try versionReply($0, 403, "") }
        defer { withExtendedLifetime(server) {} }
        let client = JellyfinAuthClient(
            identity: ClientIdentity(version: "1", deviceName: "Tests", deviceId: "test-device"),
            session: server.session)
        await #expect(throws: ServerError.signInNotAllowed) {
            try await client.signIn(at: server.address, username: "listener", password: "password")
        }
        await #expect(throws: ServerError.signInNotAllowed) {
            try await client.finishQuickConnect(at: server.address, secret: "secret")
        }
    }

    @Test func otherQuickConnectFailuresKeepTheSystemsWordsOut() async throws {
        let server = ServerTestSession { try versionReply($0, 429, "") }
        defer { withExtendedLifetime(server) {} }
        let client = JellyfinAuthClient(
            identity: ClientIdentity(version: "1", deviceName: "Tests", deviceId: "test-device"),
            session: server.session)
        await #expect(throws: ServerError.serverProblem) {
            try await client.startQuickConnect(at: server.address)
        }
        await #expect(throws: ServerError.serverProblem) {
            try await client.isQuickConnectApproved(at: server.address, secret: "secret")
        }
    }

    @Test func aValueNewerThanTheClientDoesNotFailThePage() throws {
        let json = #"""
            {"Items":[{"Id":"song-1","Name":"Song","Type":"HologramSong","MediaType":"Audio",
            "People":[{"Name":"Reader","Type":"Narrator"},{"Name":"Singer","Type":"Artist"}],
            "LockedFields":["Name","SomethingNew"],
            "MediaSources":[{"Container":"flac","Protocol":"Quic",
            "MediaStreams":[{"Type":"Audio","Codec":"flac","VideoRangeType":"Unheard"}]}]}],"TotalRecordCount":1}
            """#
        let page = try JSONDecoder().decode(Components.Schemas.BaseItemDtoQueryResult.self, from: Data(json.utf8))
        let item = try #require(page.items?.first)
        #expect(item._type == nil)
        #expect(item.mediaType?.value1 == .audio)
        #expect(item.people?.map { $0._type?.value1 } == [nil, .artist])
        #expect(item.lockedFields == [.name])
        #expect(item.mediaSources?.first?._protocol == nil)
        #expect(item.mediaSources?.first?.mediaStreams?.first?._type?.value1 == .audio)
    }

    @Test(
        arguments: [
            ("GET", "/Items?parentId=album-1", 20), ("POST", "/Playlists/playlist-1/Items?ids=song-1", 30),
            ("GET", "/Items/ext-service-album-1", nil), ("GET", "/Items?searchTerm=roads", nil),
            ("GET", "/Items/song-1/InstantMix", nil), ("POST", "/allstarr/v1/library/additions", nil),
        ] as [(String, String, TimeInterval?)])
    func requestsHaveTheirOwnTimeLimit(method: String, path: String, limit: TimeInterval?) throws {
        let url = try #require(URL(string: "https://music.example" + path))
        #expect(TransportSecurityClientTransport.timeLimit(method: method, url: url) == limit)
    }

    private func answering(version: String, product: String, session: (Int, String)) -> ServerTestSession {
        ServerTestSession { request in
            switch request.url?.path {
            case "/System/Info/Public":
                try versionReply(
                    request, 200,
                    #"{"Id":"server-1","ServerName":"Home","Version":"\#(version)","ProductName":"\#(product)"}"#)
            case "/allstarr/v1/session": try versionReply(request, session.0, session.1)
            default: try versionReply(request, 404, "")
            }
        }
    }
}

private func versionReply(_ request: URLRequest, _ status: Int, _ body: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]))
    return (response, Data(body.utf8))
}
