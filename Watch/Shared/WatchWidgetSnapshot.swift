import Foundation

/// What the Watch app tells its Smart Stack card: the song the iPhone is playing and whether it's playing. Kept in
/// the Watch's own app group, written only when either changes.
struct WatchWidgetSnapshot: Codable, Equatable, Sendable {
    static let appGroup = "group.me.joshpatra.songbird.watch"
    static let nowPlayingKind = "me.joshpatra.songbird.watch.nowPlaying"
    static let launcherKind = "me.joshpatra.songbird.watch.launcher"
    private static let fileName = "now-playing.json"

    var title: String?
    var artist: String?
    var isPlaying = false
    /// When all the music the Watch knew of has played.
    var ends: Date?

    /// The same card, unless the music ends more than a minute sooner or later.
    func matches(_ other: Self) -> Bool {
        guard title == other.title, artist == other.artist, isPlaying == other.isPlaying else { return false }
        guard let ends, let otherEnds = other.ends else { return ends == other.ends }
        return abs(ends.timeIntervalSince(otherEnds)) <= 60
    }

    func asOf(_ date: Date) -> Self {
        var snapshot = self
        if let ends, ends <= date { snapshot.isPlaying = false }
        return snapshot
    }

    static func read() -> WatchWidgetSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WatchWidgetSnapshot.self, from: data)
    }

    func write() throws {
        guard let url = Self.fileURL else { return }
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    private static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?.appendingPathComponent(
            fileName)
    }
}
