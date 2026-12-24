import AllstarrAPI
import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import PlaybackEngine
import ServerKit
import SongbirdModels
import Testing

struct JellyfinPlaybackTests {
    private func connection(isAllstarr: Bool = false) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!,
            authorization: #"MediaBrowser Client="Songbird", Token="private-token""#,
            deviceId: "device & one",
            userId: "user-1",
            isAllstarr: isAllstarr
        )
    }

    @Test(arguments: [false, true])
    func middlewareAuthenticatesAndStripsMarkersOnlyForAllstarr(isAllstarr: Bool) async throws {
        let connection = connection(isAllstarr: isAllstarr)
        let transport = JellyfinRecordingTransport { _, _ in .json(#"{"Items":[],"TotalRecordCount":0}"#) }
        _ = try await connection.makeClient(transport: transport).getItems(.init())
        let requests = await transport.requests
        let request = try #require(requests.first)
        #expect(request.request.headerFields[.authorization] == connection.authorization)
        let titleMarkers = try #require(HTTPField.Name(AllstarrHeaders.titleMarkers))
        #expect(request.request.headerFields[titleMarkers] == (isAllstarr ? "none" : nil))
        #expect(request.baseURL == connection.baseURL)
        #expect(request.operationID == "GetItems")
    }

    @Test func originalFLACUsesAuthenticatedFile() async throws {
        let connection = connection(isAllstarr: true)
        let resolver = JellyfinStreamResolver(connection: connection, networkKind: { .wifi })
        let source = try await resolver.source(
            for: PlayableTrack(id: "song-1", title: "Song", artist: "Artist", container: "flac"))
        guard case .file(let url, let headers, let container) = source else {
            Issue.record("Expected an original file")
            return
        }
        #expect(url.path == "/jellyfin/Audio/song-1/stream")
        #expect(query(url)["static"] == "true")
        #expect(query(url)["mediaSourceId"] == "song-1")
        #expect(query(url)["deviceId"] == "device & one")
        #expect(headers["Authorization"] == connection.authorization)
        #expect(headers[AllstarrHeaders.titleMarkers] == "none")
        #expect(container == "flac")
        expectNoToken(in: url)
    }

    @Test func originalOpusFallsBackTo320MP3() async throws {
        let resolver = JellyfinStreamResolver(connection: connection(), networkKind: { .wifi })
        let track = PlayableTrack(id: "opus-1", title: "Song", artist: "Artist", container: "opus")
        let source = try await resolver.source(for: track)
        try expectTranscode(source, bitrate: 320_000)
    }

    @Test func cellularHighKeeps256MP3AndTranscodesFLAC() async throws {
        let resolver = JellyfinStreamResolver(
            connection: connection(), settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular })
        let mp3 = PlayableTrack(id: "mp3-1", title: "Song", artist: "Artist", container: "mp3", bitrate: 256_000)
        let direct = try await resolver.source(for: mp3)
        guard case .file(let url, let headers, _) = direct else {
            Issue.record("Expected the smaller original MP3")
            return
        }
        #expect(query(url)["static"] == "true")
        #expect(headers["Authorization"] == connection().authorization)
        expectNoToken(in: url)
        let flac = PlayableTrack(id: "flac-1", title: "Song", artist: "Artist", container: "flac", bitrate: 900_000)
        try expectTranscode(try await resolver.source(for: flac), bitrate: 320_000)
    }

    @Test(arguments: [StreamingQuality.normal, .low])
    func cellularUsesSelectedBitrate(quality: StreamingQuality) async throws {
        let resolver = JellyfinStreamResolver(
            connection: connection(),
            settings: StreamingQualitySettings(onCellular: quality),
            networkKind: { .cellular }
        )
        let track = PlayableTrack(id: "song-1", title: "Song", artist: "Artist", container: "flac")
        try expectTranscode(try await resolver.source(for: track), bitrate: try #require(quality.bitrate))
    }

    /// An M4A at a low bitrate is AAC in practice (stereo ALAC runs far higher), so with no codec metadata it streams
    /// as is; a known ALAC codec still transcodes.
    @Test func m4aBitrateShortcutSkipsKnownALAC() async throws {
        let track = PlayableTrack(id: "m4a-1", title: "Song", artist: "Artist", container: "m4a", bitrate: 256_000)
        let aac = JellyfinStreamResolver(
            connection: connection(), settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular },
            audioCodec: { _ in "aac" })
        guard case .file = try await aac.source(for: track) else {
            Issue.record("Expected an original M4A containing AAC")
            return
        }
        let alac = JellyfinStreamResolver(
            connection: connection(), settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular },
            audioCodec: { _ in "alac" })
        try expectTranscode(try await alac.source(for: track), bitrate: 320_000)
        let unknown = JellyfinStreamResolver(
            connection: connection(), settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular })
        guard case .file = try await unknown.source(for: track) else {
            Issue.record("Expected an original M4A at an AAC bitrate")
            return
        }
    }

    @Test func streamEncodesItemAndSessionIdentifiers() async throws {
        let resolver = JellyfinStreamResolver(
            connection: connection(),
            settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular },
            playSessionId: { "session + & ?/#" }
        )
        let id = "external/song ?#&"
        let source = try await resolver.source(
            for: PlayableTrack(id: id, title: "Song", artist: "Artist", container: "opus"))
        guard case .transcode(let url, _, _) = source else {
            Issue.record("Expected a transcode")
            return
        }
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.percentEncodedPath == "/jellyfin/Audio/external%2Fsong%20%3F%23%26/stream.mp3")
        #expect(query(url)["mediaSourceId"] == id)
        #expect(query(url)["playSessionId"] == "session + & ?/#")
        #expect(url.absoluteString.contains("session%20%2B%20%26%20%3F%2F%23"))
        expectNoToken(in: url)
    }

    @Test func mapsSongMetadataAndGains() throws {
        let item = try JSONDecoder().decode(Components.Schemas.BaseItemDto.self, from: Data(jellyfinSongFixture.utf8))
        let library = JellyfinLibrary(connection: connection())
        let track = try library.playableTrack(from: item, albumGain: -4.5)
        #expect(track.id == "song-2")
        #expect(track.title == "Northbound")
        #expect(track.artist == "Juno Reyes & Ada Mirren")
        #expect(track.album == "Open Roads")
        #expect(track.albumId == "album-1")
        #expect(track.discNumber == 2)
        #expect(track.trackNumber == 3)
        #expect(track.duration == 205.25)
        #expect(track.trackGain == -3.25)
        #expect(track.albumGain == -4.5)
        #expect(track.container == "flac")
        #expect(track.bitrate == 2_304_000)
        #expect(track.artworkURL?.path == "/jellyfin/Items/album-1/Images/Primary")
        #expect(track.artworkURL.flatMap { query($0)["tag"] } == "album-tag")
        let quality = library.audioQuality(from: item)
        #expect(quality.codec == "flac")
        #expect(quality.bitDepth == 24)
        #expect(quality.sampleRate == 96_000)
        #expect(quality.badge == "Hi-Res Lossless")
        #expect(library.artworkURL(itemId: "no-image", tag: nil) == nil)
    }

    @Test func qualityBadgesDescribeLosslessResolution() {
        #expect(
            AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000).badge == "Hi-Res Lossless")
        #expect(AudioQuality(codec: "alac", isLossless: true, bitDepth: 16, sampleRate: 44_100).badge == "Lossless")
        #expect(AudioQuality(codec: "mp3", isLossless: false, bitrate: 320_000).badge == nil)
    }

    @Test func reportsOrderedEventsWithTicksAndPlayMethod() async throws {
        let transport = JellyfinRecordingTransport { _, _ in .noContent }
        let reporter = JellyfinPlaybackReporter(connection: connection(), transport: transport)
        let track = PlayableTrack(id: "song-1", title: "Song", artist: "Artist")
        await reporter.started(
            track: track, playSessionId: "session-1", positionSeconds: 1.25, isPaused: false, method: .directPlay)
        await reporter.progress(
            track: track, playSessionId: "session-1", positionSeconds: 11.5, isPaused: true, method: .transcode)
        await reporter.stopped(track: track, playSessionId: "session-1", positionSeconds: 20.75)
        let requests = try await transport.waitForRequests(3)
        #expect(
            requests.map(\.operationID) == ["ReportPlaybackStart", "ReportPlaybackProgress", "ReportPlaybackStopped"])
        #expect(
            requests.map { $0.request.path } == [
                "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped",
            ])
        #expect(requests.allSatisfy { $0.request.method == .post })
        let bodies = try requests.map { try JSONDecoder().decode(PlaybackReportBody.self, from: $0.body) }
        #expect(bodies.map(\.PositionTicks) == [12_500_000, 115_000_000, 207_500_000])
        #expect(bodies.allSatisfy { $0.ItemId == "song-1" && $0.PlaySessionId == "session-1" })
        let start = try #require(bodies.first)
        let progress = try #require(bodies.dropFirst().first)
        #expect(start.PlayMethod == "DirectPlay")
        #expect(progress.PlayMethod == "Transcode")
        #expect(start.CanSeek == true && progress.CanSeek == true)
        #expect(start.IsPaused == false && progress.IsPaused == true)
        #expect(requests.allSatisfy { $0.request.headerFields[.authorization] == connection().authorization })
    }

    @Test func reportingFailuresDoNotThrowOrPreventFollowingReports() async throws {
        let transport = JellyfinRecordingTransport { _, operationID in
            if operationID == "ReportPlaybackStart" { throw URLError(.notConnectedToInternet) }
            if operationID == "ReportPlaybackProgress" { return .init(status: .internalServerError, json: nil) }
            return .noContent
        }
        let reporter = JellyfinPlaybackReporter(connection: connection(), transport: transport)
        let track = PlayableTrack(id: "song-1", title: "Song", artist: "Artist")
        await reporter.started(
            track: track, playSessionId: "session", positionSeconds: 0, isPaused: false, method: .directPlay)
        await reporter.progress(
            track: track, playSessionId: "session", positionSeconds: 10, isPaused: false, method: .directPlay)
        await reporter.stopped(track: track, playSessionId: "session", positionSeconds: 11)
        let requests = try await transport.waitForRequests(3)
        #expect(
            requests.map(\.operationID) == ["ReportPlaybackStart", "ReportPlaybackProgress", "ReportPlaybackStopped"])
    }

    @Test func recentlyAddedAlbumsSendSortingAndParseTotal() async throws {
        let transport = JellyfinRecordingTransport { _, _ in
            .json(
                #"{"Items":[{"Id":"album-1","Name":"Open Roads","AlbumArtist":"Juno Reyes","ProductionYear":2026,"DateCreated":"2026-10-01T12:00:00Z","ImageTags":{"Primary":"cover-1"}}],"TotalRecordCount":248}"#
            )
        }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let result = try await library.albums(startIndex: 20, limit: 40)
        #expect(result.total == 248)
        let album = try #require(result.albums.first)
        #expect(album.title == "Open Roads")
        #expect(album.artist == "Juno Reyes")
        #expect(album.year == 2026)
        #expect(album.dateAdded != nil)
        #expect(album.artworkURL?.path == "/jellyfin/Items/album-1/Images/Primary")
        let requests = await transport.requests
        let request = try #require(requests.first)
        let parameters = try requestQuery(request.request)
        #expect(parameters["sortBy"] == "DateCreated")
        #expect(parameters["sortOrder"] == "Descending")
        #expect(parameters["userId"] == "user-1")
        #expect(parameters["includeItemTypes"] == "MusicAlbum")
        #expect(parameters["recursive"] == "true")
        #expect(parameters["startIndex"] == "20")
        #expect(parameters["limit"] == "40")
    }

    @Test func albumDetailsSortSongsAndAggregateLibraryMetadata() async throws {
        let transport = JellyfinRecordingTransport { request, operationID in
            if operationID == "GetItem" {
                return .json(
                    #"{"Id":"album-1","Name":"Open Roads","AlbumArtist":"Juno Reyes","AlbumArtists":[{"Id":"artist-1","Name":"Juno Reyes"}],"Genres":["Indie Folk"],"NormalizationGain":-4.5,"PremiereDate":"2026-03-06T00:00:00Z","Studios":[{"Name":"Northbound Records"}]}"#
                )
            }
            if request.path?.contains("parentId=") == true {
                return .json(
                    "{\"Items\":[\(jellyfinSongFixture),{\"Id\":\"song-1\",\"Name\":\"First\",\"AlbumArtist\":\"Juno Reyes\",\"ParentIndexNumber\":1,\"IndexNumber\":1,\"RunTimeTicks\":100000000,\"UserData\":{\"PlayCount\":2,\"IsFavorite\":false}}],\"TotalRecordCount\":2}"
                )
            }
            return .json(
                #"{"Items":[{"Id":"album-2","Name":"Other Roads","AlbumArtist":"Juno Reyes","ProductionYear":2025}],"TotalRecordCount":1}"#
            )
        }
        let detail = try await JellyfinLibrary(connection: connection(), transport: transport).album(id: "album-1")
        #expect(detail.tracks.map(\.id) == ["song-1", "song-2"])
        #expect(detail.songCount == 2)
        #expect(detail.totalDuration == 215.25)
        #expect(detail.playCount == 16)
        #expect(detail.genres == ["Indie Folk"])
        #expect(detail.quality?.badge == "Hi-Res Lossless")
        #expect(detail.releaseDate != nil)
        #expect(detail.label == "Northbound Records")
        let song = try #require(detail.tracks.last)
        #expect(song.track.albumGain == -4.5)
        #expect(song.isFavorite)
        #expect(song.featuring == ["Ada Mirren"])
        #expect(song.isExplicit == nil)
        #expect(detail.moreFromArtist.map(\.id) == ["album-2"])
        let requests = await transport.requests
        let more = try #require(requests.first { $0.request.path?.contains("albumArtistIds=") == true })
        let parameters = try requestQuery(more.request)
        #expect(parameters["albumArtistIds"] == "artist-1")
        #expect(parameters["excludeItemIds"] == "album-1")
        #expect(parameters["limit"] == "10")
    }

    /// Query items by name. The generated client repeats array parameters (`fields=a&fields=b`),
    /// so repeated names are joined with commas.
    private func query(_ url: URL) -> [String: String] {
        Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
                ($0.name, $0.value ?? "")
            }
        ) { "\($0),\($1)" }
    }

    private func requestQuery(_ request: HTTPRequest) throws -> [String: String] {
        let path = try #require(request.path)
        let url = try #require(URL(string: "https://music.example" + path))
        return query(url)
    }

    private func expectNoToken(in url: URL) {
        #expect(!url.absoluteString.contains("private-token"))
        #expect(!url.absoluteString.lowercased().contains("token="))
    }

    private func expectTranscode(_ source: StreamSource, bitrate: Int) throws {
        guard case .transcode(let url, let headers, let container) = source else {
            Issue.record("Expected an MP3 transcode")
            return
        }
        #expect(url.path.hasSuffix("/stream.mp3"))
        #expect(container == "mp3")
        #expect(query(url)["audioBitRate"] == String(bitrate))
        #expect(query(url)["audioCodec"] == "mp3")
        #expect(query(url)["enableAudioVbrEncoding"] == "false")
        #expect(query(url)["container"] == "mp3")
        #expect(query(url)["static"] == "false")
        #expect(query(url)["playSessionId"].flatMap(UUID.init(uuidString:)) != nil)
        #expect(headers["Authorization"] == connection().authorization)
        expectNoToken(in: url)
    }
}

