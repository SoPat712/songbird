import AVFAudio
import AudioToolbox
import Darwin
import Foundation
import Synchronization

/// The audio device, or a deterministic manual renderer with no audio device attached.
public enum Rendering: Sendable {
    /// Renders to the current audio route at its hardware sample rate.
    case realtime
    /// Renders only when `AudioPlayer.render(frames:)` is called. The peak limiter is left out unless asked for: it
    /// changes nothing up to full scale but delays everything, and rendered audio is compared sample by sample.
    case offline(sampleRate: Double, limitsPeaks: Bool = false)

    var isOffline: Bool {
        if case .offline = self { return true }
        return false
    }

    var limitsPeaks: Bool {
        if case .offline(_, let limitsPeaks) = self { return limitsPeaks }
        return true
    }
}

struct AudioGraphNodeTime: Sendable {
    let frame: AVAudioFramePosition
    let hostTime: UInt64
}

// Realtime operations must be enqueued in FIFO order off the main thread. Tests can hold them pending.
protocol AudioGraphNodeExecuting: Sendable {
    var sampleRate: Double? { get }
    var startHostTime: UInt64 { get }
    func enqueue(_ operation: @escaping @Sendable () -> Void)
    func schedule(
        _ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode, at frame: AVAudioFramePosition,
        sampleRate: Double, completion: @escaping @Sendable () -> Void
    )
    func prepare(_ engine: AVAudioEngine) throws
    func start(_ players: [AVAudioPlayerNode], at hostTime: UInt64)
    func pause(_ players: [AVAudioPlayerNode], in engine: AVAudioEngine) -> AudioGraphNodeTime?
    func pause(_ engine: AVAudioEngine)
    func stop(_ player: AVAudioPlayerNode)
    func reset(_ equalizer: AVAudioUnitEQ)
    func stop(_ engine: AVAudioEngine)
    func renderTime(of player: AVAudioPlayerNode) -> AudioGraphNodeTime?
}

extension AudioGraphNodeExecuting {
    var sampleRate: Double? { nil }
    var startHostTime: UInt64 { mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.005) }

    func schedule(
        _ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode, at frame: AVAudioFramePosition,
        sampleRate: Double, completion: @escaping @Sendable () -> Void
    ) {
        player.scheduleBuffer(
            buffer, at: AVAudioTime(sampleTime: max(0, frame), atRate: sampleRate),
            options: [], completionCallbackType: .dataConsumed
        ) { _ in completion() }
    }

    func prepare(_ engine: AVAudioEngine) throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    func start(_ players: [AVAudioPlayerNode], at hostTime: UInt64) {
        let time = AVAudioTime(hostTime: hostTime)
        for player in players { player.play(at: time) }
    }

    func pause(_ players: [AVAudioPlayerNode], in engine: AVAudioEngine) -> AudioGraphNodeTime? {
        // Halt rendering before pausing either deck so their sample clocks stay aligned.
        if engine.isRunning { engine.pause() }
        let time = renderTime(of: players[0])
        for player in players { player.pause() }
        return time
    }

    func pause(_ engine: AVAudioEngine) {
        if engine.isRunning { engine.pause() }
    }

    func stop(_ player: AVAudioPlayerNode) { player.stop() }
    func reset(_ equalizer: AVAudioUnitEQ) { equalizer.reset() }
    func stop(_ engine: AVAudioEngine) { engine.stop() }

    func renderTime(of player: AVAudioPlayerNode) -> AudioGraphNodeTime? {
        guard let nodeTime = player.lastRenderTime, nodeTime.isHostTimeValid,
            let time = player.playerTime(forNodeTime: nodeTime), time.isSampleTimeValid
        else { return nil }
        return AudioGraphNodeTime(frame: time.sampleTime, hostTime: nodeTime.hostTime)
    }
}

private struct RealtimeAudioGraphNodeExecutor: AudioGraphNodeExecuting {
    private let queue = DispatchQueue(label: "Playback node operations", qos: .userInitiated)

