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

    /// A Subsonic server refuses a song with a 200, and says why in the body, in XML or JSON.
    @Test(arguments: [
        (#"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":40,"message":"Wrong"}}}"#, 401),
        (#"<subsonic-response status="failed"><error code="40" message="Wrong"/></subsonic-response>"#, 401),
        (#"{"subsonic-response":{"status":"failed","error":{"message":"No", "code" : 50}}}"#, 403),
        (#"<subsonic-response status="failed"><error code="70" message="Gone"/></subsonic-response>"#, 404),
        (#"{"subsonic-response":{"status":"failed","error":{"code":0,"message":"Broke"}}}"#, 500),
        ("", 500),
    ])
    func aMessageInPlaceOfASongSaysWhy(message: String, status: Int) {
        #expect(StreamResponse.status(ofMessage: Data(message.utf8)) == status)
    }

    @Test func aSongIsNeverTakenForAPage() throws {
        for type in ["audio/flac", "audio/mpeg", "application/octet-stream", "application/ogg", "text/plain"] {
            let song = try answer(200, ["Content-Type": type])
            #expect(!StreamResponse.isWebPage(song) && !StreamResponse.isMessage(song), "\(type)")
        }
        #expect(StreamResponse.isWebPage(try answer(200, ["Content-Type": "text/html; charset=utf-8"])))
        #expect(StreamResponse.isMessage(try answer(200, ["Content-Type": "application/json"])))
        // An error status already says what it is.
        #expect(!StreamResponse.isWebPage(try answer(502, ["Content-Type": "text/html"])))
    }
}
