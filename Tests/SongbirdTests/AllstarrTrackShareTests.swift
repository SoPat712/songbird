import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

/// A song's links to share, and what the listener says about it.
struct AllstarrTrackShareTests {
    private static let links = #"""
        {"services":[
          {"provider":"orbit","name":"Orbit","url":"https://orbit.example.com/track/1"},
          {"provider":"comet","name":"Comet","url":"https://comet.example.com/song/2"}]}
        """#

    @Test func aSongIsSharedByTheServicesOwnLinks() async throws {
        let server = TrackServer(answers: [(200, Self.links)])

        let links = try await server.service("trackShare").shareLinks(for: "trk_1", session: server.session)

        #expect(links.map(\.name) == ["Orbit", "Comet"])
        #expect(
            links.map(\.url.absoluteString) == [
                "https://orbit.example.com/track/1", "https://comet.example.com/song/2",
            ])
        #expect(server.asked == ["GET /allstarr/v1/tracks/trk_1/share"])
    }

    @Test func aSongNoServiceHasALinkForHasNone() async throws {
        let server = TrackServer(answers: [(404, #"{"code":"no_link"}"#)])

        #expect(try await server.service("trackShare").shareLinks(for: "trk_1", session: server.session).isEmpty)
    }

    @Test func aBrokenServerIsNotASongWithoutLinks() async {
        let server = TrackServer(answers: [(500, "{}")])

        await #expect(throws: AllstarrServiceError.self) {
            try await server.service("trackShare").shareLinks(for: "trk_1", session: server.session)
        }
    }

    @Test func whatTheListenerSaysIsSavedAndTakenBack() async throws {
        let server = TrackServer(answers: [
            (200, #"{"kind":"more","about":"indie pop","until":null}"#),
            (200, #"{"kind":null,"about":null,"until":null}"#),
        ])
        let service = server.service("trackFeedback")

        let said = try await service.setFeedback(.more, on: "trk_1", session: server.session)
        let takenBack = try await service.setFeedback(nil, on: "trk_1", session: server.session)

        #expect(said == AllstarrTrackFeedback(kind: .more, about: "indie pop"))
        #expect(takenBack == AllstarrTrackFeedback(kind: nil))
        #expect(
            server.asked == [
                #"PUT /allstarr/v1/tracks/trk_1/feedback {"kind":"more"}"#, "DELETE /allstarr/v1/tracks/trk_1/feedback",
            ])
    }

    @Test func anOlderServerIsNeverAsked() async throws {
        let server = TrackServer(answers: [])
        let service = server.service("similarAlbums")

        #expect(try await service.shareLinks(for: "trk_1", session: server.session).isEmpty)
        #expect(try await service.feedback(on: "trk_1", session: server.session) == nil)
        #expect(server.asked.isEmpty)
    }
}

/// Gives its answers in turn and keeps what it was asked.
private final class TrackServer: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(status: Int, body: String)]
    private var requests: [String] = []
    private var server: ServerTestSession?

    init(answers: [(Int, String)]) {
        self.answers = answers.map { (status: $0.0, body: $0.1) }
        server = ServerTestSession { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            return try answer(request)
        }
    }

    var asked: [String] { lock.withLock { requests } }
    var session: URLSession { server?.session ?? .shared }

    func service(_ feature: String) -> AllstarrService {
        AllstarrService(
            connection: JellyfinConnection(
                baseURL: server?.address ?? URL(filePath: "/"), authorization: "test", deviceId: "device",
                userId: "user", isAllstarr: true),
            capabilities: AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: [feature: true]))
    }

    private func answer(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let path = url.path(percentEncoded: false)
        let route = path.range(of: "/allstarr/").map { String(path[$0.lowerBound...]) } ?? path
        let body = (request.httpBody ?? request.httpBodyStream.map(Self.read)).flatMap {
            String(bytes: $0, encoding: .utf8)
        }
        let line = [request.httpMethod, route, body].compactMap(\.self).joined(separator: " ")
        let next = lock.withLock {
            requests.append(line)
            return answers.isEmpty ? (status: 500, body: "{}") : answers.removeFirst()
        }
        let response = HTTPURLResponse(
            url: url, statusCode: next.status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])
        return (try #require(response), Data(next.body.utf8))
    }

    private static func read(_ stream: InputStream) -> Data {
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
}