    func enqueue(_ operation: @escaping @Sendable () -> Void) { queue.async(execute: operation) }
}

// The Playback node operations queue owns the immutable PCM slice after submission;
// neither the main actor nor the decoder mutates its samples.
private struct AudioGraphScheduledBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

private final class AudioGraphTransport: Sendable {
    struct State: Sendable {
        var generation: UInt64 = 0
        var frame: AVAudioFramePosition = 0
        var startRequested = false
        var startHostTime: UInt64?
        var startingHostTime: UInt64?
        var failure: (any Error)?
        var outputVolume: Float = 1
        var outputEnabled = false
        /// A requeue in progress, for the phone's log: when the decks were told to stop and when they had.
        var requeue: (asked: UInt64, stopped: UInt64)?
    }

    // Guards transport and the output gate only; never held during stop, reset, schedule or engine lifecycle calls.
    private let state = Mutex(State())
    private let output: AVAudioMixerNode

    init(output: AVAudioMixerNode) { self.output = output }

    var snapshot: State { state.withLock { $0 } }

    func requestStart() throws -> UInt64? {
        try state.withLock {
            if let failure = $0.failure { throw failure }
            guard !$0.startRequested else { return nil }
            $0.startRequested = true
            return $0.generation
        }
    }

    func suspend(resetFrame: Bool) -> (generation: UInt64, startHostTime: UInt64?) {
        state.withLock {
            let wasPlaying = $0.startHostTime != nil
            let startHostTime = $0.startHostTime ?? $0.startingHostTime
            $0.generation &+= 1
            $0.startRequested = false
            $0.startHostTime = nil
            $0.startingHostTime = nil
            $0.failure = nil
            if resetFrame { $0.frame = 0 }
            if resetFrame || !wasPlaying {
                $0.outputEnabled = false
                // Silence the old timeline while the queue waits for its scheduled buffers to be released.
                output.outputVolume = 0
            }
            return ($0.generation, startHostTime)
        }
    }

    func didPause(_ time: AudioGraphNodeTime?, after startHostTime: UInt64?, generation: UInt64) -> Bool {
        state.withLock {
            guard $0.generation == generation else { return false }
            guard let startHostTime, let time, time.hostTime >= startHostTime else { return false }
            let previousFrame = $0.frame
            $0.frame = max($0.frame, time.frame)
            return $0.frame != previousFrame
        }
    }

    func isStarting(_ generation: UInt64) -> Bool {
        state.withLock { $0.generation == generation && $0.startRequested }
    }

    func didStart(at hostTime: UInt64, generation: UInt64) -> Bool {
        state.withLock {
            guard $0.generation == generation, $0.startRequested else { return false }
            $0.startHostTime = hostTime
            $0.startingHostTime = nil
            return true
        }
    }

    func prepareToPlay(at hostTime: UInt64, generation: UInt64) -> Bool {
        state.withLock {
            guard $0.generation == generation, $0.startRequested else { return false }
            // Open the gate before either deck plays, so the first buffer cannot be muted.
            $0.startingHostTime = hostTime
            $0.outputEnabled = true
            output.outputVolume = AudioGraphDebugOutput.audible($0.outputVolume)
            return true
        }
    }

    func didFail(_ error: any Error, generation: UInt64) -> Bool {
        state.withLock {
            guard $0.generation == generation, $0.startRequested else { return false }
            $0.startRequested = false
            $0.failure = error
            $0.outputEnabled = false
            output.outputVolume = 0
            return true
        }
    }

    func beginRequeue(asked: UInt64, stopped: UInt64) {
        state.withLock { $0.requeue = (asked, stopped) }
    }

    func endRequeue() -> (asked: UInt64, stopped: UInt64)? {
        state.withLock {
            defer { $0.requeue = nil }
            return $0.requeue
        }
    }

