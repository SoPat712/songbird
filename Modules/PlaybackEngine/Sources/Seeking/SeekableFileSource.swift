import AVFAudio
import AudioToolbox
import Foundation
import Synchronization

/// A stretch of a song's file that can't be read, with audio again after it, in seconds of the song.
public struct UnreadableAudio: Error, Equatable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval

    /// The longest such stretch that plays as silence, in seconds, instead of being thrown.
    static let longestSilence = 1.0
}

/// Decodes a cached file, jumping directly to FLAC or MP3 frames on a first-play seek.
///
/// FLAC seeks are sample-exact. MP3 CBR seeks retain the decoder's frame alignment; VBR
/// seeks estimate time from the Xing TOC or average bitrate. A TOC has one-percent time
/// intervals and 1/256-file byte resolution; without it, error depends on bitrate changes.
/// Reads, seeks and initialization may block and belong on a decoding thread.
///
/// Core Audio gives up at the first FLAC frame it can't decode and reports the end of the file, so one wrong byte
/// cost the rest of the song. Reading carries on at the next good frame instead: a short gap plays as silence, which
/// keeps the song's timeline, and a longer one is thrown as `UnreadableAudio`, for the player to seek past.
public final class SeekableFileSource: PCMSource, @unchecked Sendable {
    /// The original file's decoded float format.
    public let processingFormat: AVAudioFormat
    /// Playable length from the original decoder, including its gapless trim information.
    public let lengthInFrames: AVAudioFramePosition
    /// Exact playable length in the track's timeline.
    public var knownLengthInFrames: AVAudioFramePosition? { lengthInFrames }
    /// The track frame returned by the next read.
    public var position: AVAudioFramePosition { currentPosition.load(ordering: .relaxed) }

    private enum Index: Sendable {
        case flac(FLACSeekIndex)
        case mp3(MP3SeekIndex)
        case other
    }

    private let bytes: SeekingCacheBytes
    private let fileLength: Int64
    private let index: Index
    private let original: StreamDecoder
    // `lock` guards both decoders; the atomic position stays readable during network waits.
    private let lock = NSLock()
    private var current: StreamDecoder
    private let currentPosition = Atomic<Int64>(0)
    /// Core Audio's own seek can't get past damage either, so a damaged file seeks by its frames.
    private var isDamaged = false
    /// A seek landed on damage; the next read finds where the audio goes on.
    private var needsResuming = false
    /// Frames of silence still to come in place of a short unreadable stretch.
    private var silence: Int64 = 0

    /// Opens the original decoder and reads the seek metadata for a confirmed FLAC or MP3.
    public init(cache: StreamCache, container: String?) throws {
        let bytes = SeekingCacheBytes(cache: cache)
        let fileLength = try bytes.length()
        let signature = try seekingBytes(from: bytes, offset: 0, count: 4)
        let isFLAC = signature == Array("fLaC".utf8)
        let isMPEG = MP3SeekIndex.hasFrameHeader(signature)
        let isMP3 = signature.starts(with: Array("ID3".utf8)) || isMPEG
        let hint =
            isFLAC
            ? kAudioFileFLACType
            : (isMPEG ? kAudioFileMP3Type : StreamDecoder.typeHint(forContainer: container))
        // Opening an MP3 looks for an ID3v1 tag in its last bytes, which would make a request for
        // the end of the file while its start is still arriving. The tag only names the song, so a
        // tag not here yet reads as none and the bytes play as the padding they are to the decoder.
        let opening = isMP3 ? TagProbeBytes(bytes, fileLength: fileLength) : nil
        let decoder = try StreamDecoder(source: opening.map { $0 as any ByteSource } ?? bytes, typeHint: hint)
        opening?.opened()
        self.bytes = bytes
        self.fileLength = fileLength
        original = decoder
        current = decoder
        processingFormat = decoder.processingFormat
        lengthInFrames = decoder.lengthInFrames
        // The source factory reopens unknown-length files progressively.
        guard lengthInFrames > 0 else {
            index = .other
            return
        }
        if isFLAC, let flac = try FLACSeekIndex.parse(source: bytes, fileLength: fileLength) {
            index = .flac(flac)
        } else if isMP3,
            let mp3 = try MP3SeekIndex.parse(
                source: bytes, fileLength: fileLength, playableLength: decoder.lengthInFrames
            )
        {
            index = .mp3(mp3)
        } else {
            index = .other
        }
    }

