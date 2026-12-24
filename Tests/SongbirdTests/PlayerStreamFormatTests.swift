import Foundation
import Persistence
import ServerKit
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerStreamFormatTests {
    @Test func exposesTheResolvedTranscodeInsteadOfTheOriginalFilesResolution() async throws {
        let song = PlayableTrack(
            id: "song", title: "Song", artist: "Artist", duration: 20, container: "flac", bitrate: 2_304_000)
        let direct = PlayableTrack(id: "direct", title: "Direct", artist: "Artist", duration: 20, container: "flac")
        let fixture = try PlayerRegressionFixture(tracks: [song, direct], sourceResolver: FormatTestResolver())
        defer { fixture.cleanUp() }
        fixture.controller.play([song, direct])
        try await fixture.audio.prepareForRendering()
        let original = AudioQuality(
            codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000, bitrate: song.bitrate)
        let format = try #require(fixture.controller.streamFormat)
        #expect(format.isTranscoded)
        #expect(format.codec == "mp3")
        #expect(format.bitrate == 320_000)
        let quality = format.quality(original: original)
        #expect(quality.codec == "mp3")
        #expect(quality.bitrate == 320_000)
        #expect(!quality.isLossless)
        #expect(quality.bitDepth == nil)
        #expect(quality.sampleRate == nil)
        fixture.controller.next()
        let directFormat = try #require(fixture.controller.streamFormat)
        #expect(!directFormat.isTranscoded)
        #expect(directFormat.quality(original: original) == original)
    }

    @Test func aCopysOwnSoundStandsBeforeWhatTheLibrarySays() {
        let song = PlayableTrack(id: "song", title: "Song", artist: "Artist", container: "m4a", bitrate: 256_000)
        let source = StreamSource.file(url: URL(filePath: "/kept/song.flac"), headers: [:], container: "flac")
        let sound = AudioQuality(codec: "flac", isLossless: true, bitDepth: 16, sampleRate: 44_100)
        let format = PlayerStreamFormat(source: source, track: song, sound: sound)
        #expect(format.quality(original: AudioQuality(codec: "aac", isLossless: false, bitrate: 256_000)) == sound)
        #expect(format.quality(original: nil) == sound)
    }

    @Test func downloadedLossyCopiesDoNotInheritTheOriginalLosslessResolution() throws {
        let song = PlayableTrack(id: "song", title: "Song", artist: "Artist", container: "flac", bitrate: 2_304_000)
        let source = StreamSource.file(url: URL(filePath: "/downloaded/song.mp3"), headers: [:], container: "mp3")
        let format = PlayerStreamFormat(source: source, track: song)
        let quality = format.quality(
            original: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000))
        #expect(quality.codec == "mp3")
        #expect(!quality.isLossless)
        #expect(quality.bitDepth == nil)
        #expect(quality.sampleRate == nil)
        #expect(quality.bitrate == nil)
    }

    @Test func switchingAccountsAppliesItsStreamingQualityToSubsequentResolutions() async throws {
        let database = try AppDatabase.makeInMemory()
        let firstId = UUID()
        let secondId = UUID()
        try database.setSetting(
            StreamingQualitySettings(onWiFi: .low), forKey: "streamingQuality.\(firstId.uuidString)")
        try database.setSetting(
            StreamingQualitySettings(onWiFi: .high), forKey: "streamingQuality.\(secondId.uuidString)")
        let resolver = PlayerStreamResolver(networkKind: { .wifi })
        resolver.enablePlaybackFailureTracking()
        resolver.configure(
            connection: JellyfinConnection(
                baseURL: try #require(URL(string: "https://music.example")), authorization: "test-authorization",
                deviceId: "test-device", userId: "test-user", isAllstarr: false
            ), settings: StreamingQualitySettings())
        let song = PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: 20, container: "flac")
        let log = PlayerTestStreamLog()
        let audio = AudioPlayer(
            resolver: resolver,
            sources: playerTestSources([song.id: .init(seconds: 20)], log: log).trackingPlayerFailures,
            rendering: .offline(sampleRate: 44_100)
        )
        defer { audio.stop() }
        let controller = PlayerController(
            audio: audio, resolver: resolver, reporter: PlayerTestReporter(), similarTracks: { _, _ in [] },
            database: database, accountId: firstId
        )
        controller.setAutoplay(false)
        controller.play([song])
        try await audio.prepareForRendering()
        #expect(controller.streamFormat?.bitrate == 128_000)
        controller.activateAccount(secondId)
        controller.play([song])
        try await audio.prepareForRendering()
        #expect(controller.streamFormat?.bitrate == 320_000)
        #expect(log.sources.allSatisfy { $0.playerSessionId == nil })
    }
}

private struct FormatTestResolver: StreamResolving {
    func source(for track: PlayableTrack) async throws -> StreamSource {
        if track.id == "song" {
            let url = try #require(URL(string: "https://music.example/song?audioCodec=mp3&audioBitRate=320000"))
            return .transcode(url: url, headers: [:], container: "mp3")
        }
        return .file(url: URL(filePath: "/player-tests/\(track.id)"), headers: [:], container: "flac")
    }
}
