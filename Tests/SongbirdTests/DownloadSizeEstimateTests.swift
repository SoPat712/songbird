import Foundation
import ServerKit
import SongbirdModels
import Testing

@testable import Player

struct DownloadSizeEstimateTests {
    private func song(_ id: String, minutes: Double?, bitrate: Int? = nil) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist", duration: minutes.map { $0 * 60 }, bitrate: bitrate)
    }

    @Test func aConvertedQualityIsLengthTimesItsBitrate() {
        // Ten minutes in all. The songs' own bitrates don't matter once the server converts them.
        let songs = [song("a", minutes: 4, bitrate: 2_800_000), song("b", minutes: 6)]
        #expect(DownloadSizeEstimate.estimate(for: songs, quality: .high) == DownloadSizeEstimate(bytes: 19_200_000))
        #expect(DownloadSizeEstimate.estimate(for: songs, quality: .normal) == DownloadSizeEstimate(bytes: 12_000_000))
        #expect(DownloadSizeEstimate.estimate(for: songs, quality: .small) == DownloadSizeEstimate(bytes: 7_200_000))
        #expect(DownloadSizeEstimate.estimate(for: songs, quality: .smallest) == DownloadSizeEstimate(bytes: 4_800_000))
    }

    @Test func anOriginalIsCountedAtItsOwnBitrateOrTheAssumedOne() {
        let known = song("known", minutes: 5, bitrate: 320_000)
        let unknown = song("unknown", minutes: 5)
        let zero = song("zero", minutes: 5, bitrate: 0)
        #expect(DownloadSizeEstimate.estimate(for: [known], quality: .original).bytes == 12_000_000)
        #expect(DownloadSizeEstimate.assumedOriginalBitrate == 900_000)
        #expect(DownloadSizeEstimate.estimate(for: [unknown], quality: .original).bytes == 33_750_000)
        #expect(DownloadSizeEstimate.estimate(for: [zero], quality: .original).bytes == 33_750_000)
        #expect(
            DownloadSizeEstimate.estimate(for: [known, unknown, zero], quality: .original)
                == DownloadSizeEstimate(bytes: 79_500_000))
    }

    @Test func songsWithoutALengthAreLeftOutAndCounted() {
        let songs = [
            song("timed", minutes: 3), song("untimed", minutes: nil), song("empty", minutes: 0),
            // The same song twice in a playlist is one file.
            song("timed", minutes: 3),
        ]
        #expect(
            DownloadSizeEstimate.estimate(for: songs, quality: .small)
                == DownloadSizeEstimate(bytes: 2_160_000, uncountedTracks: 2))
        #expect(DownloadSizeEstimate.estimate(for: [], quality: .original) == DownloadSizeEstimate(bytes: 0))
        #expect(DownloadSizeEstimate.byteCount(duration: .infinity, bitrate: 96_000) == 0)
        #expect(DownloadSizeEstimate.byteCount(duration: 60, bitrate: 0) == 0)
    }

    @Test func aLibraryIsItsPlayingTimeConvertedOrItsFilesAsTheyAre() {
        // 800 hours of music in 12,000 songs, ten of which the media server gives no size for.
        let library = AllstarrLibrarySize(
            tracks: 12_000, durationMs: 2_880_000_000, bytes: 310_000_000_000, sizedTracks: 11_990
        )
        #expect(
            DownloadSizeEstimate.estimate(for: library, quality: .original)
                == DownloadSizeEstimate(bytes: 310_000_000_000, uncountedTracks: 10))
        #expect(
            DownloadSizeEstimate.estimate(for: library, quality: .high) == DownloadSizeEstimate(bytes: 92_160_000_000))
        #expect(
            DownloadSizeEstimate.estimate(for: library, quality: .smallest)
                == DownloadSizeEstimate(bytes: 23_040_000_000))
    }

    /// Under each quality in Downloads settings: about what one song takes.
    @Test func oneSongAtAQualityIsAnAverageSongOfTheLibrary() throws {
        // 100 songs in 400 minutes: four minutes a song. 3 GB over the 100 files that have a size: 30 MB a file.
        let library = AllstarrLibrarySize(tracks: 100, durationMs: 400 * 60_000, bytes: 3_000_000_000, sizedTracks: 100)
        let high = try #require(DownloadQuality.high.bitrate(for: nil))
        #expect(
            DownloadSizeEstimate.perSong(quality: .high, capabilities: nil, library: library) == Int64(240 * high / 8))
        #expect(DownloadSizeEstimate.perSong(quality: .original, capabilities: nil, library: library) == 30_000_000)
        // No file sizes: a song of the library's length at the bitrate assumed for an original.
        let unsized = AllstarrLibrarySize(tracks: 100, durationMs: 400 * 60_000, bytes: 0, sizedTracks: 0)
        #expect(DownloadSizeEstimate.perSong(quality: .original, capabilities: nil, library: unsized) == 27_000_000)
        // Nothing known of the library: three and a half minutes.
        #expect(DownloadSizeEstimate.perSong(quality: .high, capabilities: nil) == Int64(210 * high / 8))
        #expect(DownloadSizeEstimate.perSong(quality: .original, capabilities: nil) == 23_625_000)
    }
}