    /// Reads up to `maxFrames`, stopping at the original file's gapless end.
    public func read(maxFrames: AVAudioFrameCount = 8192) throws -> AVAudioPCMBuffer? {
        try lock.withLock {
            let position = currentPosition.load(ordering: .relaxed)
            let remaining = lengthInFrames - position
            guard remaining > 0, maxFrames > 0 else { return nil }
            let count = AVAudioFrameCount(min(Int64(maxFrames), remaining))
            var buffer: AVAudioPCMBuffer?
            if silence == 0 {
                do {
                    if !needsResuming { buffer = try current.read(maxFrames: count) }
                    if buffer == nil, try !continuesPastDamage(at: position) { return nil }
                } catch let failure as StreamDecoder.Failure {
                    guard try continuesPastDamage(at: position, failure: failure) else { throw failure }
                }
                if buffer == nil, silence == 0 { buffer = try current.read(maxFrames: count) }
            }
            if buffer == nil, silence > 0 { buffer = quiet(AVAudioFrameCount(min(Int64(count), silence))) }
            guard let buffer else { return nil }
            currentPosition.store(position + Int64(buffer.frameLength), ordering: .relaxed)
            return buffer
        }
    }

    /// Moves the decoder to the next audio that can be read after it stopped before the song's end. Returns false
    /// when the song just ends here, and throws when too much is missing for silence, or nothing more can be read.
    private func continuesPastDamage(at position: Int64, failure: StreamDecoder.Failure? = nil) throws -> Bool {
        let rate = processingFormat.sampleRate
        let next: Int64?
        switch index {
        case .flac(let flac):
            // Core Audio passes over a single bad frame by itself, so a song can end a moment early with nothing
            // left to play. A file cut off half way ends at its last byte too, but its last frame says how far it got.
            let end = current.reachedEnd ? try flac.lastFrameEnd(source: bytes) : nil
            if let end, Double(lengthInFrames - end) <= 2 * rate { return false }
            next = end == nil ? try resume(flac, at: position) : nil
        // An MP3's length can be an estimate, and its decoder finds the next frame by itself; others report damage.
        case .mp3, .other: return false
        }
        guard let next else {
            guard Double(lengthInFrames - position) > 2 * rate else { return false }
            throw failure ?? StreamDecoder.Failure.read(kAudioFileInvalidFileError)
        }
        guard Double(next - position) <= UnreadableAudio.longestSilence * rate else {
            // Until a seek, the next audio still isn't this position's.
            needsResuming = true
            throw UnreadableAudio(start: Double(position) / rate, end: Double(next) / rate)
        }
        silence = next - position
        return true
    }

    /// Opens a decoder at the first frame from `position` on that decodes, and returns where its audio begins.
    private func resume(_ flac: FLACSeekIndex, at position: Int64) throws -> Int64? {
        var candidate = try flac.soundFrame(reaching: position, source: bytes)
        while let frame = candidate {
            let start = max(position, frame.sample)
            // A frame can look right and still not decode, which only reading it tells.
            if try decoder(at: frame, of: flac, playingFrom: start)?.read(maxFrames: 1) != nil,
                let decoder = try decoder(at: frame, of: flac, playingFrom: start)
            {
                isDamaged = true
                needsResuming = false
                current = decoder
                return start
            }
            candidate = try flac.soundFrame(after: frame, source: bytes)
        }
        return nil
    }

    /// A decoder whose next read is `sample`, or nil when the audio up to there doesn't decode.
    private func decoder(
        at frame: FLACSeekIndex.Frame, of flac: FLACSeekIndex, playingFrom sample: Int64
    ) throws
        -> StreamDecoder?
    {
        let slice = SeekingByteSlice(
            source: bytes, prefix: flac.virtualHeader, start: frame.offset, fileLength: fileLength
        )
        do {
            let decoder = try StreamDecoder(source: slice, typeHint: kAudioFileFLACType)
            try discard(sample - frame.sample, from: decoder)
            return decoder
        } catch is StreamDecoder.Failure {
            return nil
        } catch SeekingFailure.unexpectedEnd {
            return nil
        }
    }

