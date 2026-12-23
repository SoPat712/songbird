import Foundation

/// An album, playlist or artist the Watch can open or play.
public struct WatchCollection: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case album, playlist, artist
    }

    public var kind: Kind
    public var id: String
    public var title: String

    public init(kind: Kind, id: String, title: String) {
        self.kind = kind
        self.id = id
        self.title = title
    }
}

/// Something the Watch asks the player to do.
public enum WatchCommand: Codable, Hashable, Sendable {
    /// What the button said, not a toggle: the Watch can still show a song as playing after Songbird on the iPhone was
    /// ended, and pausing it there would have started it.
    case setPlaying(Bool)
    /// Skips the queue entry the Watch shows, or whichever plays when it names none. A song that ended by itself just
    /// as the button was pressed took the next one, which nobody had heard, with it.
    case next(from: UUID?)
    case previous
    case seek(to: TimeInterval, songID: String)
    /// Plays an upcoming queue entry.
    case jump(to: UUID)
    case setSaved(Bool, songID: String)
    /// Plays an album or playlist from the song at `index` in the Watch's list, checked against `songID`; with
    /// no index it starts at the top, or anywhere when shuffling.
    case play(WatchCollection, index: Int?, songID: String?, shuffle: Bool)
}

extension WatchCommand {
    /// The song a `play` starts from: the Watch's row when it still holds that song (the list may have changed
    /// since the Watch loaded it), otherwise wherever that song is now; nil when there's no row to start from.
    public static func startIndex(_ index: Int?, songID: String?, in ids: [String]) -> Int? {
        if let index, ids.indices.contains(index), songID == nil || ids[index] == songID { return index }
        return songID.flatMap { ids.firstIndex(of: $0) }
    }
}

/// One message from the Watch; the iPhone answers each with a `WatchReply`.
public enum WatchRequest: Codable, Hashable, Sendable {
    /// The latest state, when the Watch opens or its copy may be stale.
    case state
    /// Answered with the state as it stands after the command.
    case command(WatchCommand)
    case browse(WatchBrowseRequest)
    /// The playing song's lyrics.
    case lyrics(songID: String)
    /// A cover, as a JPEG at most `pixels` on its longer side.
    case artwork(url: String, pixels: Int)
}

/// Why the iPhone couldn't answer.
public enum WatchFailure: String, Codable, Hashable, Sendable, Error {
    /// No account on the iPhone.
    case signedOut
    /// The music server can't be reached.
    case offline
    /// The server no longer takes the account's sign-in.
    case signInExpired
    /// The server is too old for Songbird.
    case serverTooOld
    /// Songbird on the iPhone isn't ready, or the Watch can't reach the iPhone.
    case unavailable
    /// The album, playlist, song or cover is gone.
    case notFound
    /// The request couldn't be read, or names something the iPhone can't do.
    case invalid
}

public enum WatchReply: Codable, Hashable, Sendable {
    case state(WatchPhoneState)
    case page(WatchBrowsePage)
    case lyrics(WatchLyrics)
    /// The song's lyrics are still loading; the state's lyrics status changes when they arrive.
    case lyricsLoading
    case noLyrics
    case artwork(Data)
    case failed(WatchFailure)
}
