import AudioToolbox
import Foundation
import SongbirdModels

/// Checks, cheaply, that an audio file on this iPhone holds a whole song before it's kept or played:
/// its header and the last of its data are read, never the audio in between.
public enum AudioFileCheck {
    /// How long the file plays, as far as its bytes go, or nil when it doesn't read as audio. A FLAC
    /// that declares no length (as one written while streaming does) is measured by its last frames,
    /// and a file cut short of the audio its header declares counts only what's there.
    public static func playableDuration(ofFileAt url: URL, container: String?) -> TimeInterval? {
        guard let bytes = try? LocalFileBytes(url: url), let fileLength = try? bytes.length(), fileLength > 0 else {
            return nil
        }
        let hint = StreamDecoder.typeHint(forContainer: container)
        guard
            let decoder = (try? StreamDecoder(source: bytes, typeHint: hint))
                ?? (hint == 0 ? nil : try? StreamDecoder(source: bytes, typeHint: 0))
        else { return nil }
        let rate = decoder.processingFormat.sampleRate
        guard rate.isFinite, rate > 0 else { return nil }
        let declared = decoder.lengthInFrames > 0 ? Double(decoder.lengthInFrames) / rate : nil
        if (try? seekingBytes(from: bytes, offset: 0, count: 4)) == Array("fLaC".utf8),
            let index = try? FLACSeekIndex.parse(source: bytes, fileLength: fileLength),
            let end = try? index.lastFrameEnd(source: bytes)
        {
            let held = Double(end) / Double(index.sampleRate)
            return declared.map { min($0, held) } ?? held
        }
        guard let declared else { return nil }
        // Audio data the header promises but the file doesn't have was cut off.
        if let audioEnd = decoder.declaredAudioEnd, audioEnd > fileLength + 1024 {
            return declared * Double(fileLength) / Double(audioEnd)
        }
        return declared
    }

    /// The sound the file really holds, whatever the library or its name says, or nil when it doesn't read as audio.
    public static func quality(ofFileAt url: URL, container: String?) -> AudioQuality? {
        guard let bytes = try? LocalFileBytes(url: url) else { return nil }
        let hint = StreamDecoder.typeHint(forContainer: container)
        let decoder =
            (try? StreamDecoder(source: bytes, typeHint: hint))
            ?? (hint == 0 ? nil : try? StreamDecoder(source: bytes, typeHint: 0))
        return decoder?.fileQuality
    }

    /// Whether the file plays as the whole song: it reads as audio and, when the library knows the
    /// song's length, reaches within two seconds of it.
    public static func holdsWholeSong(_ url: URL, container: String?, duration: TimeInterval?) -> Bool {
        guard let playable = playableDuration(ofFileAt: url, container: container), playable > 0.5 else { return false }
        guard let duration, duration.isFinite, duration > 0 else { return true }
        return playable >= duration - 2
    }
}

/// A file's bytes, read as a decoder asks for them.
final class LocalFileBytes: ByteSource, @unchecked Sendable {
    private let handle: FileHandle
    private let byteCount: Int64
    private let lock = NSLock()

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        byteCount = Int64(try handle.seekToEnd())
    }

    deinit { try? handle.close() }

    func length() throws -> Int64 { byteCount }

    func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
        guard offset >= 0, count >= 0 else { throw SeekingFailure.invalidData }
        guard offset < byteCount, count > 0 else { return 0 }
        return try lock.withLock {
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: count) ?? Data()
            data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
            return data.count
        }
    }
}
