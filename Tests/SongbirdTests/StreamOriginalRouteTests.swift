import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels
import Testing

struct StreamOriginalRouteTests {
    @Test(arguments: ["aac", "m4a", "mp3", "flac"], [NetworkKind.wifi, .cellular])
    func externalNativeFormatsPreferOriginalAboveTarget(container: String, network: NetworkKind) async throws {
        let connection = connection()
        let codec = container == "m4a" ? "AAC" : container.uppercased()
        let resolver = JellyfinStreamResolver(
            connection: connection,
            settings: StreamingQualitySettings(onWiFi: .low, preferOriginalOnCellular: true),
            networkKind: { network },
            audioCodec: { _ in codec }
        )
        let track = track(container: container, bitrate: 900_000)

        let source = try await resolver.source(for: track)

        expectOriginal(source, track: track, connection: connection)
    }

    @Test(arguments: [NetworkKind.wifi, .cellular])
    func externalM4AWithUnknownCodecAndBitratePrefersOriginal(network: NetworkKind) async throws {
        let connection = connection()
        let resolver = JellyfinStreamResolver(
            connection: connection,
            settings: StreamingQualitySettings(onWiFi: .normal, preferOriginalOnCellular: true),
            networkKind: { network }
        )
        let track = track(container: "M4A")

        let source = try await resolver.source(for: track)

        expectOriginal(source, track: track, connection: connection)
    }

    @Test(arguments: ["mp4", "m4a", nil] as [String?])
    func nativeCodecCompletesExternalFormatMetadata(container: String?) async throws {
        let connection = connection()
        let codec = container == "m4a" ? "ALAC" : "AAC"
        let resolver = JellyfinStreamResolver(
            connection: connection,
            settings: StreamingQualitySettings(onCellular: .high, preferOriginalOnCellular: true),
            networkKind: { .cellular },
            audioCodec: { _ in codec }
        )
        let track = track(container: container)

        let source = try await resolver.source(for: track)

        expectOriginal(source, track: track, connection: connection)
    }

    @Test(arguments: ["aac", "m4a", "mp3", "flac"], [StreamingQuality.normal, .low])
    func lowerCellularQualityTranscodesExternalFormatsAboveTarget(
        container: String, quality: StreamingQuality
    ) async throws {
        let codec = container == "m4a" ? "aac" : container
        let resolver = JellyfinStreamResolver(
            connection: connection(),
            settings: StreamingQualitySettings(onCellular: quality),
            networkKind: { .cellular },
            audioCodec: { _ in codec }
        )
        let track = track(container: container, bitrate: 900_000)
        let bitrate = try #require(quality.bitrate)

        let source = try await resolver.source(for: track)

        expectTranscode(source, track: track, bitrate: bitrate)
    }

    @Test(arguments: [StreamingQuality.normal, .low])
    func lowerCellularQualityTranscodesM4AWithUnknownMetadata(quality: StreamingQuality) async throws {
        let resolver = JellyfinStreamResolver(
            connection: connection(),
            settings: StreamingQualitySettings(onCellular: quality),
            networkKind: { .cellular }
        )
        let track = track(container: "m4a")
        let bitrate = try #require(quality.bitrate)

        let source = try await resolver.source(for: track)

        expectTranscode(source, track: track, bitrate: bitrate)
    }

    @Test(arguments: ["aac", "m4a", "mp3"], [StreamingQuality.normal, .low])
    func lowerCellularQualityKeepsEfficientOriginalWithinTarget(
        container: String, quality: StreamingQuality
    ) async throws {
        let connection = connection()
        let codec = container == "m4a" ? "aac" : container
        let resolver = JellyfinStreamResolver(
            connection: connection,
            settings: StreamingQualitySettings(onCellular: quality),
            networkKind: { .cellular },
            audioCodec: { _ in codec }
        )
        let track = track(container: container, bitrate: 96_000)

        let source = try await resolver.source(for: track)

        expectOriginal(source, track: track, connection: connection)
    }

    @Test func cellularHighKeepsALowBitrateM4AWithoutCodecMetadata() async throws {
        let connection = connection()
        let resolver = JellyfinStreamResolver(
            connection: connection, settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular })
        let track = track(id: "library-song", container: "m4a", bitrate: 256_000)

        let source = try await resolver.source(for: track)

