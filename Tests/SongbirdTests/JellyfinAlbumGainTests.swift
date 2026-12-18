import AVFAudio
import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.serialized, .patientLimit)
@MainActor
struct JellyfinAlbumGainTests {
    private func connection(userId: String = "user") -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
            deviceId: "device", userId: userId, isAllstarr: false
        )
    }

    @Test(arguments: ["playlist", "favorites", "search", "recommendations"], [false, true])
    func albumNormalizationResolvesGainsForEveryPlaybackPath(source: String, changesMode: Bool) async throws {
        let transport = AlbumGainTestTransport()
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let tracks: [PlayableTrack]
        switch source {
        case "playlist": tracks = try await library.playlist(id: "playlist").entries.map(\.song.track)
        case "favorites": tracks = try await library.favoriteSongs(startIndex: 0, limit: 20).songs.map(\.track)
        case "search":
            tracks = try await library.search("Song").merged.compactMap {
                if case .song(let song) = $0 { song.track } else { nil }
            }
        default: tracks = try await library.similarTracks(to: "seed")
        }
        try #require(tracks.count == 2)
        #expect(tracks.allSatisfy { $0.albumGain == nil })
        var settings = PlaybackSettings()
        settings.crossfadeSeconds = 0
        settings.normalization = changesMode ? .track : .album
        let fixture = try PlayerRegressionFixture(
            tracks: tracks, settings: settings, sourceResolver: LibraryAlbumGainResolver(library: library)
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(tracks)
        try await fixture.audio.prepareForRendering()
        if changesMode {
            #expect(await transport.albumRequests.isEmpty)
            settings.normalization = .album
            fixture.controller.update(playback: settings)
            try await fixture.audio.prepareForRendering()
        }

        let expected: Float = 0.1 * pow(10, -12 / 20.0)
        let first = try fixture.audio.render(frames: 1_024)
        #expect(abs(try #require(first.floatChannelData)[0][512] - expected) < 1e-5)
        fixture.controller.next()
        try await fixture.audio.prepareForRendering()
        let second = try fixture.audio.render(frames: 1_024)
        #expect(abs(try #require(second.floatChannelData)[0][512] - expected) < 1e-5)
        #expect(fixture.audio.currentTrack?.id == "second")
        let requests = await transport.albumRequests
        #expect(requests.count == 1)
        #expect(requests.first?.path?.contains("userId=user") == true)
    }

    @Test(arguments: [false, true])
    func sharesConcurrentAlbumRequestsAndCachesMissingGains(missingGain: Bool) async throws {
        let expected: Float? = missingGain ? nil : -12
        let transport = AlbumGainTestTransport(gain: expected, suspended: true)
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let first = PlayableTrack(id: "first", title: "First", artist: "Artist", albumId: "album")
        let second = PlayableTrack(id: "second", title: "Second", artist: "Artist", albumId: "album")
        async let firstGain = library.albumGain(for: first)
        async let secondGain = library.albumGain(for: second)
        do {
            try await playerEventually { await transport.albumRequests.count == 1 }
        } catch {
            await transport.release()
            throw error
        }
        await transport.release()
        let gains = try await (firstGain, secondGain)

        #expect(gains.0 == expected)
        #expect(gains.1 == expected)
        #expect(try await library.albumGain(for: first) == expected)
        #expect(await transport.albumRequests.count == 1)
    }

    @Test func unavailableAlbumMetadataCanBeRetriedWithoutSkippingTheSong() async throws {
        let transport = AlbumGainTestTransport(failures: 1)
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let track = PlayableTrack(
            id: "first", title: "First", artist: "Artist", albumId: "album", duration: 20, trackGain: -6
        )
        var settings = PlaybackSettings()
        settings.crossfadeSeconds = 0
        settings.normalization = .album
        let fixture = try PlayerRegressionFixture(
            tracks: [track], settings: settings, sourceResolver: LibraryAlbumGainResolver(library: library)
        )
        defer { fixture.cleanUp() }
        fixture.controller.play([track])
        try await fixture.audio.prepareForRendering()
        let buffer = try fixture.audio.render(frames: 1_024)
        let expected: Float = 0.1 * pow(10, -6 / 20.0)
        #expect(abs(try #require(buffer.floatChannelData)[0][512] - expected) < 1e-5)
        #expect(fixture.controller.isPlaying)
        #expect(fixture.controller.playbackFailure == nil)
        #expect(try await library.albumGain(for: track) == -12)
        #expect(await transport.albumRequests.count == 2)
    }

    @Test func knownGainsAndSongsWithoutAlbumsNeedNoRequests() async throws {
        let transport = AlbumGainTestTransport()
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let known = PlayableTrack(id: "known", title: "Known", artist: "Artist", albumId: "album", albumGain: -8)
        let standalone = PlayableTrack(id: "standalone", title: "Standalone", artist: "Artist")
        #expect(try await library.albumGain(for: known) == -8)
        #expect(try await library.albumGain(for: standalone) == nil)
        #expect(await transport.albumRequests.isEmpty)
    }

    @Test func albumDetailsSeedTheGainCache() async throws {
        let transport = AlbumGainTestTransport()
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let detail = try await library.album(id: "album")
        var track = try #require(detail.tracks.first?.track)
        #expect(track.albumGain == -12)
        track.albumGain = nil
        #expect(try await library.albumGain(for: track) == -12)
        #expect(await transport.albumRequests.count == 1)
    }

    @Test func offlinePlaybackUsesCachedGainsWithoutStartingRequests() async throws {
        let transport = AlbumGainTestTransport()
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let track = PlayableTrack(id: "song", title: "Song", artist: "Artist", albumId: "album")
        #expect(try await library.albumGain(for: track, cachedOnly: true) == nil)
        #expect(await transport.albumRequests.isEmpty)
        #expect(try await library.albumGain(for: track) == -12)
        #expect(try await library.albumGain(for: track, cachedOnly: true) == -12)
        #expect(await transport.albumRequests.count == 1)
    }

    @Test func gainsAreIsolatedBetweenConnections() async throws {
        let firstTransport = AlbumGainTestTransport(gain: -12)
        let secondTransport = AlbumGainTestTransport(gain: -4)
        let first = JellyfinLibrary(connection: connection(), transport: firstTransport)
        let second = JellyfinLibrary(connection: connection(userId: "other-user"), transport: secondTransport)
        let track = PlayableTrack(id: "song", title: "Song", artist: "Artist", albumId: "album")
        #expect(try await first.albumGain(for: track) == -12)
        #expect(try await second.albumGain(for: track) == -4)
        #expect(await firstTransport.albumRequests.count == 1)
        #expect(await secondTransport.albumRequests.count == 1)
    }
}

