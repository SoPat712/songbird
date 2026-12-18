import AVFAudio
import Foundation
import ServerKit
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerStreamRouteTests {
    @Test(arguments: [false, true])
    func aPreAudioResetUsesTheNewAddressAndKeepsTheFirstRoute(original: Bool) async throws {
        let firstRequest = StreamRouteGate()
        let releaseReset = StreamRouteGate()
        defer { Task { await releaseReset.open() } }
        let requests = Mutex<[URLRequest]>([])
        let audio = try fixture()
        let reply: @Sendable (URLRequest) async throws -> (HTTPURLResponse, Data) = { request in
            requests.withLock { $0.append(request) }
            if request.value(forHTTPHeaderField: "X-Songbird-Attempt") == "1" {
                await firstRequest.open()
                await releaseReset.wait()
                // CFNetwork may retry -1005 on its own, so force the reader's reset policy.
                throw NSError(domain: "StreamRouteReset", code: 1)
            }
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "audio/mpeg", "Content-Length": String(audio.count)]
                ))
            return (response, audio)
        }
        let server = ServerTestSession(reply: reply)
        let changedServer = ServerTestSession(reply: reply)
        defer { withExtendedLifetime((server, changedServer)) {} }
        let network = Mutex(NetworkKind.wifi)
        let resolver = PlayerStreamResolver(networkKind: { network.withLock { $0 } })
        resolver.enablePlaybackFailureTracking()
        let settings = StreamingQualitySettings(
            onWiFi: .low, onCellular: .high,
            preferOriginalOnWiFi: original, preferOriginalOnCellular: !original
        )
        let initial = connection(at: server.address.appending(path: "Wi Fi"))
        resolver.configure(connection: initial, settings: settings)
        let song = track("ext-current")
        let following = track("ext-next")
        resolver.prepare(song, next: following)
        let session = try #require(resolver.current)
        let source = try await resolver.source(for: song)
        let pinnedSource = session.source
        let directory = FileManager.default.temporaryDirectory.appending(path: "stream route \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = server.session.configuration
        let factory = resolver.sourceFactory(
            using: PCMSourceFactory { source, startTime in
                switch source {
                case .transcode(let url, let headers, let container):
                    return try ProgressiveDecoder(
                        url: url, headers: headers, container: container, startTime: startTime,
                        configuration: configuration, timeout: 2,
                        reconnectPolicy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04])
                    )
                case .file(let url, let headers, let container):
                    let cache = try StreamCache(
                        url: url, headers: headers, directory: directory, configuration: configuration,
                        reconnectPolicy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04]), openingTimeout: 2
                    )
                    do {
                        let decoder = try SeekableFileSource(cache: cache, container: container)
                        return StreamRouteFileSource(source: decoder, cache: cache)
                    } catch {
                        cache.cancel()
                        throw error
                    }
                }
            })
        let decoding = Task.detached {
            let decoder = try factory.open(source, 0)
            var frames = 0
            while let buffer = try decoder.read(maxFrames: 8192) { frames += Int(buffer.frameLength) }
            return frames
        }
        await firstRequest.wait()

        network.withLock { $0 = .cellular }
        let updated = connection(at: changedServer.address.appending(path: "Cellular Address"))
        resolver.configure(connection: updated, settings: settings)
        #expect(resolver.current === session)
        #expect(resolver.current?.source == pinnedSource)
        #expect(requests.withLock { $0.count } == 1)
        resolver.prepareSeek(next: following)
        let resumed = try await resolver.source(for: song)
        #expect(resumed == source)
        await releaseReset.open()

        let frames = try await decoding.value
        #expect(frames == 265_377)
        let recorded = requests.withLock { $0 }
        #expect(recorded.count == 2)
        let first = try #require(recorded.first)
        let retry = try #require(recorded.last)
        let firstURL = try #require(first.url)
        let retryURL = try #require(retry.url)
        let route = original ? "stream" : "stream.mp3"
        #expect(firstURL.path(percentEncoded: false) == "/Wi Fi/Audio/\(song.id)/\(route)")
        #expect(retryURL.path(percentEncoded: false) == "/Cellular Address/Audio/\(song.id)/\(route)")
        #expect(firstURL.host() == server.address.host())
        #expect(retryURL.host() == changedServer.address.host())
        #expect(firstURL.query() == retryURL.query())
        #expect(first.value(forHTTPHeaderField: "Authorization") == retry.value(forHTTPHeaderField: "Authorization"))
        #expect(first.value(forHTTPHeaderField: "Range") == (original ? "bytes=0-" : nil))
        #expect(retry.value(forHTTPHeaderField: "Range") == first.value(forHTTPHeaderField: "Range"))
        #expect(recorded.map { $0.value(forHTTPHeaderField: "X-Songbird-Attempt") } == ["1", "2"])

        resolver.advance(to: following)
        let nextSource = try await resolver.source(for: following)
        if original {
            guard case .transcode(let url, _, let container) = nextSource else {
                Issue.record("The next song should use cellular quality")
                return
            }
            #expect(container == "mp3")
            #expect(query(url)["audioBitRate"] == "320000")
        } else {
            guard case .file = nextSource else {
                Issue.record("The next song should use the enabled cellular original preference")
                return
            }
        }
    }

    @Test func aTranscodeKeepsItsBitrateContainerAndSessionAcrossNetworkAndSettingsChanges() async throws {
        let network = Mutex(NetworkKind.wifi)
        let resolver = PlayerStreamResolver(networkKind: { network.withLock { $0 } })
        let initial = StreamingQualitySettings(onWiFi: .normal, preferOriginalOnWiFi: false)
        resolver.configure(
            connection: connection(at: URL(string: "https://music.example/jellyfin")!), settings: initial)
        let song = track("ext-current")
        let next = track("ext-next")
        resolver.prepare(song, next: next)
        let source = try await resolver.source(for: song)
        guard case .transcode(let url, _, let container) = source else {
            Issue.record("Expected the initial quality's transcode")
            return
        }
        #expect(container == "mp3")
        #expect(query(url)["audioBitRate"] == "192000")
        let session = try #require(query(url)["playSessionId"])
        network.withLock { $0 = .cellular }
        resolver.update(settings: StreamingQualitySettings(onCellular: .low, preferOriginalOnCellular: false))
        resolver.prepareSeek(next: next)
        let resumed = try await resolver.source(for: song)
        #expect(resumed == source)
        resolver.advance(to: next)
        let nextSource = try await resolver.source(for: next)
        guard case .transcode(let nextURL, _, let nextContainer) = nextSource else {
            Issue.record("Expected cellular's selected quality for the next song")
            return
        }
        #expect(nextContainer == container)
        #expect(query(nextURL)["audioBitRate"] == "128000")
        #expect(query(nextURL)["playSessionId"] != session)
    }

    private func connection(at url: URL) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: url, authorization: "test-authorization", deviceId: "device", userId: "listener", isAllstarr: true
        )
    }

    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: "Song", artist: "Artist", container: "mp3", bitrate: 900_000)
    }

    private func fixture() throws -> Data {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "PlaybackEngineTests/Fixtures/tone-320.mp3")
        return try Data(contentsOf: url)
    }

    private func query(_ url: URL) -> [String: String] {
        Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
                ($0.name, $0.value ?? "")
            }, uniquingKeysWith: { first, _ in first })
    }
}

private final class StreamRouteFileSource: PCMSource {
    let source: any PCMSource
    let cache: StreamCache

    init(source: any PCMSource, cache: StreamCache) {
        self.source = source
        self.cache = cache
    }

    deinit { cache.cancel() }

    var processingFormat: AVAudioFormat { source.processingFormat }
    var knownLengthInFrames: AVAudioFramePosition? { source.knownLengthInFrames }
    var position: AVAudioFramePosition { source.position }
    func read(maxFrames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? { try source.read(maxFrames: maxFrames) }
    func seek(to frame: AVAudioFramePosition) throws { try source.seek(to: frame) }
}

private actor StreamRouteGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}
