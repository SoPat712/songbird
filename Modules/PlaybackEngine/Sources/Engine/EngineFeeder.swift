import AVFAudio
import Foundation

// Mixer outputVolume is limited to 0...1. A fixed PCM gain leaves room for +6 dB normalization.
let engineDeckGain: Float = 2

enum AudioEngineFailure: Error, LocalizedError {
    case invalidFormat
    case allocation
    case conversion(String)
    case offlineOnly
    case sourceNotReady
    case render
    /// The song's audio ended with almost none of its known length: an empty or broken file.
    case emptyAudio

    var errorDescription: String? {
        switch self {
        case .invalidFormat: "The audio format is not supported."
        case .allocation: "An audio buffer could not be allocated."
        case .conversion(let message): "Audio conversion failed: \(message)"
        case .offlineOnly: "Rendering is available only in offline mode."
        case .sourceNotReady: "The stream is still being resolved."
        case .render: "The audio engine could not render the requested frames."
        case .emptyAudio: "The song's audio is empty or incomplete."
        }
    }
}

struct EnginePCMChunk {
    let offset: AVAudioFramePosition
    let buffer: AVAudioPCMBuffer

    var end: AVAudioFramePosition { offset + AVAudioFramePosition(buffer.frameLength) }
}

// `condition` guards cancellation, the mailbox and counters. `reader` belongs to the decoding Thread,
// or exclusively to the main thread in offline mode; published PCM is never mutated.
final class EngineFeeder: @unchecked Sendable {
    struct Snapshot {
        var duration: TimeInterval?
        var expectedFrames: AVAudioFramePosition?
        var generated: AVAudioFramePosition = 0
        var scheduled: AVAudioFramePosition = 0
        var consumed: AVAudioFramePosition = 0
        var ended = false
        var failure: (any Error)?
    }

    private let stream: StreamSource
    private let startTime: TimeInterval
    private let format: AVAudioFormat
    private let factory: PCMSourceFactory
    private let offline: Bool
    private let condition = NSCondition()
    private var cancellation = EngineCancellation()
    private var state = Snapshot()
    private var ready: [EnginePCMChunk] = []
    private var target: AVAudioFramePosition = 0
    private var cancelled = false
    private var scheduleGeneration = 0
    private var decodeGeneration = 0
    private var pendingSeek: TimeInterval?
    private var operating = false
    private var reopenReader = false
    private var reader: EnginePCMReader?
    // Guarded by `condition`, so the main thread can ask the open source how much has downloaded.
    private var loading: (any LoadingReporting)?