    func record(_ time: AudioGraphNodeTime, generation: UInt64) -> AVAudioFramePosition {
        state.withLock {
            if $0.generation == generation { $0.frame = max($0.frame, time.frame) }
            return $0.frame
        }
    }

    func setOutputVolume(_ volume: Float) {
        state.withLock {
            $0.outputVolume = volume
            output.outputVolume = $0.outputEnabled ? AudioGraphDebugOutput.audible(volume) : 0
        }
    }
}

@MainActor
final class AudioGraph {
    let engine = AVAudioEngine()
    let format: AVAudioFormat
    private let rendering: Rendering
    private let players = [AVAudioPlayerNode(), AVAudioPlayerNode()]
    /// Karaoke's cancellation players and gains per deck; empty unless karaoke was configured when the graph was built,
    /// so playback without karaoke renders exactly the nodes it always did.
    private let stemPlayers: [[AVAudioPlayerNode]]
    private let stemGains: [[AVAudioUnitEffect]]
    private let originalGains: [AVAudioUnitEffect]
    /// The karaoke gains' own objects, read once here: `auAudioUnit` takes AVAudioEngine's lock, and while the node
    /// queue held it after a seek, reading it on the main thread to reset the gains froze the screen for 200 ms.
    private let originalGainUnits: [KaraokeGain]
    private let stemGainUnits: [[KaraokeGain]]
    private let karaokeEnvelopes: [AVAudioPlayerNode]
    private let mixers = [AVAudioMixerNode(), AVAudioMixerNode()]
    /// Each deck's mixer volume as last set, so an unchanged volume costs nothing.
    private var appliedVolumes: [Float?] = [nil, nil]
    private let sum = AVAudioMixerNode()
    private let equalizer = AVAudioUnitEQ(numberOfBands: 10)
    private let limiter: AVAudioUnitEffect?
    /// How long audio stays in the limiter, in seconds: what's heard is this much behind the decks.
    let limiterDelay: TimeInterval
    private let nodeExecutor: (any AudioGraphNodeExecuting)?
    private let transport: AudioGraphTransport?
    private var offlineFrame: AVAudioFramePosition = 0
    private var offlinePlaying = false
    private var karaokeEnabled = false
    private(set) var isMeteringLevels = false
    var onTransportChange: (() -> Void)?

