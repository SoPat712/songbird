import Foundation
import ServerKit
import SongbirdModels
import Testing

struct MusicServerDetectionTests {
    @Test(arguments: [false, true])
    func distinguishesJellyfinAndAllstarrBeforeSignIn(allstarr: Bool) async throws {
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            if url.path(percentEncoded: false) == "/System/Info/Public" {
                return try musicDetectionResponse(
                    request, status: 200,
                    body: #"{"Id":"server-1","ServerName":"Home Music","Version":"10.10.7","ProductName":"Jellyfin"}"#)
            }
            if url.path(percentEncoded: false) == "/allstarr/v1/session", allstarr {
                return try musicDetectionResponse(
                    request, status: 200, body: #"{"serverVersion":"1","features":{"tracksFacts":true}}"#)
            }
            return try musicDetectionResponse(request, status: 404, body: "")
        }
        defer { withExtendedLifetime(server) {} }

        let detected = try await ServerProbe(session: server.session).detect(at: server.address)

        #expect(detected.kind == (allstarr ? .allstarr : .jellyfin))
        #expect(detected.productName == "Jellyfin")
        #expect(detected.summary.id == "server-1")
        #expect(detected.summary.name == "Home Music")
        #expect(detected.summary.version == "10.10.7")
        #expect(!detected.isOpenSubsonic)
        #expect(!detected.supportsAPIKey)
    }

    /// Before sign-in allstarr's session may refuse an unsigned look: that is allstarr, whatever the product is
    /// called. Only a missing route, or no answer, is plain Jellyfin.
    @Test(arguments: [(401, true), (403, true), (404, false), (nil, false)] as [(Int?, Bool)])
    func aSessionThatRefusesAnUnsignedLookMeansAllstarr(status: Int?, isAllstarr: Bool) async throws {
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            if url.path(percentEncoded: false) == "/System/Info/Public" {
                return try musicDetectionResponse(
                    request, status: 200,
                    body:
                        #"{"Id":"server-1","ServerName":"Home Music","Version":"10.10.7","ProductName":"Jellyfin Server"}"#
                )
            }
            #expect(url.path(percentEncoded: false) == "/allstarr/v1/session")
            guard let status else { throw URLError(.timedOut) }
            return try musicDetectionResponse(
                request, status: status, body: #"{"code":"unauthorized","error":"Sign in."}"#)
        }
        defer { withExtendedLifetime(server) {} }

        let detected = try await ServerProbe(session: server.session).detect(at: server.address)

        #expect(detected.kind == (isAllstarr ? .allstarr : .jellyfin))
        #expect(detected.summary.id == "server-1" && detected.productName == "Jellyfin Server")
    }

    @Test(arguments: [401, 403])
    func anAddressThatTurnsSongbirdAwaySaysSoInsteadOfUnreachable(status: Int) async throws {
        let server = ServerTestSession { request in
            try musicDetectionResponse(request, status: status, body: "Access denied")
        }
        defer { withExtendedLifetime(server) {} }

        await #expect(throws: ServerError.accessRefused) {
            _ = try await ServerProbe(session: server.session).firstDetected([server.address])
        }
    }

    @Test func anAddressWhereNothingAnswersAsAMusicServerIsUnreachableAsBefore() async throws {
        let server = ServerTestSession { request in try musicDetectionResponse(request, status: 404, body: "") }
        defer { withExtendedLifetime(server) {} }

        await #expect(throws: ServerError.unreachable) {
            _ = try await ServerProbe(session: server.session).firstDetected([server.address])
        }
    }

    @Test func recognizesNavidromeMetadataAndTheSharedProbeContract() async throws {
        let requests = MusicDetectionPaths()
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            await requests.record(url.path(percentEncoded: false))
            switch url.lastPathComponent {
            case "ping.view":
                return try musicDetectionResponse(
                    request, status: 200,
                    body:
                        #"{"subsonic-response":{"status":"failed","version":"1.16.1","type":"navidrome","serverVersion":"0.54.4","openSubsonic":true,"error":{"code":40,"message":"Authentication required"}}}"#
                )
            case "getOpenSubsonicExtensions.view":
                return try musicDetectionResponse(
                    request, status: 200,
                    body:
                        #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"apiKeyAuthentication","versions":[1]}]}}"#
                )
            default:
                return try musicDetectionResponse(request, status: 404, body: "")
            }
        }
        defer { withExtendedLifetime(server) {} }
        let address = server.address.appending(path: "music")
        let probe = ServerProbe(session: server.session)

        let detected = try await probe.firstDetected([address])
        let summary = try await probe.summary(at: address)
        let reachable = try await probe.firstReachable([address], serverId: detected.summary.id)

        #expect(detected.kind == .subsonic)
        #expect(detected.productName == "Navidrome")
        #expect(detected.summary.version == "0.54.4")
        #expect(detected.summary.address == address)
        #expect(detected.isOpenSubsonic)
        #expect(detected.supportsAPIKey)
        #expect(summary.id == detected.summary.id)
        #expect(reachable.id == detected.summary.id)
        let paths = await requests.values
        #expect(paths.contains("/music/rest/ping.view"))
        #expect(paths.contains("/music/rest/getOpenSubsonicExtensions.view"))
        #expect(!paths.contains { $0.contains("allstarr") })
    }
}

private actor MusicDetectionPaths {
    private(set) var values: [String] = []
    func record(_ path: String) { values.append(path) }
}

private func musicDetectionResponse(_ request: URLRequest, status: Int, body: String) throws -> (HTTPURLResponse, Data)
{
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}
