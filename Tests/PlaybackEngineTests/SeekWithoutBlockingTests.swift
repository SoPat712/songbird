import AVFAudio
import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.serialized, .patientLimit)
@MainActor
struct SeekWithoutBlockingTests {
    @Test func flushStopsBothDecksBeforeTheirNextSchedules() throws {
        let executor = RecordingAudioGraphNodeExecutor()
        let graph = try AudioGraph(rendering: .realtime, nodeExecutor: executor)
        defer {
            graph.stop()
            executor.runAll()
        }
        let feeder = feeder(for: graph)
        defer { feeder.cancel() }
        let buffer = try buffer(for: graph)
        for deck in 0..<2 { graph.schedule(buffer, on: deck, at: 44_100, feeder: feeder) }
        try graph.start()
        executor.runAll()
        let decks = executor.decks
        try #require(decks.count == 2)
        let previousCount = executor.events.count

        graph.flush()
        graph.setOutputVolume(0.4)
        for deck in 0..<2 { graph.schedule(buffer, on: deck, at: 0, feeder: feeder) }
        try graph.start()

        #expect(executor.events.count == previousCount)
        #expect(executor.pendingCount > 0)
        #expect(!graph.playing)
        #expect(graph.frame == 0)
        #expect(graph.engine.mainMixerNode.outputVolume == 0)
        executor.runAll()

        let hostTime = executor.lastStartHostTime
        #expect(
            Array(executor.events.dropFirst(previousCount)) == [
                .stop(decks[0]), .stop(decks[1]), .reset,
                .schedule(decks[0], 0, buffer.frameLength), .schedule(decks[1], 0, buffer.frameLength),
                .play(decks[0], hostTime), .play(decks[1], hostTime),
            ])
        #expect(graph.playing)
        #expect(executor.volumesAtStart == [1, 0.4])
    }

    @Test func seekWhilePlayingReturnsWithNodeStopsStillPending() async throws {
        let (player, graph, executor) = try player()
        defer {
            player.stop()
            executor.runAll()
        }
        try await waitForPlayback(player, graph: graph, executor: executor)
        // Decoding runs ahead asynchronously, so 4 s in can briefly be buffering; wait until it plays there.
        for _ in 0..<200 {
            executor.setRenderTime(frame: 4 * 44_100, hostTime: executor.lastStartHostTime + 1)
            player.play()
            executor.runAll()
            if player.status == .playing, graph.playing { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        executor.setRenderTime(frame: 4 * 44_100, hostTime: executor.lastStartHostTime + 1)
        player.play()
        try #require(player.status == .playing)
        try #require(graph.playing)
        #expect(player.position == 4)
        let previousEvents = executor.events
        let timelineID = player.timingAnchor.timelineID

        // The executor retains work without executing it, including the stop that would wait for rendering.
        player.seek(to: 2)

        #expect(executor.events == previousEvents)
        #expect(executor.pendingCount > 0)
        #expect(!graph.playing)
        #expect(graph.frame == 0)
        #expect(player.position == 2)
        #expect(player.timingAnchor.position == 2)
        #expect(player.timingAnchor.rate == 0)
        #expect(player.timingAnchor.timelineID != timelineID)
    }

    @Test(arguments: [1.0, 8.0])
    func seekNeverReadsThePreviousRenderBeforeTheFirstNewRender(target: TimeInterval) async throws {
        let (player, graph, executor) = try player()
        defer {
            player.stop()
            executor.runAll()
        }
        try await waitForPlayback(player, graph: graph, executor: executor)
        let oldHostTime = executor.lastStartHostTime + 1
        executor.setRenderTime(frame: 4 * 44_100, hostTime: oldHostTime)
        player.play()
        #expect(player.position == 4)

        player.seek(to: target)
        #expect(graph.frame == 0)
        #expect(graph.timing.frame == 0)
        #expect(player.position == target)
        #expect(player.timingAnchor.position == target)

        try await waitForPlayback(player, graph: graph, executor: executor)
        player.play()
        try #require(executor.lastStartHostTime > oldHostTime)
        #expect(graph.playing)
        #expect(graph.frame == 0)
        #expect(graph.timing.frame == 0)
        #expect(player.position == target)
        #expect(player.timingAnchor.position == target)
        #expect(player.timingAnchor.rate == 1)

        executor.setRenderTime(frame: 441, hostTime: executor.lastStartHostTime + 1)
        #expect(graph.frame == 441)
        #expect(graph.timing.frame == 441)
    }

    @Test func pendingStartsCannotUndoPauseOrTeardown() throws {
        let executor = RecordingAudioGraphNodeExecutor()
        let graph = try AudioGraph(rendering: .realtime, nodeExecutor: executor)
        try graph.start()
        graph.pause()
        executor.runAll()
        #expect(!graph.playing)
        #expect(executor.events == [.pause])

        try graph.start()
        graph.stop()
        executor.runAll()
        #expect(!graph.playing)
        #expect(graph.frame == 0)
        #expect(executor.events.last == .stopEngine)
        #expect(!executor.events.contains { if case .play = $0 { true } else { false } })
    }

    /// A running engine sends silence, which iOS takes as playing, so a pause stops it even with no song started.
    @Test func pauseWithNoStartStillPausesTheEngine() throws {
        let executor = RecordingAudioGraphNodeExecutor()
        let graph = try AudioGraph(rendering: .realtime, nodeExecutor: executor)
        graph.pause()
        executor.runAll()
        #expect(!graph.playing)
        #expect(executor.events == [.pauseEngine])
    }

    @Test func queuedPausePreservesTheFinalFrameWhenPlaybackResumes() throws {
        let executor = RecordingAudioGraphNodeExecutor()
        let graph = try AudioGraph(rendering: .realtime, nodeExecutor: executor)
        defer {
            graph.stop()
            executor.runAll()
        }
        try graph.start()
        executor.runAll()
        let hostTime = executor.lastStartHostTime
        executor.setRenderTime(frame: 44_100, hostTime: hostTime + 1)
        #expect(graph.frame == 44_100)

        graph.pause()
        #expect(!graph.playing)
        #expect(graph.frame == 44_100)
        #expect(graph.engine.mainMixerNode.outputVolume == 1)
        executor.setRenderTime(frame: 44_120, hostTime: hostTime + 2)
        executor.runAll()
        #expect(graph.frame == 44_120)
        #expect(graph.engine.mainMixerNode.outputVolume == 1)

        try graph.start()
        #expect(graph.frame == 44_120)
        executor.runAll()
        #expect(graph.frame == 44_120)
        executor.setRenderTime(frame: 44_121, hostTime: executor.lastStartHostTime + 1)
        #expect(graph.frame == 44_121)
    }

    @Test func pauseDuringAnInFlightStartKeepsTheCanceledTimelineMuted() throws {
        let executor = RecordingAudioGraphNodeExecutor()
        let graph = try AudioGraph(rendering: .realtime, nodeExecutor: executor)
        defer {
            graph.stop()
            executor.runAll()
        }
        executor.onNextStart {
            // runAll executes the recording executor synchronously on this test's main actor.
            MainActor.assumeIsolated {
                executor.setRenderTime(frame: 64, hostTime: executor.lastStartHostTime + 1)
                graph.pause()
                #expect(graph.engine.mainMixerNode.outputVolume == 0)
            }
        }
        try graph.start()
        executor.runAll()
        #expect(!graph.playing)
        #expect(graph.frame == 64)
        #expect(graph.engine.mainMixerNode.outputVolume == 0)
    }

    @Test func queuedPausePublishesItsExactFinalAnchor() async throws {
        let (player, graph, executor) = try player()
        defer {
            player.stop()
            executor.runAll()
        }
        try await waitForPlayback(player, graph: graph, executor: executor)
        let hostTime = executor.lastStartHostTime
        executor.setRenderTime(frame: 44_100, hostTime: hostTime + 1)
        player.play()
        player.pause()
        #expect(player.timingAnchor.position == 1)
        #expect(player.timingAnchor.rate == 0)

        executor.setRenderTime(frame: 44_120, hostTime: hostTime + 2)
        executor.runAll()
        let expected = Double(44_120) / 44_100
        for _ in 0..<200 {
            if player.timingAnchor.position == expected { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(player.position == expected)
        #expect(player.timingAnchor.position == expected)
        #expect(player.timingAnchor.rate == 0)
    }

    @Test func queuedStartFailurePausesWithoutFailingTheSong() async throws {
        let (player, graph, executor) = try player()
        defer {
            player.stop()
            executor.runAll()
        }
        let song = player.currentTrack
        var errors: [PlaybackErrorCategory] = []
        var finished = false
        player.onError = { _, error in errors.append(playbackErrorCategory(for: error)) }
        player.onFinished = { finished = true }
        executor.failStarts()
        for _ in 0..<200 {
            player.play()
            executor.runAll()
            if !errors.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!graph.playing)
        #expect(player.status == .paused)
        #expect(player.currentTrack == song)
        #expect(errors == [.audioSystem])
        #expect(!finished)
    }

    private func player() throws -> (AudioPlayer, AudioGraph, RecordingAudioGraphNodeExecutor) {
        let executor = RecordingAudioGraphNodeExecutor()
        let graph = try AudioGraph(rendering: .realtime, nodeExecutor: executor)
        let player = AudioPlayer(
            resolver: EngineTestResolver(),
            sources: engineTestSources(["song": .init(frames: 20 * 44_100, signal: .ramp)]),
            rendering: .realtime
        )
        player.makeGraph = { _ in graph }
        player.load(PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: 20), next: nil)
        return (player, graph, executor)
    }

    private func waitForPlayback(
        _ player: AudioPlayer, graph: AudioGraph, executor: RecordingAudioGraphNodeExecutor
    ) async throws {
        for _ in 0..<200 {
            player.play()
            executor.runAll()
            if player.status == .playing, graph.playing { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(player.status == .playing && graph.playing)
    }

    private func feeder(for graph: AudioGraph) -> EngineFeeder {
        EngineFeeder(
            stream: .file(url: URL(filePath: "/Seek ordering tests/song"), headers: [:], container: "pcm"),
            startTime: 0, format: graph.format, factory: engineTestSources([:]), offline: true
        )
    }

    private func buffer(for graph: AudioGraph) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: graph.format, frameCapacity: 64))
        buffer.frameLength = 64
        let channels = try #require(buffer.floatChannelData)
        for channel in 0..<2 { channels[channel].initialize(repeating: 0.25, count: 64) }
        return buffer
    }
}

private final class RecordingAudioGraphNodeExecutor: AudioGraphNodeExecuting, Sendable {
    enum Event: Equatable, Sendable {
        case schedule(ObjectIdentifier, AVAudioFramePosition, AVAudioFrameCount)
        case play(ObjectIdentifier, UInt64)
        case stop(ObjectIdentifier)
        case pause
        case pauseEngine
        case reset
        case stopEngine
    }

    private struct State: Sendable {
        var pending: [@Sendable () -> Void] = []
        var events: [Event] = []
        var decks: [ObjectIdentifier] = []
        var time: AudioGraphNodeTime?
        var lastStartHostTime: UInt64 = 0
        var failsToStart = false
        var output: AVAudioMixerNode?
        var volumesAtStart: [Float] = []
        var onStart: (@Sendable () -> Void)?
    }

    private enum Failure: Error { case start }
    private let state = Mutex(State())
    let sampleRate: Double? = 44_100

    var events: [Event] { state.withLock { $0.events } }
    var decks: [ObjectIdentifier] { state.withLock { $0.decks } }
    var pendingCount: Int { state.withLock { $0.pending.count } }
    var lastStartHostTime: UInt64 { state.withLock { $0.lastStartHostTime } }
    var volumesAtStart: [Float] { state.withLock { $0.volumesAtStart } }
    var startHostTime: UInt64 { state.withLock { $0.lastStartHostTime + 1_000 } }

    func enqueue(_ operation: @escaping @Sendable () -> Void) {
        state.withLock { $0.pending.append(operation) }
    }

    func runAll() {
        while true {
            let operation = state.withLock { $0.pending.isEmpty ? nil : $0.pending.removeFirst() }
            guard let operation else { return }
            operation()
        }
    }

    func schedule(
        _ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode, at frame: AVAudioFramePosition,
        sampleRate: Double, completion: @escaping @Sendable () -> Void
    ) {
        state.withLock { $0.events.append(.schedule(ObjectIdentifier(player), frame, buffer.frameLength)) }
    }

    func prepare(_ engine: AVAudioEngine) throws {
        try state.withLock {
            if $0.failsToStart { throw Failure.start }
            $0.output = engine.mainMixerNode
        }
    }

    func start(_ players: [AVAudioPlayerNode], at hostTime: UInt64) {
        let onStart = state.withLock {
            $0.lastStartHostTime = hostTime
            $0.decks = players.map(ObjectIdentifier.init)
            if let output = $0.output { $0.volumesAtStart.append(output.outputVolume) }
            for deck in $0.decks { $0.events.append(.play(deck, $0.lastStartHostTime)) }
            let onStart = $0.onStart
            $0.onStart = nil
            return onStart
        }
        onStart?()
    }

    func pause(_ players: [AVAudioPlayerNode], in engine: AVAudioEngine) -> AudioGraphNodeTime? {
        state.withLock {
            $0.events.append(.pause)
            return $0.time
        }
    }

    func pause(_ engine: AVAudioEngine) {
        state.withLock { $0.events.append(.pauseEngine) }
    }

    func stop(_ player: AVAudioPlayerNode) {
        state.withLock { $0.events.append(.stop(ObjectIdentifier(player))) }
    }

    func reset(_ equalizer: AVAudioUnitEQ) { state.withLock { $0.events.append(.reset) } }
    func stop(_ engine: AVAudioEngine) { state.withLock { $0.events.append(.stopEngine) } }
    func renderTime(of player: AVAudioPlayerNode) -> AudioGraphNodeTime? { state.withLock { $0.time } }

    func setRenderTime(frame: AVAudioFramePosition, hostTime: UInt64) {
        state.withLock { $0.time = AudioGraphNodeTime(frame: frame, hostTime: hostTime) }
    }

    func failStarts() { state.withLock { $0.failsToStart = true } }
    func onNextStart(_ action: @escaping @Sendable () -> Void) { state.withLock { $0.onStart = action } }
}
