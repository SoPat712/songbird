import Foundation
import Synchronization
import Testing

/// Answers allstarr's own reads in memory, numbering each request: songs' facts
/// (`GET /allstarr/v1/tracks/facts?ids=`, with the helpers below) or whatever a suite's `reply` gives. A connection
/// reaches it at `address` through `session`.
final class AllstarrTestServer: Sendable {
    struct Request: Sendable {
        let request: URLRequest
        let number: Int

        var path: String? { request.url?.path(percentEncoded: false) }

        var ids: [String] {
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
            return query.first { $0.name == "ids" }?.value?.split(separator: ",").map(String.init) ?? []
        }
    }

    struct Reply: Sendable {
        var status = 200
        let body: String

        /// Each asked id's facts, under a track that names it as an alias.
        static func facts(_ ids: [String], saved: Bool = true) -> Reply {
            tracks(ids.map { track($0, ["saved": saved]) })
        }

        static func tracks(_ tracks: [String], missing: [String] = []) -> Reply {
            let missing = missing.map { #""\#($0)""# }.joined(separator: ",")
            return Reply(body: #"{"tracks":[\#(tracks.joined(separator: ","))],"missing":[\#(missing)]}"#)
        }
    }

    /// One song's facts as allstarr writes them: a track whose aliases hold `id`, with `fields` in place of the
    /// defaults (a song from the library, not saved, kept nowhere, without lyrics).
    static func track(_ id: String, _ fields: [String: Any] = [:]) -> String {
        var track: [String: Any] = [
            "id": "trk_\(id)", "aliases": [id], "isExternal": false, "saved": false,
            "keep": ["state": "none", "progress": NSNull()],
            "lyrics": ["available": false, "format": NSNull(), "source": NSNull()],
        ]
        track.merge(fields) { _, new in new }
        let data = (try? JSONSerialization.data(withJSONObject: track, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private final class Log: Sendable {
        let requests = Mutex<[Request]>([])
    }

    private let log: Log
    private let server: ServerTestSession

    init(reply: @escaping @Sendable (Request) async throws -> Reply) {
        let log = Log()
        self.log = log
        server = ServerTestSession { request in
            let numbered = log.requests.withLock { requests in
                let numbered = Request(request: request, number: requests.count + 1)
                requests.append(numbered)
                return numbered
            }
            let answer = try await reply(numbered)
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                ))
            return (response, Data(answer.body.utf8))
        }
    }

    var requests: [Request] { log.requests.withLock { $0 } }
    /// Every id asked for, in the order asked.
    var ids: [String] { requests.flatMap(\.ids) }
    var session: URLSession { server.session }
    var address: URL { server.address }

    func waitForRequests(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: TestPatience.wait)
        while requests.count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(requests.count >= count)
    }
}