        expectOriginal(source, track: track, connection: connection)
    }

    @Test(arguments: ["opus", "m4a", "matroska", nil] as [String?])
    func unsupportedExternalMetadataKeepsTranscodeRoute(container: String?) async throws {
        let codec = container == "m4a" || container == nil ? "opus" : "aac"
        let resolver = JellyfinStreamResolver(
            connection: connection(),
            settings: StreamingQualitySettings(onCellular: .high, preferOriginalOnCellular: true),
            networkKind: { .cellular },
            audioCodec: { _ in codec }
        )
        let track = track(container: container)

        let source = try await resolver.source(for: track)

        expectTranscode(source, track: track, bitrate: 320_000)
    }

    @Test(arguments: ["flac", "m4a"])
    func ordinaryTracksKeepCellularHighTranscodeRoute(container: String) async throws {
        let resolver = JellyfinStreamResolver(
            connection: connection(), settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular })
        let track = track(id: "library-song", container: container, bitrate: 900_000)

        let source = try await resolver.source(for: track)

        expectTranscode(source, track: track, bitrate: 320_000)
    }

    @Test func ordinaryEfficientTrackWithinTargetKeepsOriginal() async throws {
        let connection = connection()
        let resolver = JellyfinStreamResolver(
            connection: connection, settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular })
        let track = track(id: "library-song", container: "mp3", bitrate: 256_000)

        let source = try await resolver.source(for: track)

        expectOriginal(source, track: track, connection: connection)
    }

    @Test(arguments: ["mp3", "aac", "m4a"], [nil, 0, 256_000] as [Int?])
    func ordinaryPassThroughFilesUseTheStaticRoute(container: String, bitrate: Int?) async throws {
        let connection = connection()
        let resolver = JellyfinStreamResolver(
            connection: connection, settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular },
            audioCodec: { _ in "aac" }
        )
        let track = track(id: "library-song", container: container, bitrate: bitrate)

        let source = try await resolver.source(for: track)

        expectOriginal(source, track: track, connection: connection)
    }

    @Test func mp3AtTheFormatMaximumUsesTheStaticRouteEvenWithAnOverstatedBitrate() async throws {
        let connection = connection()
        let resolver = JellyfinStreamResolver(
            connection: connection, settings: StreamingQualitySettings(onCellular: .high), networkKind: { .cellular })
        let track = track(id: "library-song", container: "mp3", bitrate: 900_000)

        let source = try await resolver.source(for: track)

        expectOriginal(source, track: track, connection: connection)
    }

    @Test(arguments: ["mp3", "aac", "m4a"])
    func ordinaryFilesAboveTheCellularTargetStillTranscode(container: String) async throws {
        let resolver = JellyfinStreamResolver(
            connection: connection(), settings: StreamingQualitySettings(onCellular: .low),
            networkKind: { .cellular }, audioCodec: { _ in "aac" }
        )
        let track = track(id: "library-song", container: container, bitrate: 320_000)

        let source = try await resolver.source(for: track)

        expectTranscode(source, track: track, bitrate: 128_000)
    }

    @Test(arguments: ["mp3", "aac", "m4a"], [NetworkKind.wifi, .cellular])
    func unknownExternalBitrateKeepsTheSelectedTranscodeRouteWhenOriginalsAreDisabled(
        container: String, network: NetworkKind
    ) async throws {
        let resolver = JellyfinStreamResolver(
            connection: connection(),
            settings: StreamingQualitySettings(
                onWiFi: .high, onCellular: .high, preferOriginalOnWiFi: false, preferOriginalOnCellular: false),
            networkKind: { network }, audioCodec: { _ in "aac" }
        )
        let track = track(container: container)

        let source = try await resolver.source(for: track)

        expectTranscode(source, track: track, bitrate: 320_000)
    }

    private func connection() -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!,
            authorization: "test-authorization",
            deviceId: "test-device",
            userId: "listener",
            isAllstarr: true
        )
    }

    private func track(id: String = "ext-allstarr-song", container: String?, bitrate: Int? = nil) -> PlayableTrack {
        PlayableTrack(id: id, title: "Song", artist: "Artist", container: container, bitrate: bitrate)
    }

    private func expectOriginal(_ source: StreamSource, track: PlayableTrack, connection: JellyfinConnection) {
        guard case .file(let url, let headers, let container) = source else {
            Issue.record("Expected an original file")
            return
        }
        #expect(url.path(percentEncoded: false) == "/jellyfin/Audio/\(track.id)/stream")
        #expect(query(url)["static"] == "true")
        #expect(query(url)["mediaSourceId"] == track.id)
        #expect(query(url)["deviceId"] == connection.deviceId)
        #expect(query(url)["playSessionId"] == nil)
        #expect(query(url)["audioBitRate"] == nil)
        #expect(headers == connection.headers)
        #expect(container == track.container)
    }

    private func expectTranscode(_ source: StreamSource, track: PlayableTrack, bitrate: Int) {
        guard case .transcode(let url, let headers, let container) = source else {
            Issue.record("Expected an MP3 transcode")
            return
        }
        #expect(url.path(percentEncoded: false) == "/jellyfin/Audio/\(track.id)/stream.mp3")
        #expect(query(url)["static"] == "false")
        #expect(query(url)["mediaSourceId"] == track.id)
        #expect(query(url)["audioBitRate"] == String(bitrate))
        #expect(query(url)["audioCodec"] == "mp3")
        #expect(query(url)["playSessionId"].flatMap(UUID.init(uuidString:)) != nil)
        #expect(headers == connection().headers)
        #expect(container == "mp3")
    }

    private func query(_ url: URL) -> [String: String] {
        Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
                ($0.name, $0.value ?? "")
            }
        ) { first, _ in first }
    }
}
