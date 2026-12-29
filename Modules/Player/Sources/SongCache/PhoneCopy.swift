import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels

/// A song's copy on this iPhone, from a download or an earlier play, as its file holds it.
///
/// The server describes the files it has and the streams it sends. Of a streamed song it has neither once the song
/// plays from its copy here, and the song's quality and size were missing exactly where the file is closest.
public struct PhoneCopy: Equatable, Sendable {
    /// The sound the file holds; nil when it doesn't read as audio.
    public let sound: AudioQuality?
    /// The file's size.
    public let bytes: Int64

    public init(sound: AudioQuality?, bytes: Int64) {
        self.sound = sound
        self.bytes = bytes
    }

    /// Bits per second: the file's own word, or what its size and the song's length come to, as lossless files say none.
    public func bitrate(duration: TimeInterval?) -> Int? {
        if let bitrate = sound?.bitrate, bitrate > 0 { return bitrate }
        guard let duration, duration.isFinite, duration > 0, bytes > 0 else { return nil }
        return Int(Double(bytes) * 8 / duration)
    }

    /// The account's copy of a song, the download before one kept from listening, which is the order they play in.
    @MainActor
    public static func of(_ itemId: String, accountId: UUID) async -> PhoneCopy? {
        if case .file(let url, _, let container)? =
            await DownloadManager.shared.localSource(accountId: accountId, itemId: itemId)
        {
            return await read(url, container: container)
        }
        guard let file = await SongCache.shared.latestFile(accountId: accountId, itemId: itemId) else { return nil }
        return await read(file, container: SongCacheKey.container(of: file))
    }

    /// Reads the file off the main actor.
    static func read(_ file: URL, container: String?) async -> PhoneCopy? {
        await Task.detached(priority: .userInitiated) {
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { return nil }
            return PhoneCopy(
                sound: AudioFileCheck.quality(ofFileAt: file, container: container), bytes: Int64(size))
        }.value
    }
}
