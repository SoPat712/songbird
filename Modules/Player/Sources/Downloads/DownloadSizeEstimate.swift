import Foundation
import ServerKit
import SongbirdModels

/// What a download is expected to take on the phone, worked out before anything is fetched: a song's length times
/// the bitrate it comes at. A converted quality is made at a steady bitrate, so its estimate is close; an original
/// file's is as good as the bitrate the server reported for it.
///
/// The numbers are plain so each screen words them itself.
public struct DownloadSizeEstimate: Equatable, Sendable {
    /// Estimated bytes of the songs that could be counted.
    public var bytes: Int64
    /// Songs left out of `bytes`: their length isn't known, or, for a library's own files, their size.
    public var uncountedTracks: Int

    public init(bytes: Int64, uncountedTracks: Int = 0) {
        self.bytes = bytes
        self.uncountedTracks = uncountedTracks
    }

    /// The bitrate assumed for an original file whose own isn't known, in bits per second: about what a CD-quality
    /// FLAC runs at, so an unknown file is counted as a large one rather than a small one.
    public static let assumedOriginalBitrate = 900_000

    /// The length a song is taken to have where nothing says how long the listener's own run: three and a half
    /// minutes.
    public static let typicalSongDuration: TimeInterval = 210

    /// About what one song takes at `quality`, for the list of qualities to choose from.
    /// A song of the library's average length, or `typicalSongDuration`, at
    /// that quality's bitrate on this server; for the files as they are, the library's average file, or a song
    /// of that length at `assumedOriginalBitrate`.
    public static func perSong(
        quality: DownloadQuality, capabilities: AllstarrCapabilities?, library: AllstarrLibrarySize? = nil
    ) -> Int64 {
        let average = library.flatMap {
            $0.tracks > 0 && $0.durationMs > 0 ? Double($0.durationMs) / 1_000 / Double($0.tracks) : nil
        }
        let duration = average ?? typicalSongDuration
        if let bitrate = quality.bitrate(for: capabilities) { return byteCount(duration: duration, bitrate: bitrate) }
        if let library, library.sizedTracks > 0, library.bytes > 0 { return library.bytes / Int64(library.sizedTracks) }
        return byteCount(duration: duration, bitrate: assumedOriginalBitrate)
    }

    /// Bytes of audio lasting `duration` seconds at `bitrate` bits per second.
    public static func byteCount(duration: TimeInterval, bitrate: Int) -> Int64 {
        guard duration.isFinite, duration > 0, bitrate > 0 else { return 0 }
        return Int64((duration * Double(bitrate) / 8).rounded())
    }

    /// What `tracks` take at `quality`. A song listed twice is one file and counts once. At a converted quality
    /// every song comes at that quality's bitrate; an original comes at its own, or at `assumedOriginalBitrate`
    /// when the song doesn't say.
    public static func estimate(for tracks: [PlayableTrack], quality: DownloadQuality) -> DownloadSizeEstimate {
        estimate(for: tracks, bitrate: quality.bitrate)
    }

    /// The same on an account whose server last announced `capabilities`: a server that doesn't convert downloads
    /// itself makes its smaller copies at other bitrates (`DownloadQuality.bitrate(for:)`).
    public static func estimate(
        for tracks: [PlayableTrack], quality: DownloadQuality, capabilities: AllstarrCapabilities?
    ) -> DownloadSizeEstimate {
        estimate(for: tracks, bitrate: quality.bitrate(for: capabilities))
    }

    private static func estimate(for tracks: [PlayableTrack], bitrate: Int?) -> DownloadSizeEstimate {
        var estimate = DownloadSizeEstimate(bytes: 0)
        var seen: Set<String> = []
        for track in tracks where seen.insert(track.id).inserted {
            guard let duration = track.duration, duration.isFinite, duration > 0 else {
                estimate.uncountedTracks += 1
                continue
            }
            let own = track.bitrate.flatMap { $0 > 0 ? $0 : nil }
            estimate.bytes += byteCount(duration: duration, bitrate: bitrate ?? own ?? assumedOriginalBitrate)
        }
        return estimate
    }

    /// What the listener's whole library takes at `quality`, from the server's totals: its playing time at a
    /// converted quality's bitrate, or the files' own sizes for originals, where the songs the media server gives
    /// no size for are left out.
    public static func estimate(for library: AllstarrLibrarySize, quality: DownloadQuality) -> DownloadSizeEstimate {
        guard let bitrate = quality.bitrate else {
            return DownloadSizeEstimate(
                bytes: max(0, library.bytes), uncountedTracks: max(0, library.tracks - library.sizedTracks)
            )
        }
        return DownloadSizeEstimate(bytes: byteCount(duration: Double(library.durationMs) / 1_000, bitrate: bitrate))
    }
}
