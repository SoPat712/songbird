import AVFAudio
import Foundation
import Persistence
import ServerKit
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine
@testable import Player

actor PlayerTestResolver: StreamResolving {
    private(set) var requests: [String] = []

    func source(for track: PlayableTrack) async throws -> StreamSource {
        requests.append(track.id)
        return .file(url: URL(filePath: "/player-tests/\(track.id)"), headers: [:], container: "pcm")
    }
}

struct PlayerTestSourceSpec: Sendable {
    var seconds: TimeInterval = 20
    var failsToOpen = false
    /// Times out as if the server never answered, even with a connection.
    var timesOut = false
    /// Fails to open with this answer from the server.
    var openStatus: Int?
    /// A damaged stretch of the file, in seconds.
    var unreadable: Range<TimeInterval>?
    /// Where the audio stops, when the file holds less than its length says.
    var endsAt: TimeInterval?
}

/// The phone's network path as the test sources and controller see it.
final class PlayerTestConnection: Sendable {
    private let state: Mutex<Bool>

    init(isConnected: Bool) { state = Mutex(isConnected) }

    var isConnected: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

enum PlayerTestError: Error {
    case missingSource(String)
    case opening
    case allocation
    case timedOut
    case recommendations
}

final class PlayerTestStreamLog: Sendable {
    private let state = Mutex<[StreamSource]>([])

    var sources: [StreamSource] { state.withLock { $0 } }

    func append(_ source: StreamSource) {
        state.withLock { $0.append(source) }
    }
}

func playerTestSources(
    _ specifications: [String: PlayerTestSourceSpec], log: PlayerTestStreamLog? = nil,
    connection: PlayerTestConnection? = nil
) -> PCMSourceFactory {
    PCMSourceFactory { source, startAt in
        log?.append(source)
        let url: URL
        switch source {
        case .file(let location, _, _), .transcode(let location, _, _): url = location
        }
        let id =
            url.lastPathComponent.hasPrefix("stream")
            ? url.deletingLastPathComponent().lastPathComponent : url.lastPathComponent
        guard let specification = specifications[id] else { throw PlayerTestError.missingSource(id) }
        guard !specification.failsToOpen else { throw PlayerTestError.opening }
        guard connection?.isConnected != false else { throw URLError(.notConnectedToInternet) }
        guard !specification.timesOut else { throw URLError(.timedOut) }
        if let status = specification.openStatus { throw StreamCache.Failure.httpStatus(status) }
        let result = PlayerTestPCMSource(
            seconds: specification.seconds, unreadable: specification.unreadable, endsAt: specification.endsAt)
        try result.seek(to: AVAudioFramePosition((startAt * 44_100).rounded()))
        return result
    }
}

// NSLock guards the frame cursor throughout read and seek. The format and length are immutable.
final class PlayerTestPCMSource: PCMSource, @unchecked Sendable {
    let processingFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    let knownLengthInFrames: AVAudioFramePosition?
    private let frames: AVAudioFramePosition
    private let lock = NSLock()
    private let unreadable: Range<TimeInterval>?
    private var frame: AVAudioFramePosition = 0

    init(seconds: TimeInterval, unreadable: Range<TimeInterval>? = nil, endsAt: TimeInterval? = nil) {
        frames = AVAudioFramePosition(((endsAt ?? seconds) * 44_100).rounded())
        knownLengthInFrames = AVAudioFramePosition((seconds * 44_100).rounded())
        self.unreadable = unreadable
    }

    var position: AVAudioFramePosition {
        lock.lock()
        defer { lock.unlock() }
        return frame
    }

    func read(maxFrames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }
        var end = frames
        if let gap = unreadable, Double(frame) < gap.upperBound * 44_100 {
            guard Double(frame) < gap.lowerBound * 44_100 else {
                throw UnreadableAudio(start: Double(frame) / 44_100, end: gap.upperBound)
            }
            end = min(end, AVAudioFramePosition(gap.lowerBound * 44_100))
        }
        let count = min(AVAudioFramePosition(maxFrames), end - frame)
        guard count > 0 else { return nil }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: AVAudioFrameCount(count)),
            let channels = buffer.floatChannelData
        else { throw PlayerTestError.allocation }
        buffer.frameLength = AVAudioFrameCount(count)
        for channel in 0..<2 { channels[channel].initialize(repeating: 0.1, count: Int(count)) }
        frame += count
        return buffer
    }

    func seek(to target: AVAudioFramePosition) throws {
        lock.lock()
        defer { lock.unlock() }
        frame = min(max(0, target), frames)
    }
}

