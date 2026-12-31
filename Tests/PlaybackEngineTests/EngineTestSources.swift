import AVFAudio
import Foundation
import SongbirdModels

@testable import PlaybackEngine

struct EngineTestResolver: StreamResolving {
    func source(for track: PlayableTrack) async throws -> StreamSource {
        .file(url: URL(filePath: "/engine-tests/\(track.id)"), headers: [:], container: "pcm")
    }
}

/// Resolves one song only once the test opens the gate, like a server slow to answer for the next song.
struct EngineGatedResolver: StreamResolving {
    let gatedID: String
    let gate: EngineResolveGate

    func source(for track: PlayableTrack) async throws -> StreamSource {
        if track.id == gatedID { await gate.wait() }
        return try await EngineTestResolver().source(for: track)
    }
}

final class EngineResolveGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            guard !isOpen else {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let waiting = waiters
        waiters = []
        lock.unlock()
        for waiter in waiting { waiter.resume() }
    }
}

struct EngineTestSourceSpec: Sendable {
    enum Signal: Sendable {
        case constant(Float)
        case sine(frequency: Double, amplitude: Float)
        case ramp
        /// Several tones at once that are never louder than `sum` together.
        case tones([Double], sum: Float)

        func sample(at frame: AVAudioFramePosition) -> Float {
            switch self {
            case .constant(let value):
                value
            case .sine(let frequency, let amplitude):
                amplitude * Float(sin(2 * .pi * frequency * Double(frame) / 44_100))
            case .ramp:
                Float(Double(frame) / 1_000_000)
            case .tones(let frequencies, let sum):
                sum / Float(frequencies.count)
                    * Float(frequencies.reduce(0) { $0 + sin(2 * .pi * $1 * Double(frame) / 44_100) })
            }
        }
    }

    var frames: AVAudioFramePosition
    var signal: Signal
    var failsToOpen = false
    var readFailureAt: AVAudioFramePosition?
    /// A damaged stretch: a read inside it fails as a real file's does, and a seek past it works.
    var unreadable: Range<AVAudioFramePosition>?
    /// Where the audio stops, when the file holds less than its length says.
    var endsAt: AVAudioFramePosition?
}

enum EngineTestSourceError: Error {
    case missingTrack(String)
    case opening(String)
    case reading
    case allocation
}

func engineTestSources(_ specifications: [String: EngineTestSourceSpec]) -> PCMSourceFactory {
    PCMSourceFactory { source, startAt in
        let url: URL
        switch source {
        case .file(let location, _, _), .transcode(let location, _, _):
            url = location
        }
        let id = url.lastPathComponent
        guard let specification = specifications[id] else {
            throw EngineTestSourceError.missingTrack(id)
        }
        guard !specification.failsToOpen else {
            throw EngineTestSourceError.opening(id)
        }
        let result = EngineTestPCMSource(specification: specification)
        try result.seek(to: AVAudioFramePosition((startAt * 44_100).rounded()))
        return result
    }
}

// The format and specification are immutable. Every access to the mutable frame cursor
// is protected by the lock, including the complete read and seek operations.
final class EngineTestPCMSource: PCMSource, @unchecked Sendable {
    let processingFormat: AVAudioFormat
    let knownLengthInFrames: AVAudioFramePosition?

    private let specification: EngineTestSourceSpec
    private let lock = NSLock()
    private var frame: AVAudioFramePosition = 0

    init(specification: EngineTestSourceSpec) {
        self.specification = specification
        knownLengthInFrames = specification.frames
        processingFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    }

    var position: AVAudioFramePosition {
        lock.lock()
        defer { lock.unlock() }
        return frame
    }

    func read(maxFrames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }

        if let failure = specification.readFailureAt, frame >= failure {
            throw EngineTestSourceError.reading
        }
        var end = specification.endsAt ?? specification.frames
        if let gap = specification.unreadable, frame < gap.upperBound {
            guard frame < gap.lowerBound else {
                throw UnreadableAudio(start: Double(frame) / 44_100, end: Double(gap.upperBound) / 44_100)
            }
            end = min(end, gap.lowerBound)
        }
        let count = min(AVAudioFramePosition(maxFrames), end - frame)
        guard count > 0 else { return nil }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: AVAudioFrameCount(count)),
            let channels = buffer.floatChannelData
        else {
            throw EngineTestSourceError.allocation
        }
        buffer.frameLength = AVAudioFrameCount(count)
        for offset in 0..<Int(count) {
            let sample = specification.signal.sample(at: frame + AVAudioFramePosition(offset))
            channels[0][offset] = sample
            channels[1][offset] = sample
        }
        frame += count
        return buffer
    }

    func seek(to target: AVAudioFramePosition) throws {
        lock.lock()
        defer { lock.unlock() }
        frame = min(max(0, target), specification.frames)
    }
}
