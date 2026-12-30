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

    /// A download of the playing song can end while the song streams, and is no stream of it.
    @Test func aWholeFileIsKeptApartFromTheStream() throws {
        func answer(_ path: String, _ id: String) throws -> HTTPURLResponse {
            let url = try #require(URL(string: "http://server/\(path)"))
            return try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: ["X-Allstarr-Playback-Request": id]))
        }
        let first = "11111111-1111-1111-1111-111111111111"
        let file = "22222222-2222-2222-2222-222222222222"
        let second = "33333333-3333-3333-3333-333333333333"
        StreamDiagnostics.recordPlaybackRequest(
            try answer("Audio/song-4/stream", first.replacing("-", with: "")))
        AllstarrPlaybackRequests.note(try answer("Items/song-4/Download", file.replacing("-", with: "")))
        #expect(AllstarrPlaybackRequests.latestStream(for: "song-4") == first)
        #expect(AllstarrPlaybackRequests.latestFile(for: "song-4") == file)
        #expect(AllstarrPlaybackRequests.latest(for: "song-4") == file)

        StreamDiagnostics.recordPlaybackRequest(
            try answer("Audio/song-4/stream", second.replacing("-", with: "")))
        #expect(AllstarrPlaybackRequests.latestStream(for: "song-4") == second)
        #expect(AllstarrPlaybackRequests.latestFile(for: "song-4") == nil)
        #expect(AllstarrPlaybackRequests.latest(for: "song-4") == second)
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