private struct PlaybackReportBody: Decodable {
    let ItemId: String
    let PlaySessionId: String
    let PositionTicks: Int64
    let PlayMethod: String?
    let CanSeek: Bool?
    let IsPaused: Bool?
}

private actor JellyfinRecordingTransport: ClientTransport {
    struct RecordedRequest: Sendable {
        let request: HTTPRequest
        let body: Data
        let baseURL: URL
        let operationID: String
    }

    struct Reply: Sendable {
        let status: HTTPResponse.Status
        let json: String?

        static func json(_ json: String) -> Self { .init(status: .ok, json: json) }
        static var noContent: Self { .init(status: .noContent, json: nil) }
    }

    private(set) var requests: [RecordedRequest] = []
    private let reply: @Sendable (HTTPRequest, String) throws -> Reply

    init(reply: @escaping @Sendable (HTTPRequest, String) throws -> Reply) {
        self.reply = reply
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let data: Data
        if let body {
            data = try await Data(collecting: body, upTo: 1_000_000)
        } else {
            data = Data()
        }
        requests.append(RecordedRequest(request: request, body: data, baseURL: baseURL, operationID: operationID))
        let reply = try reply(request, operationID)
        var response = HTTPResponse(status: reply.status)
        if let json = reply.json {
            response.headerFields[.contentType] = "application/json"
            return (response, HTTPBody(Data(json.utf8)))
        }
        return (response, nil)
    }

    func waitForRequests(_ count: Int) async throws -> [RecordedRequest] {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while requests.count < count && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(requests.count == count)
        return requests
    }
}

private let jellyfinSongFixture = #"""
    {
      "Id": "song-2", "Name": "Northbound", "AlbumArtist": "Juno Reyes",
      "Artists": ["Juno Reyes", "Ada Mirren"], "Album": "Open Roads", "AlbumId": "album-1",
      "AlbumPrimaryImageTag": "album-tag", "ParentIndexNumber": 2, "IndexNumber": 3,
      "RunTimeTicks": 2052500000, "NormalizationGain": -3.25,
      "UserData": {"PlayCount": 14, "IsFavorite": true},
      "MediaSources": [{"Container": "flac", "Bitrate": 2304000,
        "MediaStreams": [{"Type": "Audio", "Codec": "flac", "BitDepth": 24, "SampleRate": 96000, "BitRate": 2304000}]}]
    }
    """#
