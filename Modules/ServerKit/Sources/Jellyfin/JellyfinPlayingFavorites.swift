import Foundation

/// Favorite changes made to a song while it plays, to be sent again when it stops.
///
/// Jellyfin saves a finished play with the user data it read when the song started, favorite flag included, so a
/// star given during a song is gone the moment the song ends. It happens on a plain Jellyfin: start, star, stop, and
/// the song is no favorite. Whoever reports the plays asks here once a stop report has been answered, which is when
/// Jellyfin has saved the play, and sends again what it is given.
///
/// Songbird may be closed before the song stops, as iOS does to a paused app without a word. Jellyfin then ends the
/// play by itself or with the next one, and the star is gone all the same. So a change is kept on the phone until its
/// play has ended, and the next launch ends that play and sends the change (`interrupted`).
public actor JellyfinPlayingFavorites {
    public static let shared = JellyfinPlayingFavorites(defaults: .standard)

    static let storageKey = "jellyfinPlayingFavorites"

    /// A listener's song. The server's address isn't part of it: that changes on leaving home, during a song too.
    public struct Key: Hashable, Codable, Sendable {
        let userId: String
        let itemId: String

        public init(userId: String, itemId: String) {
            self.userId = userId
            self.itemId = itemId
        }
    }

    /// What the listener last did with the song's star.
    public enum Change: String, Codable, Sendable {
        case added, removed

        public var isFavorite: Bool { self == .added }
    }

    /// A play the server has heard of, but not the end of.
    public struct Play: Codable, Equatable, Sendable {
        public let session: String
        public internal(set) var position: TimeInterval
        public internal(set) var heardAt: Date
    }

    /// A change whose play was cut off with the app.
    public struct Interrupted: Equatable, Sendable {
        public let key: Key
        public let change: Change
        public let plays: [Play]

        public var itemId: String { key.itemId }
    }

    private struct Song: Codable {
        var plays: [Play] = []
        var change: Change?
    }

    private struct Saved: Codable {
        let key: Key
        let song: Song
    }

    private let defaults: UserDefaults?
    private var songs: [Key: Song] = [:]
    /// Songs with a change from before this launch.
    private var cutOff: [Key: Song] = [:]

    /// - Parameter defaults: Where changes outlast the app, or nil to keep them in memory.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        guard let data = defaults?.data(forKey: Self.storageKey),
            let saved = try? JSONDecoder().decode([Saved].self, from: data)
        else { return }
        cutOff = Dictionary(saved.map { ($0.key, $0.song) }, uniquingKeysWith: { $1 })
    }

    /// Notes a play that has started or is still going on.
    public func reported(_ key: Key, session: String, position: TimeInterval, at date: Date = .now) {
        // A report from before this launch, sent late: its song is waiting in `cutOff` already.
        if cutOff[key]?.plays.contains(where: { $0.session == session }) == true { return }
        let play = Play(session: session, position: position, heardAt: date)
        var song = songs[key] ?? Song()
        if let index = song.plays.firstIndex(where: { $0.session == session }) {
            song.plays[index] = play
        } else {
            song.plays.append(play)
        }
        songs[key] = song
        if song.change != nil { save() }
    }

    /// Notes a favorite written while its song plays. One written at any other time needs nothing.
    func favoriteChanged(_ isFavorite: Bool, for key: Key) {
        guard songs[key] != nil || cutOff[key] != nil else { return }
        let change = isFavorite ? Change.added : .removed
        songs[key]?.change = change
        cutOff[key]?.change = change
        save()
    }

    /// The change to send again now that a play of the song has been saved, if there was one during the play. It is
    /// given for each play of the song that stops, until none is left.
    public func stopped(_ key: Key, session: String) -> Change? {
        if let change = Self.end(session, of: key, in: &cutOff) ?? Self.end(session, of: key, in: &songs) {
            save()
            return change
        }
        return nil
    }

    private static func end(_ session: String, of key: Key, in songs: inout [Key: Song]) -> Change? {
        guard var song = songs[key], let index = song.plays.firstIndex(where: { $0.session == session }) else {
            return nil
        }
        song.plays.remove(at: index)
        songs[key] = song.plays.isEmpty ? nil : song
        return song.change
    }

    /// The listener's changes whose plays were cut off with the app, except those whose stop is still on its way.
    public func interrupted(userId: String, stopping sessions: Set<String> = []) -> [Interrupted] {
        cutOff.compactMap { key, song in
            guard key.userId == userId, let change = song.change,
                !song.plays.contains(where: { sessions.contains($0.session) })
            else { return nil }
            return Interrupted(key: key, change: change, plays: song.plays)
        }
    }

    /// Forgets a cut off play's change once it has been sent.
    public func settled(_ key: Key) {
        guard cutOff.removeValue(forKey: key) != nil else { return }
        save()
    }

    private func save() {
        guard let defaults else { return }
        let changed = (Array(cutOff) + Array(songs)).filter { $0.value.change != nil }
        guard !changed.isEmpty else { return defaults.removeObject(forKey: Self.storageKey) }
        // The later entry wins on reading: a play of this launch knows more than one cut off before it.
        let saved = changed.map { Saved(key: $0.key, song: $0.value) }
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.storageKey) }
    }
}