    init(rendering: Rendering, nodeExecutor: (any AudioGraphNodeExecuting)? = nil, includesStems: Bool = false) throws {
        // One player per source a model can separate; a four-source model leaves the last two silent.
        let sources = KaraokeSettings.sourceCount
        stemPlayers = includesStems ? (0..<2).map { _ in (0..<sources).map { _ in AVAudioPlayerNode() } } : []
        let stemGains =
            includesStems ? (0..<2).map { _ in (0..<sources).map { _ in KaraokeGainAudioUnit.makeNode() } } : []
        let originalGains = includesStems ? (0..<2).map { _ in KaraokeGainAudioUnit.makeNode(original: true) } : []
        self.stemGains = stemGains
        self.originalGains = originalGains
        stemGainUnits = stemGains.map { $0.compactMap { ($0.auAudioUnit as? KaraokeGainAudioUnit)?.gain } }
        originalGainUnits = originalGains.compactMap { ($0.auAudioUnit as? KaraokeGainAudioUnit)?.gain }
        karaokeEnvelopes = includesStems ? (0..<2).map { _ in AVAudioPlayerNode() } : []
        self.rendering = rendering
        let limiter = rendering.limitsPeaks ? Self.makeLimiter() : nil
        self.limiter = limiter
        limiterDelay = limiter?.auAudioUnit.latency ?? 0
        let executor: (any AudioGraphNodeExecuting)? =
            rendering.isOffline ? nil : (nodeExecutor ?? RealtimeAudioGraphNodeExecutor())
        self.nodeExecutor = executor
        let rate: Double
        switch rendering {
        case .realtime: rate = executor?.sampleRate ?? engine.outputNode.outputFormat(forBus: 0).sampleRate
        case .offline(let sampleRate, _): rate = sampleRate
        }
        guard rate.isFinite, rate > 0,
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)
        else { throw AudioEngineFailure.invalidFormat }
        self.format = format
        if rendering.isOffline {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        }
        for index in 0..<2 {
            engine.attach(players[index])
            engine.attach(mixers[index])
            if includesStems {
                engine.attach(originalGains[index])
                engine.attach(karaokeEnvelopes[index])
            }
            for stem in stemPlayers.indices.contains(index) ? stemPlayers[index].indices : 0..<0 {
                engine.attach(stemPlayers[index][stem])
                engine.attach(stemGains[index][stem])
            }
        }
        engine.attach(sum)
        engine.attach(equalizer)
        for index in 0..<2 {
            if includesStems {
                engine.connect(players[index], to: originalGains[index], fromBus: 0, toBus: 0, format: format)
                engine.connect(karaokeEnvelopes[index], to: originalGains[index], fromBus: 0, toBus: 1, format: format)
                engine.connect(originalGains[index], to: mixers[index], fromBus: 0, toBus: 0, format: format)
            } else {
                engine.connect(players[index], to: mixers[index], fromBus: 0, toBus: 0, format: format)
            }
            for stem in stemPlayers.indices.contains(index) ? stemPlayers[index].indices : 0..<0 {
                engine.connect(stemPlayers[index][stem], to: stemGains[index][stem], format: format)
                engine.connect(
                    stemGains[index][stem], to: mixers[index], fromBus: 0, toBus: AVAudioNodeBus(stem + 1),
                    format: format)
            }
            engine.connect(mixers[index], to: sum, fromBus: 0, toBus: AVAudioNodeBus(index), format: format)
        }
        // The EQ has one input bus; the sum mixer combines both decks before it.
        engine.connect(sum, to: equalizer, format: format)
        if let limiter {
            engine.attach(limiter)
            engine.connect(equalizer, to: limiter, format: format)
            engine.connect(limiter, to: engine.mainMixerNode, format: format)
        } else {
            engine.connect(equalizer, to: engine.mainMixerNode, format: format)
        }
        transport = rendering.isOffline ? nil : AudioGraphTransport(output: engine.mainMixerNode)
        for (index, band) in equalizer.bands.enumerated() {
            band.filterType = index == 0 ? .lowShelf : (index == 9 ? .highShelf : .parametric)
            band.frequency = EqualizerSettings.frequencies[index]
            band.bandwidth = 1
        }
        apply(equalizer: .flat)
    }

    /// Keeps the sum of everything before it at full scale: equalizer presets, songs raised to an even loudness,
    /// crossfades, and MP3s that are over it by themselves. What's over would be cut off by the output and crackle.
    /// Audio that never gets there passes through unchanged.
    private static func makeLimiter() -> AVAudioUnitEffect {
        let limiter = AVAudioUnitEffect(
            audioComponentDescription: AudioComponentDescription(
                componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
                componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        // The unit's own 2 and 5 ms follow each swing of a bass note: a 50 Hz tone 2 dB over got distortion at −30 dB,
        // with these times it's at −60 dB. The attack is also the delay.
        for (parameter, seconds) in [(kLimiterParam_AttackTime, 0.005), (kLimiterParam_DecayTime, 0.04)] {
            AudioUnitSetParameter(
                limiter.audioUnit, parameter, kAudioUnitScope_Global, 0, AudioUnitParameterValue(seconds), 0)
        }
        return limiter
    }

    var playing: Bool { rendering.isOffline ? offlinePlaying : transport?.snapshot.startHostTime != nil }
    var startFailure: (any Error)? { transport?.snapshot.failure }

    var frame: AVAudioFramePosition {
        if rendering.isOffline { return offlineFrame }
        // dataConsumed can arrive before audio plays; transport follows the render timeline instead.
        return timing.frame
    }

    var timing: (frame: AVAudioFramePosition, hostTime: TimeInterval) {
        guard !rendering.isOffline else { return (offlineFrame, PlaybackTimingAnchor.currentHostTime) }
        guard let transport, let nodeExecutor else { return (0, PlaybackTimingAnchor.currentHostTime) }
        let state = transport.snapshot
        guard let startHostTime = state.startHostTime else {
            return (state.frame, PlaybackTimingAnchor.currentHostTime)
        }
        // AVAudioPlayerNode synchronizes timing getters with scheduling. A pause or flush invalidates
        // this clock on the main actor before enqueueing lifecycle mutations, so reads cannot wait on a stop.
        guard let time = nodeExecutor.renderTime(of: players[0]), time.hostTime >= startHostTime
        else {
            return (state.frame, AVAudioTime.seconds(forHostTime: startHostTime))
        }
        return (transport.record(time, generation: state.generation), AVAudioTime.seconds(forHostTime: time.hostTime))
    }

    func schedule(_ buffer: AVAudioPCMBuffer, on deck: Int, at frame: AVAudioFramePosition, feeder: EngineFeeder) {
        let count = AVAudioFramePosition(buffer.frameLength)
        let generation = feeder.didSchedule(frames: count)
        if let nodeExecutor {
            let scheduled = AudioGraphScheduledBuffer(buffer: buffer)
            let player = players[deck]
            let rate = format.sampleRate
            nodeExecutor.enqueue {
                nodeExecutor.schedule(scheduled.buffer, on: player, at: frame, sampleRate: rate) {
                    feeder.didConsume(frames: count, generation: generation)
                }
            }
            return
        }
        players[deck].scheduleBuffer(
            buffer, at: AVAudioTime(sampleTime: max(0, frame), atRate: format.sampleRate),
            options: [], completionCallbackType: .dataConsumed
        ) { _ in
            feeder.didConsume(frames: count, generation: generation)
        }
    }

    func start() throws {
        let players = players + stemPlayers.flatMap { $0 } + karaokeEnvelopes
        if let nodeExecutor, let transport {
            guard let generation = try transport.requestStart() else { return }
            nodeExecutor.enqueue { [weak self, engine, players] in
                guard transport.isStarting(generation) else { return }
                let changed: Bool
                do {
                    try nodeExecutor.prepare(engine)
                    // Choose the shared start after all queued stops, schedules and engine preparation.
                    let hostTime = nodeExecutor.startHostTime
                    guard transport.prepareToPlay(at: hostTime, generation: generation) else { return }
                    nodeExecutor.start(players, at: hostTime)
                    changed = transport.didStart(at: hostTime, generation: generation)
                    if let requeue = transport.endRequeue() {
                        // The audio stopped somewhere between being asked to and having done so, and what played
                        // after the main actor read its position is played again.
                        let start = AVAudioTime.seconds(forHostTime: hostTime)
                        let longest = (start - AVAudioTime.seconds(forHostTime: requeue.asked)) * 1_000
                        let shortest = (start - AVAudioTime.seconds(forHostTime: requeue.stopped)) * 1_000
                        EngineDiagnostics.record(
                            "requeue-resumed", songID: nil, position: 0,
                            "break_ms=\(String(format: "%.1f", shortest))...\(String(format: "%.1f", longest))"
                        )
                    }
                } catch {
                    changed = transport.didFail(error, generation: generation)
                }
                if changed {
                    Task { @MainActor [weak self] in
                        guard let self, transport.snapshot.generation == generation else { return }
                        self.onTransportChange?()
                    }
                }
            }
            return
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        guard !offlinePlaying else { return }
        for player in players { player.play() }
        offlinePlaying = true
    }

    /// `requeuing`: the caller queues the audio again from the frame it reads now. The decks stop a moment later, on
    /// their own queue, so there is a break and what played in between is heard twice; the phone's log gets how long.
    func pause(requeuing: Bool = false) {
        let players = players + stemPlayers.flatMap { $0 } + karaokeEnvelopes
        if let nodeExecutor, let transport {
            guard transport.snapshot.startRequested else {
                // No song was started, but the engine may be running: warmed after an interruption, or started by a
                // start that a pause then cancelled. A running engine sends silence, and iOS takes that as playing:
                // the system's player showed a paused song as playing, its position stopped.
                nodeExecutor.enqueue { [engine] in nodeExecutor.pause(engine) }
                return
            }
            _ = frame
            let suspension = transport.suspend(resetFrame: false)
            nodeExecutor.enqueue { [weak self, engine, players] in
                let asked = mach_absolute_time()
                let time = nodeExecutor.pause(players, in: engine)
                if requeuing { transport.beginRequeue(asked: asked, stopped: mach_absolute_time()) }
                guard transport.didPause(time, after: suspension.startHostTime, generation: suspension.generation)
                else { return }
                Task { @MainActor [weak self] in
                    guard let self, transport.snapshot.generation == suspension.generation else { return }
                    self.onTransportChange?()
                }
            }
            return
        }
        for player in players { player.pause() }
        offlinePlaying = false
    }

    func flush() {
        let players = players + stemPlayers.flatMap { $0 } + karaokeEnvelopes
        defer {
            for gain in originalGainUnits + stemGainUnits.flatMap({ $0 }) {
                gain.setEnabled(karaokeEnabled, delayed: false)
            }
        }
        if let nodeExecutor, let transport {
            _ = transport.suspend(resetFrame: true)
            nodeExecutor.enqueue { [players, equalizer, limiter] in
                for player in players { nodeExecutor.stop(player) }
                nodeExecutor.reset(equalizer)
                // It still holds the last moment before a jump, which would play ahead of the new place.
                limiter?.reset()
            }
            return
        }
        for player in players { player.stop() }
        equalizer.reset()
        limiter?.reset()
        offlinePlaying = false
        offlineFrame = 0
    }

    func stop() {
        flush()
        if let nodeExecutor {
            nodeExecutor.enqueue { [engine] in nodeExecutor.stop(engine) }
            return
        }
        engine.stop()
    }

    /// Sets a deck's mixer only when its volume changes, on the node operations queue. The transport tick asked on
    /// every pass, and each set takes AVAudioEngine's lock: while the queue held it after a seek (stopping and
    /// rescheduling players) the main thread waited about 200 ms, a freeze after every lyric tap.
    func setVolume(_ volume: Float, on deck: Int) {
        let value = min(1, max(0, volume / engineDeckGain))
        guard appliedVolumes[deck] != value else { return }
        appliedVolumes[deck] = value
        let mixer = mixers[deck]
        if let nodeExecutor {
            nodeExecutor.enqueue { [mixer] in mixer.outputVolume = value }
        } else {
            mixer.outputVolume = value
        }
    }

    func setKaraoke(_ settings: KaraokeSettings?) {
        let gains = KaraokeMixGains(settings ?? KaraokeSettings())
        let enabled = settings != nil
        let activationChanged = enabled != karaokeEnabled
        let delayed = activationChanged && enabled && playing && frame > 0
        for gain in originalGainUnits {
            gain.setLevel(1 - gains.original)
            if activationChanged { gain.setEnabled(enabled, delayed: delayed) }
        }
        for deck in stemGainUnits {
            for (index, gain) in deck.enumerated() {
                gain.setLevel(gains.stems[index])
                if activationChanged { gain.setEnabled(enabled, delayed: delayed) }
            }
        }
        karaokeEnabled = enabled
    }

    func scheduleStems(
        _ stems: KaraokeStemBuffers, on deck: Int, songStart: AVAudioFramePosition,
        notBefore: AVAudioFramePosition, schedule: KaraokeStemSchedule, coverage: KaraokeScheduledStems,
        didSchedule: @escaping @MainActor @Sendable (Range<AVAudioFramePosition>) -> Void
    ) {
        guard stemPlayers.indices.contains(deck) else { return }
        let rate = format.sampleRate
        let original = players[deck]
        let stemsPlayers = stemPlayers[deck]
        let envelopePlayer = karaokeEnvelopes[deck]
        let manuallyPlaying = rendering.isOffline && offlinePlaying
        let operation: @Sendable () -> Range<AVAudioFramePosition>? = { [nodeExecutor, transport] in
            guard !schedule.token.isCancelled else { return nil }
            let state = transport?.snapshot
            let playing = state?.startHostTime != nil || manuallyPlaying
            let nodeTime = playing ? nodeExecutor?.renderTime(of: original) : nil
            let rendered: AVAudioFramePosition?
            if let time = nodeTime, let start = state?.startHostTime, time.hostTime >= start {
                rendered = time.frame
            } else if let state, let start = state.startHostTime {
                let host = mach_absolute_time()
                let elapsed = host > start ? AVAudioTime.seconds(forHostTime: host - start) : 0
                rendered = state.frame + AVAudioFramePosition((elapsed * rate).rounded(.up))
            } else {
                rendered = nil
            }
            // Leave preparation time as well as the required 50 ms before the first audible frame.
            let safety = AVAudioFramePosition((rate * 0.1).rounded(.up))
            // The previous session may have scheduled buffers whose main-actor callback is still pending.
            // All sessions for this song share confirmed coverage on this same FIFO queue.
            let confirmed = coverage.through
            let first = max(
                songStart + AVAudioFramePosition(max(stems.offset, confirmed ?? stems.offset)),
                max(notBefore, rendered.map { $0 + safety } ?? notBefore)
            )
            let discard = Int(first - songStart) - stems.offset
            guard discard < stems.count else { return nil }
            do {
                let hasGap = schedule.scheduledThrough.map { first > $0 } ?? false
                let continuing =
                    (confirmed ?? schedule.continuingThrough).map { first == songStart + AVAudioFramePosition($0) }
                    ?? false
                // Only cancellation joining audio that's already playing fades in (to avoid a click). Stems scheduled
                // while the song is held start on its very first sample, so a fade would let the original through.
                let beginsLate =
                    playing && schedule.firstFrame == nil && !continuing && (schedule.fadesIn || discard > 0)
                let fadeStart = hasGap || beginsLate ? first : schedule.fadeStart
                let fadeOffset = fadeStart.map { Int(first - $0) } ?? 0
                let rampFrames = Int((rate * 0.1).rounded())
                let fade = fadeStart != nil && fadeOffset < rampFrames ? rampFrames : 0
                let slice = try stems.slice(discarding: discard, fadeInFrames: fade, fadeOffset: fadeOffset)
                guard
                    let envelope = AVAudioPCMBuffer(
                        pcmFormat: slice.buffers[0].format, frameCapacity: AVAudioFrameCount(slice.count)),
                    let samples = envelope.floatChannelData
                else { throw AudioEngineFailure.allocation }
                envelope.frameLength = envelope.frameCapacity
                for index in 0..<slice.count {
                    let level = fade > 0 ? min(1, Float(index + fadeOffset) / Float(fade)) : 1
                    samples[0][index] = level
                    samples[1][index] = level
                }
                guard !schedule.token.isCancelled else { return nil }
                if playing, let time = nodeExecutor?.renderTime(of: original),
                    let start = state?.startHostTime, time.hostTime >= start,
                    first < time.frame + AVAudioFramePosition((rate * 0.05).rounded(.up))
                {
                    return nil
                }
                for (index, buffer) in slice.buffers.enumerated() {
                    if let nodeExecutor {
                        nodeExecutor.schedule(
                            buffer, on: stemsPlayers[index], at: first, sampleRate: rate, completion: {})
                    } else {
                        stemsPlayers[index].scheduleBuffer(buffer, at: AVAudioTime(sampleTime: first, atRate: rate))
                    }
                }
                if let nodeExecutor {
                    nodeExecutor.schedule(envelope, on: envelopePlayer, at: first, sampleRate: rate, completion: {})
                } else {
                    envelopePlayer.scheduleBuffer(envelope, at: AVAudioTime(sampleTime: first, atRate: rate))
                }
                schedule.firstFrame = schedule.firstFrame ?? first
                schedule.fadeStart = fadeStart
                schedule.scheduledThrough = first + AVAudioFramePosition(slice.count)
                let offset = Int(first - songStart)
                coverage.record(offset..<(offset + slice.count))
                return first..<(first + AVAudioFramePosition(slice.count))
            } catch {
                // Missing cancellation PCM leaves the original deck playing unchanged.
                schedule.token.cancel()
                return nil
            }
        }
        let submit: @Sendable () -> Void = {
            guard let range = operation() else { return }
            Task { @MainActor in didSchedule(range) }
        }
        if let enqueueStemOperation {
            enqueueStemOperation(submit)
        } else if let nodeExecutor {
            nodeExecutor.enqueue(submit)
        } else if let range = operation() {
            didSchedule(range)
        }
    }

    // Offline tests can hold stem submissions while the original deck still schedules normally.
    var enqueueStemOperation: (@Sendable (@escaping @Sendable () -> Void) -> Void)?

    func setOutputVolume(_ volume: Float) {
        if let transport {
            transport.setOutputVolume(volume)
            return
        }
        engine.mainMixerNode.outputVolume = AudioGraphDebugOutput.audible(volume)
    }

    /// Copies the mix as heard (after the EQ and output volume) to `meter`, or removes the tap for nil.
    /// A manual renderer never measures.
    func meterLevels(_ meter: AudioLevelMeter?) {
        guard !rendering.isOffline else { return }
        // A bus takes one tap; installing a second raises.
        if isMeteringLevels { engine.mainMixerNode.removeTap(onBus: 0) }
        isMeteringLevels = meter != nil
        guard let meter else { return }
        engine.mainMixerNode.installTap(
            onBus: 0, bufferSize: 1_024, format: nil, block: AudioLevelMeter.tap(feeding: meter))
    }

    func apply(equalizer settings: EqualizerSettings) {
        let value = settings.clampedForPlayback
        if let nodeExecutor {
            nodeExecutor.enqueue { [equalizer] in Self.apply(value, to: equalizer) }
            return
        }
        Self.apply(value, to: equalizer)
    }

    private nonisolated static func apply(_ value: EqualizerSettings, to equalizer: AVAudioUnitEQ) {
        for (index, band) in equalizer.bands.enumerated() {
            band.gain = value.bands[index]
            band.bypass = band.gain == 0
        }
        equalizer.globalGain = value.preamp
        equalizer.bypass = value.preamp == 0 && value.bands.allSatisfy { $0 == 0 }
    }

    func render(frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        guard rendering.isOffline else { throw AudioEngineFailure.offlineOnly }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw AudioEngineFailure.allocation
        }
        for _ in 0..<8 {
            let status = try engine.renderOffline(frames, to: buffer)
            switch status {
            case .success:
                guard buffer.frameLength == frames else { throw AudioEngineFailure.render }
                if playing { offlineFrame += AVAudioFramePosition(frames) }
                return buffer
            case .cannotDoInCurrentContext:
                continue
            case .error, .insufficientDataFromInputNode:
                throw AudioEngineFailure.render
            @unknown default:
                throw AudioEngineFailure.render
            }
        }
        throw AudioEngineFailure.render
    }
}

/// `-SongbirdDebugSilent` (debug builds): playback runs normally at zero output volume, so simulator tours and phone
/// probes that start a song stay silent without touching the system volume.
enum AudioGraphDebugOutput {
    #if DEBUG
    static let isSilent = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSilent")
    #else
    static let isSilent = false
    #endif

    static func audible(_ volume: Float) -> Float { isSilent ? 0 : volume }
}
