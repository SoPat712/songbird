import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import ServerKit
import Testing

struct ServerDateTranscoderTests {
    private let transcoder = ServerDateTranscoder()

    private func date(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0, ms: Int = 0
    ) -> Date {
        var components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        components.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: components)!.addingTimeInterval(Double(ms) / 1_000)
    }

    /// The shapes a Jellyfin 12 server returned for DateCreated and PremiereDate.
    @Test(arguments: [
        ("2026-11-02T10:22:33.1234567Z", 123),
        ("2026-11-02T10:22:33.123456Z", 123),
        ("2026-11-02T10:22:33.12345Z", 123),
        ("2026-11-02T10:22:33.5Z", 500),
        ("2026-11-02T10:22:33Z", 0),
        ("2026-11-02T10:22:33.1234567", 123),
    ])
    func readsJellyfinDates(_ text: String, milliseconds: Int) throws {
        #expect(try transcoder.decode(text) == date(2026, 11, 2, 10, 22, 33, ms: milliseconds))
    }

    @Test func readsOffsetsAndDateOnly() throws {
        #expect(try transcoder.decode("2026-11-02T12:22:33.000+02:00") == date(2026, 11, 2, 10, 22, 33))
        #expect(try transcoder.decode("2026-11-02") == date(2026, 11, 2))
        #expect(try transcoder.decode("0001-01-01T00:00:00Z") == date(1, 1, 1))
    }

    @Test func rejectsNonDates() {
        #expect(throws: (any Error).self) { try transcoder.decode("yesterday") }
        #expect(throws: (any Error).self) { try transcoder.decode("2026-11-02T10:22:33.123Z trailing") }
    }

    @Test func encodesWhatItReads() throws {
        let value = date(2026, 11, 2, 10, 22, 33, ms: 250)
        #expect(try transcoder.decode(transcoder.encode(value)) == value)
    }

    /// Albums from a real server carry seven-digit fractional seconds; the whole page used to fail.
    @Test func albumsWithJellyfinDatesDecode() async throws {
        let body =
            #"{"Items":[{"Id":"album-1","Name":"Two Moons","AlbumArtist":"Juno Reyes","DateCreated":"2026-11-02T10:22:33.1234567Z","PremiereDate":"2019-04-05T00:00:00.0000000Z","ProductionYear":2019}],"TotalRecordCount":1}"#
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example")!,
            authorization: #"MediaBrowser Client="Songbird", Token="t""#,
            deviceId: "d", userId: "u", isAllstarr: false
        )
        let page = try await JellyfinLibrary(connection: connection, transport: FixedJSONTransport(body: body)).albums(
            startIndex: 0, limit: 10)
        #expect(page.albums.map(\.title) == ["Two Moons"])
        #expect(page.albums.first?.dateAdded == date(2026, 11, 2, 10, 22, 33, ms: 123))
    }
}

struct ServerCompatibilityTests {
    /// Jellyfin 12 added keys to MediaStream; unknown keys must not fail the page.
    @Test func songsWithUnknownServerKeysDecode() async throws {
        let body =
            #"{"Items":[{"Id":"song-1","Name":"Two Moons","Type":"Audio","Album":"Ohio","AlbumId":"album-1","RunTimeTicks":2400000000,"FieldFromTheFuture":{"Nested":true},"MediaSources":[{"Id":"source-1","Container":"flac","MediaStreams":[{"Type":"Audio","Codec":"flac","IsOriginal":true,"SomethingNew":7}]}]}],"TotalRecordCount":1}"#
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example")!,
            authorization: #"MediaBrowser Client="Songbird", Token="t""#,
            deviceId: "d", userId: "u", isAllstarr: false
        )
        let page = try await JellyfinLibrary(connection: connection, transport: FixedJSONTransport(body: body)).songs(
            startIndex: 0, limit: 10)
        #expect(page.songs.map(\.track.title) == ["Two Moons"])
    }
}

struct SongArtworkTests {
    /// External (allstarr) songs carry their own Primary image and no album image.
    @Test func songsFallBackToTheirOwnCover() throws {
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example")!,
            authorization: #"MediaBrowser Client="Songbird", Token="t""#,
            deviceId: "d", userId: "u", isAllstarr: true
        )
        let library = JellyfinLibrary(connection: connection)
        let external = try JSONDecoder().decode(
            Components.Schemas.BaseItemDto.self,
            from: Data(#"{"Id":"ext-deezer-song-1","Name":"UFO","ImageTags":{"Primary":"own"}}"#.utf8)
        )
        let local = try JSONDecoder().decode(
            Components.Schemas.BaseItemDto.self,
            from: Data(
                #"{"Id":"song-2","Name":"Liquid","AlbumId":"album-2","AlbumPrimaryImageTag":"album","ImageTags":{"Primary":"own"}}"#
                    .utf8)
        )
        #expect(try library.playableTrack(from: external).artworkURL?.path == "/Items/ext-deezer-song-1/Images/Primary")
        #expect(try library.playableTrack(from: local).artworkURL?.path == "/Items/album-2/Images/Primary")
    }
}

private struct FixedJSONTransport: ClientTransport {
    let body: String
    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        (HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]), HTTPBody(self.body))
    }
}
