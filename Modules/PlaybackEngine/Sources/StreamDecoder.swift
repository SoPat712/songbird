import AVFAudio
import AudioToolbox
import Foundation
import SongbirdModels
import Synchronization

/// Decodes a stream from a `StreamCache` into float PCM with Core Audio (FLAC, ALAC, AAC, MP3).
///
/// `ExtAudioFile` trims the encoder delay and padding recorded in the file (M4A edit lists,
/// iTunSMPB, LAME headers), so tracks decode to their exact length and play back to back
/// without gaps. Reads block on the cache, so call this from a decoding thread, never the
/// render thread.
public final class StreamDecoder: @unchecked Sendable {
    public enum Failure: Error, Equatable {
        case open(OSStatus)
        case property(OSStatus)
        case read(OSStatus)
        case seek(OSStatus)
    }

    public let processingFormat: AVAudioFormat
    /// Playable length after encoder delay and padding are removed.
    public let lengthInFrames: AVAudioFramePosition
    public private(set) var position: AVAudioFramePosition = 0
    /// The encoded sound as the file itself describes it.
    let fileQuality: AudioQuality?

    private let source: Source
    private var audioFile: AudioFileID?
    private var extFile: ExtAudioFileRef?

    /// - Parameter typeHint: e.g. `kAudioFileFLACType`; 0 lets Core Audio sniff the content.
    public convenience init(cache: StreamCache, typeHint: AudioFileTypeID = 0) throws {
        try self.init(source: cache, typeHint: typeHint)
    }