actor PlayerTestReporter: PlaybackReporting {
    struct Event: Sendable {
        enum Kind: String, Sendable { case started, progress, stopped }
        let kind: Kind
        let trackId: String
        let sessionId: String
        let position: TimeInterval
        let paused: Bool?
        let method: String?
    }

    private(set) var events: [Event] = []

    func started(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval,
        isPaused: Bool, method: JellyfinPlaybackMethod
    ) async {
        events.append(
            .init(
                kind: .started, trackId: track.id, sessionId: playSessionId, position: positionSeconds,
                paused: isPaused, method: methodName(method)
            ))
    }

    func progress(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval,
        isPaused: Bool, method: JellyfinPlaybackMethod
    ) async {
        events.append(
            .init(
                kind: .progress, trackId: track.id, sessionId: playSessionId, position: positionSeconds,
                paused: isPaused, method: methodName(method)
            ))
    }

    func stopped(track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval) async {
        events.append(
            .init(
                kind: .stopped, trackId: track.id, sessionId: playSessionId, position: positionSeconds,
                paused: nil, method: nil
            ))
    }

    private func methodName(_ method: JellyfinPlaybackMethod) -> String {
        switch method {
        case .directPlay: "directPlay"
        case .transcode: "transcode"
        }
    }
}

actor PlayerTestSimilarTracks {
    private(set) var requests: [String] = []
    private let result: [PlayableTrack]
    private var fails: Bool
    private var suspended: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(result: [PlayableTrack] = [], suspended: Bool = false, fails: Bool = false) {
        self.result = result
        self.suspended = suspended
        self.fails = fails
    }

    func tracks(to itemId: String, limit: Int) async throws -> [PlayableTrack] {
        requests.append(itemId)
        if suspended { await withCheckedContinuation { waiters.append($0) } }
        if fails { throw PlayerTestError.recommendations }
        return Array(result.prefix(limit))
    }

    func hold(failing: Bool = false) {
        suspended = true
        fails = failing
    }

    func release() {
        suspended = false
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

@MainActor
struct PlayerTestHarness {
    let controller: PlayerController
    let audio: AudioPlayer
    let resolver: PlayerTestResolver
    let reporter: PlayerTestReporter
    let similar: PlayerTestSimilarTracks

    init(
        specifications: [String: PlayerTestSourceSpec],
        database: AppDatabase,
        accountId: UUID = UUID(),
        similar: PlayerTestSimilarTracks = PlayerTestSimilarTracks(),
        autoplay: Bool = false,
        progressInterval: Duration = .seconds(10),
        connection: PlayerTestConnection? = nil,
        connectionRetryDelays: [Duration] = PlayerController.connectionRetryDelays,
        connectionRetryNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        connectionRetrySleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        let sourceResolver = PlayerTestResolver()
        resolver = sourceResolver
        let forwarding = PlayerStreamResolver(resolver: sourceResolver)
        var settings = PlaybackSettings()
        settings.crossfadeSeconds = 0
        settings.normalization = .off
        let audio = AudioPlayer(
            resolver: forwarding, settings: settings,
            sources: playerTestSources(specifications, connection: connection),
            rendering: .offline(sampleRate: 44_100)
        )
        self.audio = audio
        let reporter = PlayerTestReporter()
        self.reporter = reporter
        self.similar = similar
        controller = PlayerController(
            audio: audio, resolver: forwarding, reporter: reporter,
            similarTracks: { try await similar.tracks(to: $0, limit: $1) },
            database: database, accountId: accountId, progressInterval: progressInterval,
            isConnected: { connection?.isConnected ?? true }, connectionRetryDelays: connectionRetryDelays,
            connectionRetryNow: connectionRetryNow, connectionRetrySleep: connectionRetrySleep
        )
        if !autoplay { controller.setAutoplay(false) }
    }
}

/// Polls until `condition` holds. It counts polls (at least two seconds of running) rather than wall-clock time: the
/// CPU guard pauses the test process, and a two-second deadline could run out while it was stopped, failing a test
/// where nothing went wrong.
@MainActor
func playerEventually(_ condition: @MainActor () async -> Bool) async throws {
    for _ in 0..<400 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Playback state did not settle")
    throw PlayerTestError.timedOut
}
