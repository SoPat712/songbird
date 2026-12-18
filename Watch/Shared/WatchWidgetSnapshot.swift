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