private struct LibraryAlbumGainResolver: StreamResolving, AlbumGainResolving {
    let library: JellyfinLibrary

    func source(for track: PlayableTrack) async throws -> StreamSource {
        .file(url: URL(filePath: "/Album gain tests/\(track.id)"), headers: [:], container: "pcm")
    }

    func albumGain(for track: PlayableTrack) async throws -> Float? {
        try await library.albumGain(for: track)
    }
}

private actor AlbumGainTestTransport: ClientTransport {
    private(set) var albumRequests: [HTTPRequest] = []
    private let gain: Float?
    private var failures: Int
    private var suspended: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(gain: Float? = -12, failures: Int = 0, suspended: Bool = false) {
        self.gain = gain
        self.failures = failures
        self.suspended = suspended
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let json: String
        if operationID == "GetItem", request.path?.contains("/album") == true {
            albumRequests.append(request)
            if suspended { await withCheckedContinuation { waiters.append($0) } }
            if failures > 0 {
                failures -= 1
                throw URLError(.networkConnectionLost)
            }
            let metadata = gain.map { ",\"NormalizationGain\":\($0)" } ?? ""
            json = "{\"Id\":\"album\",\"Name\":\"Album\"\(metadata)}"
        } else if operationID == "GetItem" {
            json = #"{"Id":"playlist","Name":"Playlist"}"#
        } else {
            json =
                #"{"Items":[{"Id":"first","Name":"Song One","Type":"Audio","AlbumId":"album","PlaylistItemId":"entry-1","RunTimeTicks":200000000,"NormalizationGain":-6},{"Id":"second","Name":"Song Two","Type":"Audio","AlbumId":"album","PlaylistItemId":"entry-2","RunTimeTicks":200000000,"NormalizationGain":-2}],"TotalRecordCount":2}"#
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }

    func release() {
        suspended = false
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}
