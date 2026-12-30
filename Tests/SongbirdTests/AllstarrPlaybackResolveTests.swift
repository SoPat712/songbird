import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

@Suite(.patientLimit)
struct AllstarrPlaybackResolveTests {
    @Test func asksForADownloadLinkAndReadsTheAnswer() async throws {
        let asked = Mutex<[PlaybackResolveBody]>([])
        let server = ServerTestSession { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path(percentEncoded: false).hasSuffix("/allstarr/v1/playback/resolve") == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "resolve-token")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = try playbackResolveBody(request)
            asked.withLock { $0.append(body) }
            // The whole answer as the server writes it, with the fields the app doesn't read.
            return try playbackResolveResponse(
                request,
                body: #"""
                    {"url":"https://media.example.test/allstarr/v1/stream/signed-token",
                     "expiresAt":"2026-11-22T09:30:00.1234567+00:00","playbackId":"pb_1","cacheKey":"3f9a",
                     "source":{"container":"flac","codec":"flac","bitrate":2800000,"sampleRate":96000,"bitDepth":24,"isLossless":true},
                     "delivered":{"container":"aac","codec":"aac","bitrate":96000,"sampleRate":48000,"bitDepth":null,"isLossless":false},
                     "transcoded":true,"contentLength":null,"seek":"bytes","trackGainDb":-7.5,"albumGainDb":null,
                     "provider":{"id":"library","name":"Library"},"routeReason":"library","loweredBy":null}
                    """#)
        }
        defer { withExtendedLifetime(server) {} }
        let resolver = AllstarrPlaybackResolver(connection: playbackResolveConnection(server), session: server.session)

        let answer = try await resolver.resolve(trackId: "ext-deezer-song-1", tier: .low, purpose: .download)

        #expect(
            asked.withLock { $0 } == [
                PlaybackResolveBody(trackId: "ext-deezer-song-1", tier: "low", purpose: "download")
            ])
        #expect(answer.url.absoluteString == "https://media.example.test/allstarr/v1/stream/signed-token")
        // The server writes seven fractional digits; a date keeps milliseconds.
        let expiresAt = try ServerDateTranscoder().decode("2026-11-22T09:30:00.123Z")
        #expect(answer.expiresAt == expiresAt)
        #expect(answer.cacheKey == "3f9a")
        #expect(answer.transcoded && answer.contentLength == nil && answer.answersByteRanges)
        #expect(
            answer.source
                == AllstarrResolvedPlayback.Format(
                    container: "flac", codec: "flac", bitrate: 2_800_000, sampleRate: 96_000, bitDepth: 24,
                    isLossless: true
                ))
        #expect(
            answer.delivered
                == AllstarrResolvedPlayback.Format(
                    container: "aac", codec: "aac", bitrate: 96_000, sampleRate: 48_000, bitDepth: nil,
                    isLossless: false
                ))
        // The answer has no icons: they are where the server's other answers say they are.
        let icon = server.address.appending(path: "allstarr/v1/providers/library/icon")
        #expect(
            answer.provider
                == AllstarrProvider(
                    id: "library", name: "Library", iconURL: icon,
                    glyphURL: icon.appending(queryItems: [URLQueryItem(name: "variant", value: "glyph")])
                ))
    }

    @Test func onlyTheLinkIsRequired() throws {
        let original = try JSONDecoder().decode(
            AllstarrResolvedPlayback.self,
            from: Data(
                #"""
                {"url":"https://media.example.test/allstarr/v1/stream/t","transcoded":false,"contentLength":38614939,"seek":"none"}
                """#.utf8))
        #expect(original.contentLength == 38_614_939)
        #expect(!original.transcoded && !original.answersByteRanges)
        #expect(original.expiresAt == nil && original.cacheKey == nil && original.delivered == nil)
        #expect(original.provider == nil)
        let unnamed = try JSONDecoder().decode(
            AllstarrResolvedPlayback.self,
            from: Data(#"{"url":"https://media.example.test/allstarr/v1/stream/t","provider":{"id":null}}"#.utf8))
        #expect(unnamed.provider == nil)
        // A link that isn't a whole address can't be fetched as given.
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(
                AllstarrResolvedPlayback.self, from: Data(#"{"url":"/allstarr/v1/stream/t"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(AllstarrResolvedPlayback.self, from: Data(#"{"cacheKey":"3f9a"}"#.utf8))
        }
    }

    @Test func everyTierHasTheServersName() {
        #expect(
            AllstarrPlaybackTier.allCases.map(\.rawValue) == [
                "original", "lossless", "high", "normal", "low", "lowest",
            ])
    }

    /// A link is asked for once: each answer is a new link, so trying again is the caller's choice.
    @Test func aBusyServerIsToldApartAndNotAskedTwice() async throws {
        let calls = Mutex(0)
        let server = ServerTestSession { request in
            calls.withLock { $0 += 1 }
            return try playbackResolveResponse(request, body: #"{"code":"busy","error":"Restarting"}"#, status: 503)
        }
        defer { withExtendedLifetime(server) {} }
        let resolver = AllstarrPlaybackResolver(connection: playbackResolveConnection(server), session: server.session)

        await #expect(throws: AllstarrServiceError.unavailable) {
            try await resolver.resolve(trackId: "song", tier: .original, purpose: .download)
        }
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func readsHowMuchTheLibraryHolds() async throws {
        let server = ServerTestSession { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path(percentEncoded: false).hasSuffix("/allstarr/v1/library/size") == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "resolve-token")
            return try playbackResolveResponse(
                request, body: #"{"tracks":12000,"durationMs":2880000000,"bytes":310000000000,"sizedTracks":11990}"#
            )
        }
        defer { withExtendedLifetime(server) {} }

        let size = try await AllstarrLibrarySize.read(
            connection: playbackResolveConnection(server), session: server.session)

        #expect(
            size
                == AllstarrLibrarySize(
                    tracks: 12_000, durationMs: 2_880_000_000, bytes: 310_000_000_000, sizedTracks: 11_990
                ))
    }
}

// MARK: - A stand-in for the server's resolver, shared with the download tests

/// What a resolve request carries.
struct PlaybackResolveBody: Decodable, Equatable, Sendable {
    let trackId: String
    let tier: String
    let purpose: String
}

/// Reads a resolve request's JSON, which URLSession hands a stub as a stream.
func playbackResolveBody(_ request: URLRequest) throws -> PlaybackResolveBody {
    var data = request.httpBody ?? Data()
    if request.httpBody == nil {
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
    return try JSONDecoder().decode(PlaybackResolveBody.self, from: data)
}

func playbackResolveResponse(_ request: URLRequest, body: String, status: Int = 200) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}

/// A resolve answer for a download at a converted quality, as the server writes one before the copy exists.
func playbackResolveAnswer(
    link: String, cacheKey: String = "copy-1", expiresIn seconds: TimeInterval = 12 * 3_600,
    provider: String? = nil
) -> String {
    let expiresAt = Date().addingTimeInterval(seconds).formatted(.iso8601)
    let service = provider.map { #"{"id":"\#($0)","name":"\#($0)"}"# } ?? "null"
    return #"""
        {"url":"\#(link)","expiresAt":"\#(expiresAt)","playbackId":"playback","cacheKey":"\#(cacheKey)",
         "source":{"container":"flac","codec":"flac","bitrate":2800000,"sampleRate":96000,"bitDepth":24,"isLossless":true},
         "delivered":{"container":"aac","codec":"aac","bitrate":96000,"sampleRate":48000,"bitDepth":null,"isLossless":false},
         "transcoded":true,"contentLength":null,"seek":"bytes","provider":\#(service)}
        """#
}

private func playbackResolveConnection(_ server: ServerTestSession) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: server.address, authorization: "resolve-token", deviceId: "device", userId: "user", isAllstarr: true
    )
}