    init(stream: StreamSource, startTime: TimeInterval, format: AVAudioFormat, factory: PCMSourceFactory, offline: Bool)
    {
        self.stream = stream
        self.startTime = startTime
        self.format = format
        self.factory = factory
        self.offline = offline
        if !offline {
            let thread = Thread { [self] in autoreleasepool { run() } }
            thread.name = "Playback decoding"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    deinit { cancellation.cancel() }

    var snapshot: Snapshot {
        condition.lock()
        defer { condition.unlock() }
        return state
    }

    /// How much of the song the open source holds, or nil when it can't tell.
    var loadedAudio: LoadedAudio? {
        condition.lock()
        let loading = loading
        condition.unlock()
        return loading?.loadedAudio
    }

    func request(through frame: AVAudioFramePosition) {
        condition.lock()
        target = max(target, frame)
        condition.signal()
        condition.unlock()
    }

    func takeReady() -> [EnginePCMChunk] {
        condition.lock()
        defer { condition.unlock() }
        let result = ready
        ready.removeAll(keepingCapacity: true)
        return result
    }

    func seek(to seconds: TimeInterval) {
        condition.lock()
        guard !cancelled else {
            condition.unlock()
            return
        }
        let superseded: EngineCancellation?
        if operating {
            superseded = cancellation
            cancellation = EngineCancellation()
            reopenReader = true
        } else {
            superseded = nil
        }
        decodeGeneration += 1
        scheduleGeneration += 1
        pendingSeek = seconds
        target = 0
        ready.removeAll()
        state = Snapshot(duration: state.duration)
        condition.signal()
        condition.unlock()
        // The worker must leave its old read before it can open the seek's new source.
        superseded?.cancel()
    }

    func cancel() {
        condition.lock()
        cancelled = true
        ready.removeAll()
        condition.broadcast()
        let cancellation = cancellation
        condition.unlock()
        cancellation.cancel()
        if offline { reader = nil }
    }

    func didSchedule(frames: AVAudioFramePosition) -> Int {
        condition.lock()
        defer { condition.unlock() }
        state.scheduled += frames
        return scheduleGeneration
    }

    func didConsume(frames: AVAudioFramePosition, generation: Int) {
        condition.lock()
        defer { condition.unlock() }
        guard generation == scheduleGeneration else { return }
        state.consumed += frames
    }

    func clearScheduledCounts() {
        condition.lock()
        scheduleGeneration += 1
        state.scheduled = 0
        state.consumed = 0
        condition.unlock()
    }

    /// Offline callers run on the main actor, with no decoding thread or timer.
    func fillSynchronously() {
        precondition(offline)
        while shouldDecode { autoreleasepool { decode() } }
    }

    private var shouldDecode: Bool {
        condition.lock()
        defer { condition.unlock() }
        return !cancelled && hasWork
    }

    // Read only while `condition` is locked; an ended reader stays available for later seeks.
    private var hasWork: Bool {
        pendingSeek != nil || (!state.ended && state.failure == nil && state.generated < target)
    }

    private func run() {
        defer { reader = nil }
        while true {
            condition.lock()
            while !cancelled && !hasWork {
                condition.wait()
            }
            let done = cancelled
            condition.unlock()
            if done { return }
            autoreleasepool { decode() }
        }
    }

    private func decode() {
        condition.lock()
        let generation = decodeGeneration
        let seek = pendingSeek
        pendingSeek = nil
        let cancellation = cancellation
        let reopen = reopenReader
        reopenReader = false
        operating = true
        condition.unlock()
        // The superseded reader closes after its replacement opens, so a transcode can hand over its download.
        let superseded = reopen ? reader : nil
        defer { withExtendedLifetime(superseded) {} }
        if reopen { reader = nil }
        do {
            try cancellation.checkCancellation()
            // Seeking and reading share this worker, so the retained source is never used concurrently.
            try cancellation.withCurrent {
                if let reader {
                    if let seek { try reader.seek(to: seek) }
                } else {
                    reader = try EnginePCMReader(
                        stream: stream, startTime: seek ?? startTime, format: format, factory: factory
                    )
                }
            }
            condition.lock()
            operating = false
            if !cancelled, generation == decodeGeneration, let reader {
                state.duration = reader.duration
                state.expectedFrames = reader.expectedFrames
                loading = reader.loading
            }
            condition.unlock()
            // A read waiting for the network ends when a seek or cancel supersedes it.
            try cancellation.withCurrent { try decodeOne(generation: generation) }
        } catch { fail(error, generation: generation) }
    }

    private func decodeOne(generation: Int) throws {
        guard let reader else { return }
        condition.lock()
        let active =
            !cancelled && generation == decodeGeneration && pendingSeek == nil
            && !state.ended && state.failure == nil && state.generated < target
        operating = active
        condition.unlock()
        guard active else { return }
        let buffer = try reader.read()
        condition.lock()
        defer { condition.unlock() }
        operating = false
        // A seek may have arrived while read waited for bytes from the previous position.
        guard !cancelled, generation == decodeGeneration else { return }
        if let buffer, buffer.frameLength > 0 {
            ready.append(EnginePCMChunk(offset: state.generated, buffer: buffer))
            state.generated += AVAudioFramePosition(buffer.frameLength)
            if let expected = state.expectedFrames, state.generated >= expected { state.ended = true }
        } else {
            state.ended = true
        }
    }

    private func fail(_ error: any Error, generation: Int) {
        condition.lock()
        defer { condition.unlock() }
        operating = false
        if !cancelled, generation == decodeGeneration { state.failure = error }
    }
}

// Confined to one song's decoding Thread, or the main thread for offline rendering.
private final class EnginePCMReader {
    let duration: TimeInterval?
    private(set) var expectedFrames: AVAudioFramePosition?
    var loading: (any LoadingReporting)? { source as? any LoadingReporting }
    private let source: any PCMSource
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private var generated: AVAudioFramePosition = 0
    private var inputEnded = false
    /// A failure met after some of a buffer was converted, thrown once that audio is handed over.
    private var heldFailure: (any Error)?

    init(stream: StreamSource, startTime: TimeInterval, format: AVAudioFormat, factory: PCMSourceFactory) throws {
        source = try factory.open(stream, startTime)
        self.format = format
        let input = source.processingFormat
        guard input.sampleRate.isFinite, input.sampleRate > 0, input.channelCount > 0,
            let converter = AVAudioConverter(from: input, to: format)
        else { throw AudioEngineFailure.invalidFormat }
        self.converter = converter
        converter.primeMethod = .normal
        converter.downmix = input.channelCount > 2
        if input.channelCount == 1 { converter.channelMap = [0, 0] }
        if case .file = stream {
            let frame = AVAudioFramePosition((startTime * input.sampleRate).rounded())
            if source.position != frame { try source.seek(to: frame) }
        }
        if let length = source.knownLengthInFrames {
            duration = Double(length) / input.sampleRate
            let remaining = max(0, length - source.position)
            expectedFrames = AVAudioFramePosition((Double(remaining) * format.sampleRate / input.sampleRate).rounded())
        } else {
            duration = nil
            expectedFrames = nil
        }
    }

    func seek(to seconds: TimeInterval) throws {
        let input = source.processingFormat
        try source.seek(to: AVAudioFramePosition((seconds * input.sampleRate).rounded()))
        converter.reset()
        generated = 0
        inputEnded = false
        heldFailure = nil
        if let length = source.knownLengthInFrames {
            let remaining = max(0, length - source.position)
            expectedFrames = AVAudioFramePosition((Double(remaining) * format.sampleRate / input.sampleRate).rounded())
        } else {
            expectedFrames = nil
        }
    }

    func read() throws -> AVAudioPCMBuffer? {
        if let heldFailure {
            self.heldFailure = nil
            throw heldFailure
        }
        if let expectedFrames, generated >= expectedFrames { return nil }
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192) else {
            throw AudioEngineFailure.allocation
        }
        for _ in 0..<16 {
            var inputFailure: (any Error)?
            var conversionFailure: NSError?
            let result = converter.convert(to: output, error: &conversionFailure) { [self] requested, status in
                guard !inputEnded else {
                    status.pointee = .endOfStream
                    return nil
                }
                do {
                    guard let buffer = try source.read(maxFrames: min(16_384, max(1, requested))),
                        buffer.frameLength > 0
                    else {
                        inputEnded = true
                        status.pointee = .endOfStream
                        return nil
                    }
                    status.pointee = .haveData
                    return buffer
                } catch {
                    inputFailure = error
                    status.pointee = .endOfStream
                    return nil
                }
            }
            if let inputFailure {
                // What was read before it still plays: a song cut short here lost up to a fifth of a second.
                guard output.frameLength > 0 else { throw inputFailure }
                heldFailure = inputFailure
            }
            if let conversionFailure { throw conversionFailure }
            if result == .error { throw AudioEngineFailure.conversion("The converter rejected the source.") }
            if let expectedFrames {
                output.frameLength = min(
                    output.frameLength, AVAudioFrameCount(min(8_192, max(0, expectedFrames - generated))))
            }
            if output.frameLength > 0 {
                if let channels = output.floatChannelData {
                    for channel in 0..<Int(format.channelCount) {
                        for frame in 0..<Int(output.frameLength) { channels[channel][frame] *= engineDeckGain }
                    }
                }
                generated += AVAudioFramePosition(output.frameLength)
                return output
            }
            if result == .endOfStream { return nil }
        }
        throw AudioEngineFailure.conversion("The converter returned no audio.")
    }
}

func engineBufferSlice(
    _ buffer: AVAudioPCMBuffer, offset: AVAudioFrameCount, count: AVAudioFrameCount
) throws -> AVAudioPCMBuffer {
    if offset == 0, count == buffer.frameLength { return buffer }
    guard let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: count),
        let destination = slice.floatChannelData, let source = buffer.floatChannelData
    else { throw AudioEngineFailure.allocation }
    slice.frameLength = count
    for channel in 0..<Int(buffer.format.channelCount) {
        destination[channel].update(from: source[channel].advanced(by: Int(offset)), count: Int(count))
    }
    return slice
}
