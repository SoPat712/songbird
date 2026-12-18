import Foundation
import SongbirdModels
import Testing

struct StorageFormattingTests {
    @Test func barSplitsTheDeviceIntoSongbirdOtherAppsAndFreeSpace() {
        let bar = StorageBar(
            parts: [
                StorageBar.Part(title: "Downloads", bytes: 12_000_000_000),
                StorageBar.Part(title: "Song cache", bytes: 2_000_000_000),
                StorageBar.Part(title: "Covers", bytes: -5),
            ],
            freeBytes: 86_000_000_000, capacityBytes: 128_000_000_000
        )
        #expect(bar.songbirdBytes == 14_000_000_000)
        #expect(bar.otherBytes == 28_000_000_000)
        #expect(bar.fraction(32_000_000_000) == 0.25)
        #expect(bar.fraction(500_000_000_000) == 1)
        #expect(StorageBar(parts: [], freeBytes: 0, capacityBytes: 0).fraction(10) == 0)
        // Free space the system reports above capacity never makes other apps negative.
        #expect(StorageBar(parts: [], freeBytes: 200, capacityBytes: 100).otherBytes == 0)
        let spoken = StorageBar(
            parts: Array(bar.parts.prefix(2)), freeBytes: bar.freeBytes, capacityBytes: bar.capacityBytes)
        #expect(spaced(spoken.accessibilityValue) == "12 GB Downloads, 2 GB Song cache, 28 GB other apps, 86 GB free")
    }

    @Test func limitsReadLikeTheirSizes() {
        #expect(
            SongCacheLimit.allCases.map { spaced(StorageSettingsFormatting.limit($0)) }
                == ["Off", "500 MB", "1 GB", "2 GB", "5 GB", "10 GB"])
        #expect(
            CoverCacheLimit.allCases.map { spaced(StorageSettingsFormatting.limit($0)) }
                == ["150 MB", "300 MB", "500 MB", "1 GB"])
    }

    @Test func clearingConfirmsWithTheTotal() {
        let usage = StorageUsage(songBytes: 1_200_000_000, coverBytes: 190_000_000, libraryBytes: 10_000_000)
        #expect(usage.cacheBytes == 1_400_000_000)
        #expect(spaced(StorageSettingsFormatting.clearTitle(usage.cacheBytes)) == "Clear 1.4 GB?")
    }

    @Test func whatIsKeptForOfflineIsCountedButNotCleared() {
        let usage = StorageUsage(
            songBytes: 1_200_000_000, coverBytes: 190_000_000, libraryBytes: 10_000_000,
            keptCoverBytes: 40_000_000, savedPageBytes: 6_000_000
        )
        #expect(usage.cacheBytes == 1_400_000_000)
        #expect(usage.keptBytes == 46_000_000)
        #expect(usage.allCoverBytes == 230_000_000)
        #expect(usage.allLibraryBytes == 16_000_000)
    }

    /// Formatters may use no-break spaces; the copy is compared as plain text.
    private func spaced(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }
}