    private func quiet(_ frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: frames),
            let channels = buffer.floatChannelData
        else { return nil }
        buffer.frameLength = frames
        for channel in 0..<Int(processingFormat.channelCount) {
            channels[channel].update(repeating: 0, count: Int(frames))
        }
        silence -= Int64(frames)
        return buffer
    }

    /// Seeks in the track's playable timeline, fetching a frame near uncached targets.
    public func seek(to frame: AVAudioFramePosition) throws {
        try lock.withLock {
            guard frame >= 0, frame <= lengthInFrames else { throw SeekingFailure.invalidData }
            silence = 0
            needsResuming = false
            if frame == lengthInFrames {
                currentPosition.store(frame, ordering: .relaxed)
                return
            }
            if frame == 0 || canSeekOriginal(to: frame) {
                try original.seek(to: frame)
                current = original
            } else {
                switch index {
                case .flac(let flac):
                    let start: FLACSeekIndex.Frame?
                    do {
                        start = try flac.jump(to: frame, source: bytes)
                    } catch is SeekingFailure {
                        // Only a frame-search failure uses Core Audio's slower native seek.
                        // Byte-source errors, including cancellation, propagate unchanged.
                        start = nil
                    }
                    if let start, try isDamaged || !flac.isSound(start, source: bytes) {
                        needsResuming = true
                    } else if let start {
                        let slice = SeekingByteSlice(
                            source: bytes, prefix: flac.virtualHeader,
                            start: start.offset, fileLength: fileLength
                        )
                        let decoder = try StreamDecoder(source: slice, typeHint: kAudioFileFLACType)
                        try discard(frame - start.sample, from: decoder)
                        current = decoder
                    } else {
                        try original.seek(to: frame)
                        current = original
                    }
                case .mp3(let mp3):
                    let start = try mp3.jump(to: frame, source: bytes)
                    let slice = SeekingByteSlice(source: bytes, start: start.offset, fileLength: fileLength)
                    let decoder = try StreamDecoder(source: slice, typeHint: kAudioFileMP3Type)
                    try discard(frame + mp3.encoderDelay - start.encodedSample, from: decoder)
                    current = decoder
                case .other:
                    try original.seek(to: frame)
                    current = original
                }
            }
            currentPosition.store(frame, ordering: .relaxed)
        }
    }

    private func canSeekOriginal(to frame: Int64) -> Bool {
        let start: Int64
        let limit: Int64
        switch index {
        case .flac(let flac):
            guard !isDamaged else { return false }
            start = flac.audioStart
            limit = flac.cachedByteLimit(for: frame)
        case .mp3(let mp3):
            start = mp3.audioStart
            // The average offset is exact to at most one padding byte per CBR frame.
            // VBR estimates cannot prove that every intervening byte is cached.
            limit =
                mp3.isVariableBitRate
                ? fileLength
                : min(fileLength, mp3.byteOffset(for: frame) + 4096)
        case .other:
            return true
        }
        return bytes.contains(start..<max(start, limit), fileLength: fileLength)
    }

    /// The bytes of an MP3 being opened, with an ID3v1 tag that hasn't downloaded yet left out.
    private final class TagProbeBytes: ByteSource {
        private static let tagLength: Int64 = 128
        private let bytes: SeekingCacheBytes
        private let fileLength: Int64
        private let opening = Atomic<Bool>(true)

        init(_ bytes: SeekingCacheBytes, fileLength: Int64) {
            self.bytes = bytes
            self.fileLength = fileLength
        }

        func opened() { opening.store(false, ordering: .relaxed) }

        func length() throws -> Int64 { fileLength }

        func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
            if opening.load(ordering: .relaxed), offset >= fileLength - Self.tagLength, offset < fileLength,
                !bytes.contains(offset..<min(fileLength, offset + Int64(count)), fileLength: fileLength)
            {
                return 0
            }
            return try bytes.read(into: buffer, offset: offset, count: count)
        }
    }

    private func discard(_ frames: Int64, from decoder: StreamDecoder) throws {
        guard frames >= 0,
            decoder.processingFormat.sampleRate == processingFormat.sampleRate,
            decoder.processingFormat.channelCount == processingFormat.channelCount
        else {
            throw SeekingFailure.invalidData
        }
        var remaining = frames
        while remaining > 0 {
            guard let buffer = try decoder.read(maxFrames: AVAudioFrameCount(min(8192, remaining))) else {
                throw SeekingFailure.unexpectedEnd
            }
            remaining -= Int64(buffer.frameLength)
        }
    }
}
