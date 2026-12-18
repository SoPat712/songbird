import Foundation
import Testing

@testable import PlaybackEngine

struct AllstarrPlaybackRequestsTests {
    @Test func aStreamAnswerRecordsItsRequestForTheSongHyphenated() throws {
        let url = try #require(URL(string: "http://server/Audio/ext-deezer-song-1/universal?api_key=x"))
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: 403, httpVersion: nil,
                headerFields: ["X-Allstarr-Playback-Request": "01a1c925535c7985b03db9c4e936ce2e"]
            ))
        StreamDiagnostics.recordPlaybackRequest(response)
        #expect(AllstarrPlaybackRequests.latest(for: "ext-deezer-song-1") == "01a1c925-535c-7985-b03d-b9c4e936ce2e")
    }

    @Test func downloadsNameTheSongToo() throws {
        let url = try #require(URL(string: "http://server/Items/song-2/Download"))
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: 503, httpVersion: nil,
                headerFields: ["X-Allstarr-Playback-Request": "ABCDEF0123456789ABCDEF0123456789"]
            ))
        StreamDiagnostics.recordPlaybackRequest(response)
        #expect(AllstarrPlaybackRequests.latest(for: "song-2") == "abcdef01-2345-6789-abcd-ef0123456789")
    }

    @Test func malformedValuesAreIgnored() throws {
        let url = try #require(URL(string: "http://server/Audio/song-3/stream"))
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: ["X-Allstarr-Playback-Request": "not-an-id"]
            ))
        StreamDiagnostics.recordPlaybackRequest(response)
        #expect(AllstarrPlaybackRequests.latest(for: "song-3") == nil)
    }
}
