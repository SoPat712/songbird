import Foundation

/// Text sent to the Lock Screen's lyric: the whole state must stay within ActivityKit's 4 KB, so a line, a title or an
/// artist is trimmed and kept to a length.
public enum LyricsActivityText {
    public static let longest = 160
    /// What stands for an instrumental break, as the line or as the one after it.
    public static let breakMark = "• • •"

    /// Nil for nothing to show (missing, empty or only spaces).
    public static func clipped(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count > longest else { return trimmed }
        return String(trimmed.prefix(longest - 1)) + "…"
    }
}

/// Where the Lock Screen's lyric keeps its cover and its log: the shared container's Library/Caches. The widget reads
/// the cover from there, and `devicectl` can copy both off the phone to check them (it can't reach the container's
/// top level, where the widgets' own snapshot lives).
public enum LyricsActivityFiles {
    public static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID)?
            .appending(path: "Library/Caches/LyricsActivity", directoryHint: .isDirectory)
    }

    /// A cover the app wrote, by the name it sent in the state; nil for any other name.
    public static func cover(named name: String?) -> URL? {
        guard let name, name.hasPrefix("cover-"), name.hasSuffix(".jpg"), !name.contains("/") else { return nil }
        return folder?.appending(path: name, directoryHint: .notDirectory)
    }

    /// A cover's file name for a song: letters and digits of its id only.
    public static func coverName(for songID: String) -> String {
        "cover-" + String(songID.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(64)) + ".jpg"
    }

    /// The log's longest size; past it the older half goes.
    static let logLimit = 256 * 1024
    private static let lock = NSLock()

    /// One line to `lyrics-activity.log`, from the app or the widget, never with the lyrics' words: what was sent,
    /// what was drawn, and what failed, to read after something looked wrong on the phone. Only in test builds: nobody
    /// reads it in the App Store's, and it would be written with every line sung.
    public static func log(_ line: String, from origin: String) {
        #if DEBUG
        guard let folder else { return }
        let stamp = ISO8601DateFormatter.string(
            from: .now, timeZone: .current, formatOptions: [.withFullTime, .withFractionalSeconds])
        guard let data = "\(stamp) \(origin) \(line)\n".data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        let url = folder.appending(path: "lyrics-activity.log", directoryHint: .notDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            if size > UInt64(logLimit), let old = try? Data(contentsOf: url) {
                try? handle.truncate(atOffset: 0)
                try? handle.write(contentsOf: old.suffix(logLimit / 2) + data)
            } else {
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        #endif
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

/// The playing song's lyric on the Lock Screen and in the Dynamic Island. One activity follows a
/// whole listening session: iOS lets an app start one only while the app is open, so it changes with each song
/// instead of ending and starting again.
public struct LyricsActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var songID: String
        public var title: String
        public var artist: String
        /// The line being sung. Nil in an intro or a break (`isBreak`, with `next` to come) and for a song without
        /// timed lyrics, which shows the song itself.
        public var line: String?
        public var next: String?
        /// The line in the listener's language, while lyrics are translated.
        public var translation: String?
        public var isBreak: Bool
        public var isPlaying: Bool
        /// The cover's file in `LyricsActivityFiles.folder`, once the app has written it.
        public var coverFile: String?

        public init(
            songID: String, title: String, artist: String, line: String? = nil, next: String? = nil,
            translation: String? = nil, isBreak: Bool = false, isPlaying: Bool, coverFile: String? = nil
        ) {
            self.songID = songID
            self.title = LyricsActivityText.clipped(title) ?? ""
            self.artist = LyricsActivityText.clipped(artist) ?? ""
            self.line = LyricsActivityText.clipped(line)
            self.next = LyricsActivityText.clipped(next)
            self.translation = LyricsActivityText.clipped(translation)
            self.isBreak = isBreak
            self.isPlaying = isPlaying
            self.coverFile = coverFile
        }

        /// Whether there's a line, or a break before one, to show; otherwise the song itself shows.
        public var hasLyrics: Bool { line != nil || isBreak }
    }

    public init() {}
}
#endif
