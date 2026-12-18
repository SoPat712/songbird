import Foundation
import SongbirdModels

enum DownloadsSettingsFormatting {
    static func bytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

/// This iPhone's storage as one bar: Songbird's parts, then other apps, then free space.
struct StorageBar: Equatable {
    struct Part: Equatable {
        let title: String
        let bytes: Int64
    }

    let parts: [Part]
    let freeBytes: Int64
    let capacityBytes: Int64

    var songbirdBytes: Int64 { parts.reduce(0) { $0 + max(0, $1.bytes) } }

    var otherBytes: Int64 { max(0, capacityBytes - max(0, freeBytes) - songbirdBytes) }

    /// The share of the bar `bytes` takes, from 0 to 1.
    func fraction(_ bytes: Int64) -> Double {
        guard capacityBytes > 0 else { return 0 }
        return min(1, max(0, Double(bytes) / Double(capacityBytes)))
    }

    var accessibilityValue: String {
        let parts = parts.map {
            String(
                localized: "\(DownloadsSettingsFormatting.bytes($0.bytes)) \($0.title)",
                comment: "Storage bar part: size and kind.")
        }
        return
            (parts + [
                String(localized: "\(DownloadsSettingsFormatting.bytes(otherBytes)) other apps"),
                String(localized: "\(DownloadsSettingsFormatting.bytes(freeBytes)) free"),
            ]).joined(separator: ", ")
    }
}

/// What Songbird holds besides the downloaded songs: its three caches, which Clear Cache empties, and what it
/// keeps for offline, which stays (downloaded songs' covers; the saved pages and downloaded songs' lyrics).
struct StorageUsage: Equatable {
    var songBytes: Int64 = 0
    var coverBytes: Int64 = 0
    var libraryBytes: Int64 = 0
    /// The covers kept with downloaded songs.
    var keptCoverBytes: Int64 = 0
    /// The pages saved for offline and the lyrics kept with downloaded songs.
    var savedPageBytes: Int64 = 0

    /// What Clear Cache frees.
    var cacheBytes: Int64 { songBytes + coverBytes + libraryBytes }
    /// What stays after Clear Cache, besides the downloaded songs themselves.
    var keptBytes: Int64 { keptCoverBytes + savedPageBytes }
    /// Every cover on the phone: the cache's and the kept ones.
    var allCoverBytes: Int64 { coverBytes + keptCoverBytes }
    /// The cached screens and the pages saved for offline.
    var allLibraryBytes: Int64 { libraryBytes + savedPageBytes }
}

enum StorageSettingsFormatting {
    static func limit(_ limit: SongCacheLimit) -> String {
        limit == .off
            ? String(localized: "Off", comment: "Song cache turned off.")
            : DownloadsSettingsFormatting.bytes(limit.bytes)
    }

    static func limit(_ limit: CoverCacheLimit) -> String {
        DownloadsSettingsFormatting.bytes(limit.bytes)
    }

    /// The Clear Cache confirmation, with what it frees.
    static func clearTitle(_ bytes: Int64) -> String {
        String(
            localized: "Clear \(DownloadsSettingsFormatting.bytes(bytes))?",
            comment: "Confirms clearing the song, cover and library caches.")
    }
}
