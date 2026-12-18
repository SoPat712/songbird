import AVFAudio
import AudioToolbox
import Foundation
import Synchronization

/// Decodes a cached file, jumping directly to FLAC or MP3 frames on a first-play seek.
///
/// FLAC seeks are sample-exact. MP3 CBR seeks retain the decoder's frame alignment; VBR
/// seeks estimate time from the Xing TOC or average bitrate. A TOC has one-percent time
/// intervals and 1/256-file byte resolution; without it, error depends on bitrate changes.
/// Reads, seeks and initialization may block and belong on a decoding thread.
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
            guard let buffer = try current.read(maxFrames: count) else { return nil }
            currentPosition.store(position + Int64(buffer.frameLength), ordering: .relaxed)
            return buffer
        }
    }

    /// Seeks in the track's playable timeline, fetching a frame near uncached targets.
    public func seek(to frame: AVAudioFramePosition) throws {
        try lock.withLock {
            guard frame >= 0, frame <= lengthInFrames else { throw SeekingFailure.invalidData }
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
                    if let start {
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
