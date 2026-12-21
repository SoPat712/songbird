import Foundation
import Testing

@testable import PlaybackEngine

struct StreamResponseTests {
    private static let stream = URL(filePath: "/Audio/1/stream")

    private func answer(_ status: Int, _ headers: [String: String]) throws -> HTTPURLResponse {
        try #require(
            HTTPURLResponse(url: Self.stream, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
    }

    /// Only allstarr's own mark says waiting won't help: a plain server's 503 during a restart, or one with
    /// Retry-After, keeps the song waiting.
    @Test func onlyTheServersMarkSaysASongCantPlay() throws {
        #expect(StreamResponse.saysUnplayable(try answer(503, ["X-Allstarr-Playback": "unplayable"])))
        #expect(StreamResponse.saysUnplayable(try answer(503, ["x-allstarr-playback": "Unplayable"])))
        #expect(!StreamResponse.saysUnplayable(try answer(503, [:])))
        #expect(!StreamResponse.saysUnplayable(try answer(503, ["Retry-After": "15"])))
    }
}