    /// Opens random-access encoded bytes; reads run on the caller's decoding thread.
    public init(source: any ByteSource, typeHint: AudioFileTypeID = 0) throws {
        let box = Source(bytes: source)
        self.source = box
        var fileID: AudioFileID?
        var status = AudioFileOpenWithCallbacks(
            Unmanaged.passUnretained(box).toOpaque(),
            { client, position, count, buffer, actual in
                let source = Unmanaged<Source>.fromOpaque(client).takeUnretainedValue()
                do {
                    let read = try source.bytes.read(into: buffer, offset: position, count: Int(count))
                    actual.pointee = UInt32(read)
                    source.furthestByte.max(position + Int64(read), ordering: .relaxed)
                    return noErr
                } catch {
                    source.failure.withLock { $0 = error }
                    actual.pointee = 0
                    return OSStatus(kAudioFileUnspecifiedError)
                }
            },
            nil,
            { client in
                let source = Unmanaged<Source>.fromOpaque(client).takeUnretainedValue()
                return (try? source.bytes.length()) ?? 0
            },
            nil,
            typeHint,
            &fileID
        )
        guard status == noErr, let fileID else { throw box.failure.withLock { $0 } ?? Failure.open(status) }
        audioFile = fileID

        var ext: ExtAudioFileRef?
        status = ExtAudioFileWrapAudioFileID(fileID, false, &ext)
        guard status == noErr, let ext else {
            AudioFileClose(fileID)
            throw Failure.open(status)
        }
        extFile = ext

        var fileFormat = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileDataFormat, &size, &fileFormat)
        guard status == noErr else { throw Failure.property(status) }
        fileQuality = Self.quality(of: fileFormat, in: fileID)

        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: fileFormat.mSampleRate,
                channels: AVAudioChannelCount(max(fileFormat.mChannelsPerFrame, 1)),
                interleaved: false
            )
        else { throw Failure.property(kAudioFormatUnsupportedDataFormatError) }
        processingFormat = format

        var clientFormat = format.streamDescription.pointee
        status = ExtAudioFileSetProperty(
            ext, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientFormat
        )
        guard status == noErr else { throw Failure.property(status) }

        var frames: Int64 = 0
        size = UInt32(MemoryLayout<Int64>.size)
        status = ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileLengthFrames, &size, &frames)
        guard status == noErr else { throw Failure.property(status) }
        lengthInFrames = frames
        box.furthestByte.store(0, ordering: .relaxed)
    }

    deinit {
        if let extFile { ExtAudioFileDispose(extFile) }
        if let audioFile { AudioFileClose(audioFile) }
    }

    private static func quality(of format: AudioStreamBasicDescription, in file: AudioFileID) -> AudioQuality? {
        let rate = format.mSampleRate.isFinite && format.mSampleRate > 0 ? Int(format.mSampleRate) : nil
        // Apple Lossless and FLAC keep the depth of the recording in their flags.
        let depth: Int? =
            switch format.mFormatFlags {
            case kAppleLosslessFormatFlag_16BitSourceData: 16
            case kAppleLosslessFormatFlag_20BitSourceData: 20
            case kAppleLosslessFormatFlag_24BitSourceData: 24
            case kAppleLosslessFormatFlag_32BitSourceData: 32
            default: nil
            }
        let codec: String
        switch format.mFormatID {
        case kAudioFormatFLAC: return AudioQuality(codec: "flac", isLossless: true, bitDepth: depth, sampleRate: rate)
        case kAudioFormatAppleLossless:
            return AudioQuality(codec: "alac", isLossless: true, bitDepth: depth, sampleRate: rate)
        case kAudioFormatLinearPCM:
            return AudioQuality(
                codec: "pcm", isLossless: true, bitDepth: Int(format.mBitsPerChannel), sampleRate: rate)
        case kAudioFormatMPEGLayer3: codec = "mp3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: codec = "aac"
        case kAudioFormatOpus: codec = "opus"
        default: return nil
        }
        var bitrate: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioFileGetProperty(file, kAudioFilePropertyBitRate, &size, &bitrate)
        return AudioQuality(
            codec: codec, isLossless: false, sampleRate: rate,
            bitrate: status == noErr && bitrate > 0 ? Int(bitrate) : nil)
    }

    /// Whether decoding read to the end of the file. Core Audio also stops, with no error, at damage it can't get
    /// past.
    var reachedEnd: Bool { source.furthestByte.load(ordering: .relaxed) >= ((try? source.bytes.length()) ?? 0) }

    /// Where the file's header says its audio data ends, in bytes, when it says.
    var declaredAudioEnd: Int64? {
        guard let audioFile else { return nil }
        var offset: Int64 = 0
        var count: UInt64 = 0
        var size = UInt32(MemoryLayout<Int64>.size)
        guard AudioFileGetProperty(audioFile, kAudioFilePropertyDataOffset, &size, &offset) == noErr else { return nil }
        size = UInt32(MemoryLayout<UInt64>.size)
        guard AudioFileGetProperty(audioFile, kAudioFilePropertyAudioDataByteCount, &size, &count) == noErr,
            count > 0, count < UInt64(Int64.max - max(0, offset))
        else { return nil }
        return offset + Int64(count)
    }

    /// Decodes up to `maxFrames`; returns nil at the end of the stream.
    public func read(maxFrames: AVAudioFrameCount = 8192) throws -> AVAudioPCMBuffer? {
        guard let extFile,
            let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: maxFrames)
        else { return nil }
        // ExtAudioFileRead sizes its output from the buffer list's byte counts, which follow
        // frameLength, so expose the whole capacity first.
        buffer.frameLength = maxFrames
        var frames = maxFrames
        let status = ExtAudioFileRead(extFile, &frames, buffer.mutableAudioBufferList)
        // A dropped download surfaces as itself, so the player can tell it from a damaged file.
        guard status == noErr else { throw source.failure.withLock { $0 } ?? Failure.read(status) }
        guard frames > 0 else { return nil }
        buffer.frameLength = frames
        position += AVAudioFramePosition(frames)
        return buffer
    }

    public func seek(to frame: AVAudioFramePosition) throws {
        guard let extFile else { return }
        let status = ExtAudioFileSeek(extFile, frame)
        guard status == noErr else { throw source.failure.withLock { $0 } ?? Failure.seek(status) }
        source.furthestByte.store(0, ordering: .relaxed)
        position = frame
    }

    /// Boxed so the C callbacks can reach the bytes through an unretained pointer.
    private final class Source: Sendable {
        let bytes: any ByteSource
        /// The byte source's last error, which Core Audio reduces to a generic status.
        let failure = Mutex<(any Error)?>(nil)
        /// How far reading has got since the decoder opened or last sought, which can both look ahead.
        let furthestByte = Atomic<Int64>(0)
        init(bytes: any ByteSource) { self.bytes = bytes }
    }
}

extension StreamDecoder {
    /// Core Audio file type for a Jellyfin container name ("flac", "m4a", "mp3", …); 0 if unknown.
    public static func typeHint(forContainer container: String?) -> AudioFileTypeID {
        switch container?.lowercased() {
        case "flac": kAudioFileFLACType
        case "m4a", "mp4", "alac", "m4b": kAudioFileM4AType
        case "mp3": kAudioFileMP3Type
        case "aac": kAudioFileAAC_ADTSType
        case "wav": kAudioFileWAVEType
        case "aiff", "aif": kAudioFileAIFFType
        case "caf": kAudioFileCAFType
        default: 0
        }
    }
}
