import AVFAudio
import Foundation
import Synchronization

final class KaraokeStreamToken: Sendable {
    private let cancelled = Atomic<Bool>(false)
    var isCancelled: Bool { cancelled.load(ordering: .acquiring) }
    func cancel() { cancelled.store(true, ordering: .releasing) }
}

// PCM is immutable after submission; the separation worker and the node operations queue only read it.
struct KaraokeStemBuffers: @unchecked Sendable {
    let offset: Int
    let buffers: [AVAudioPCMBuffer]

    var count: Int { Int(buffers[0].frameLength) }
    var end: Int { offset + count }

    /// The same stems placed on another timeline (a seek starts its song's frames at zero).
    func moved(by frames: Int) -> Self { Self(offset: offset + frames, buffers: buffers) }

    init(output: StemStreamOutput, format: AVAudioFormat) throws {
        offset = output.offset
        buffers = try output.mix.sources.map { stem in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(stem.left.count)),
                let data = buffer.floatChannelData
            else { throw AudioEngineFailure.allocation }
            buffer.frameLength = AVAudioFrameCount(stem.left.count)
            for index in stem.left.indices {
                data[0][index] = -stem.left[index]
                data[1][index] = -stem.right[index]
            }
            return buffer
        }
    }

    init(offset: Int, buffers: [AVAudioPCMBuffer]) {
        self.offset = offset
        self.buffers = buffers
    }

    func slice(discarding count: Int, fadeInFrames: Int, fadeOffset: Int = 0) throws -> Self {
        let remaining = self.count - count
        let result = try buffers.map { original in
            let buffer = try engineBufferSlice(
                original, offset: AVAudioFrameCount(count), count: AVAudioFrameCount(remaining))
            guard fadeInFrames > 0, let samples = buffer.floatChannelData else { return buffer }
            // A fade needs its own storage even when the requested slice is the whole buffer.
            guard let faded = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
                let destination = faded.floatChannelData
            else { throw AudioEngineFailure.allocation }
            faded.frameLength = buffer.frameLength
            for channel in 0..<2 {
                for index in 0..<remaining {
                    destination[channel][index] =
                        samples[channel][index] * min(1, Float(index + fadeOffset) / Float(fadeInFrames))
                }
            }
            return faded
        }
        return Self(offset: offset + count, buffers: result)
    }
}

// Only the node operations queue (or the main thread in offline mode) changes the first-buffer cursor.
final class KaraokeStemSchedule: @unchecked Sendable {
    let token = KaraokeStreamToken()
    let fadesIn: Bool
    let continuingThrough: Int?
    var firstFrame: AVAudioFramePosition?
    var fadeStart: AVAudioFramePosition?
    var scheduledThrough: AVAudioFramePosition?

    init(fadesIn: Bool, continuingThrough: Int?) {
        self.fadesIn = fadesIn
        self.continuingThrough = continuingThrough
    }
}
