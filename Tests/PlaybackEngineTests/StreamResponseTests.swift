import Foundation
import Testing

@testable import PlaybackEngine

struct StreamResponseTests {
    private func answer(_ status: Int, _ headers: [String: String]) -> HTTPURLResponse {
        HTTPURLResponse(
            url: URL(string: "https://jfm.example.com/Audio/1/stream")!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: headers)!
    }

    /// Only allstarr's own mark says waiting won't help: a plain server's 503 during a restart, or one with
    /// Retry-After, keeps the song waiting.
    @Test func onlyTheServersMarkSaysASongCantPlay() {
        #expect(StreamResponse.saysUnplayable(answer(503, ["X-Allstarr-Playback": "unplayable"])))
        #expect(StreamResponse.saysUnplayable(answer(503, ["x-allstarr-playback": "Unplayable"])))
        #expect(!StreamResponse.saysUnplayable(answer(503, [:])))
        #expect(!StreamResponse.saysUnplayable(answer(503, ["Retry-After": "15"])))
    }
}
