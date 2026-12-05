import Foundation

/// How much room recently played songs may take on this iPhone.
public enum SongCacheLimit: String, CaseIterable, Sendable {
    case off
    case megabytes500 = "500MB"
    case gigabytes1 = "1GB"
    case gigabytes2 = "2GB"
    case gigabytes5 = "5GB"
    case gigabytes10 = "10GB"

    /// The UserDefaults key holding the chosen limit.
    public static let defaultsKey = "storage.songCacheLimit"
    /// The limit until the listener picks another.
    public static let standard = SongCacheLimit.gigabytes2

    /// The limit in bytes; Off keeps nothing.
    public var bytes: Int64 {
        switch self {
        case .off: 0
        case .megabytes500: 500_000_000
        case .gigabytes1: 1_000_000_000
        case .gigabytes2: 2_000_000_000
        case .gigabytes5: 5_000_000_000
        case .gigabytes10: 10_000_000_000
        }
    }

    /// The saved limit, or the standard one when nothing valid is saved.
    public static func saved(in defaults: UserDefaults = .standard) -> SongCacheLimit {
        defaults.string(forKey: defaultsKey).flatMap(SongCacheLimit.init(rawValue:)) ?? standard
    }
}

/// How much room downloaded covers may take on this iPhone.
public enum CoverCacheLimit: String, CaseIterable, Sendable {
    case megabytes150 = "150MB"
    case megabytes300 = "300MB"
    case megabytes500 = "500MB"
    case gigabytes1 = "1GB"

    /// The UserDefaults key holding the chosen limit.
    public static let defaultsKey = "storage.coverCacheLimit"
    /// The limit until the listener picks another.
    public static let standard = CoverCacheLimit.megabytes300

    /// The limit in bytes.
    public var bytes: Int64 {
        switch self {
        case .megabytes150: 150_000_000
        case .megabytes300: 300_000_000
        case .megabytes500: 500_000_000
        case .gigabytes1: 1_000_000_000
        }
    }

    /// A trim stops here, below the limit, so the next few covers don't start another one.
    public var trimmedBytes: Int64 { bytes * 4 / 5 }

    /// The saved limit, or the standard one when nothing valid is saved.
    public static func saved(in defaults: UserDefaults = .standard) -> CoverCacheLimit {
        defaults.string(forKey: defaultsKey).flatMap(CoverCacheLimit.init(rawValue:)) ?? standard
    }
}

/// Chooses what a size-limited cache removes: whatever was used longest ago.
public enum CacheEviction {
    /// One cached file's size and when it was last used.
    public struct Entry<ID: Hashable & Sendable>: Sendable {
        public let id: ID
        public let bytes: Int64
        public let lastUsed: Date

        public init(id: ID, bytes: Int64, lastUsed: Date) {
            self.id = id
            self.bytes = bytes
            self.lastUsed = lastUsed
        }
    }

    /// The entries to remove, oldest first, until everything left fits in `limit`.
    /// Kept entries still take up room but are never chosen.
    public static func victims<ID>(
        _ entries: [Entry<ID>], fittingIn limit: Int64, keeping kept: Set<ID> = []
    ) -> [ID] {
        var total = entries.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
        guard total > limit else { return [] }
        var removed: [ID] = []
        for entry in entries.sorted(by: { $0.lastUsed < $1.lastUsed }) where !kept.contains(entry.id) {
            guard total > limit else { break }
            removed.append(entry.id)
            total -= max(0, entry.bytes)
        }
        return removed
    }
}
