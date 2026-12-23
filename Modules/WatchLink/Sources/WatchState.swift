import Foundation

/// One song as the Watch shows it.
public struct WatchSong: Codable, Hashable, Sendable, Identifiable {
    /// The server's item id.
    public var id: String
    public var title: String
    public var artist: String
    public var album: String?
    /// The cover's address on the music server, handed back to the iPhone to fetch; nil without art.
    public var artwork: String?
    public var duration: TimeInterval?

    public init(
        id: String, title: String, artist: String, album: String? = nil, artwork: String? = nil,
        duration: TimeInterval? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.artwork = artwork
        self.duration = duration
    }
}

/// Where the playhead was at a moment and how fast it moves, so the Watch follows the song without a message
/// every second.
public struct WatchPlaybackAnchor: Codable, Hashable, Sendable {
    /// Seconds into the song, on the lyrics clock (route latency and the listener's timing nudge applied).
    public var position: TimeInterval
    public var date: Date
    /// 1 while audio plays, 0 while paused or buffering.
    public var rate: Double

    public init(position: TimeInterval, date: Date, rate: Double) {
        self.position = position.isFinite ? max(0, position) : 0
        self.date = date
        self.rate = rate.isFinite ? max(0, rate) : 0
    }

    /// The playhead at `date`; never earlier than the anchor, so a Watch clock running slightly behind the
    /// iPhone's doesn't move the lyrics backwards.
    public func position(at date: Date) -> TimeInterval {
        position + max(0, date.timeIntervalSince(self.date)) * rate
    }

    /// Whether `other` describes the same motion within `tolerance` seconds, so sending it changes nothing.
    public func matches(_ other: WatchPlaybackAnchor, tolerance: TimeInterval = 0.25) -> Bool {
        rate == other.rate && abs(position(at: other.date) - other.position) <= tolerance
    }

    /// The same playhead, stopped or moving from `date`: the Watch's immediate answer to its own play/pause tap.
    public func moving(_ playing: Bool, from date: Date) -> WatchPlaybackAnchor {
        WatchPlaybackAnchor(position: position(at: date), date: date, rate: playing ? 1 : 0)
    }

    /// When the playhead reaches `position`, or nil if it never will.
    public func date(reaching position: TimeInterval) -> Date? {
        guard rate > 0, position.isFinite else { return nil }
        return date.addingTimeInterval(max(0, position - self.position) / rate)
    }
}

/// Whether timed lyrics are ready for the playing song.
public enum WatchLyricsStatus: Codable, Hashable, Sendable {
    case loading
    case none
    /// Lyrics to fetch with `WatchRequest.lyrics`; the revision changes whenever they're replaced.
    case available(revision: String)
}

/// Why no music comes though the listener asked for it.
public enum WatchPlaybackTrouble: String, Codable, Hashable, Sendable {
    /// The song holds its place until the connection is back, or until the server has it.
    case waitingForConnection, waitingForServer
    /// It couldn't play, and the music stopped.
    case failed
}

public struct WatchNowPlaying: Codable, Hashable, Sendable {
    public var song: WatchSong
    /// This occurrence in the queue; the same song queued twice has two.
    public var entryID: UUID?
    /// The play/pause button: true while the listener wants audio, including while it loads.
    public var isPlaying: Bool
    public var anchor: WatchPlaybackAnchor
    /// Nil while unknown or when there's no server to save to.
    public var isSaved: Bool?
    public var lyrics: WatchLyricsStatus
    public var canGoNext: Bool
    /// The album, playlist or mix the queue came from.
    public var source: String?
    /// The speaker or TV playing, when it isn't the iPhone.
    public var device: String?
    /// Nil while all is well.
    public var trouble: WatchPlaybackTrouble?

    public init(
        song: WatchSong, entryID: UUID? = nil, isPlaying: Bool, anchor: WatchPlaybackAnchor, isSaved: Bool? = nil,
        lyrics: WatchLyricsStatus = .loading, canGoNext: Bool = true, source: String? = nil, device: String? = nil,
        trouble: WatchPlaybackTrouble? = nil
    ) {
        self.song = song
        self.entryID = entryID
        self.isPlaying = isPlaying
        self.anchor = anchor
        self.isSaved = isSaved
        self.lyrics = lyrics
        self.canGoNext = canGoNext
        self.source = source
        self.device = device
        self.trouble = trouble
    }

    /// Equal apart from when the anchor was taken, as long as it describes the same motion.
    public func isEquivalent(to other: WatchNowPlaying) -> Bool {
        var mine = self
        mine.anchor = other.anchor
        return mine == other && anchor.matches(other.anchor)
    }
}

/// One upcoming song.
public struct WatchQueueEntry: Codable, Hashable, Sendable, Identifiable {
    /// The queue occurrence, for jumping to it.
    public var id: UUID
    public var song: WatchSong

    public init(id: UUID, song: WatchSong) {
        self.id = id
        self.song = song
    }
}

/// Everything the Watch shows without asking: the iPhone publishes it whenever it changes.
public struct WatchPhoneState: Codable, Hashable, Sendable {
    public enum Account: String, Codable, Sendable {
        case ready
        case signedOut
    }

    public var account: Account
    /// Whose library and favorites these are; the Watch leaves the last account's pages when it changes.
    public var accountID: UUID?
    public var nowPlaying: WatchNowPlaying?
    /// The next songs, at most `WatchLink.upNextLimit`.
    public var upNext: [WatchQueueEntry]
    /// Every upcoming song, including those past `upNext`.
    public var upNextCount: Int
    /// When the iPhone made this state; the Watch keeps the newest one it has seen.
    public var sentAt: Date

    public init(
        account: Account, accountID: UUID? = nil, nowPlaying: WatchNowPlaying? = nil,
        upNext: [WatchQueueEntry] = [], upNextCount: Int? = nil, sentAt: Date = .now
    ) {
        self.account = account
        self.accountID = accountID
        self.nowPlaying = nowPlaying
        self.upNext = upNext
        self.upNextCount = upNextCount ?? upNext.count
        self.sentAt = sentAt
    }

    /// When everything the Watch knows of will have played, or nil when nothing plays or a song's length is unknown.
    /// Past it the Watch can't say that music plays unless the iPhone has said so again.
    public var knownMusicEnds: Date? {
        guard let nowPlaying, nowPlaying.isPlaying, let duration = nowPlaying.song.duration else { return nil }
        var rest = max(0, duration - nowPlaying.anchor.position)
        for entry in upNext {
            guard let duration = entry.song.duration else { return nil }
            rest += duration
        }
        return nowPlaying.anchor.date + rest
    }

    /// Whether `other` tells the Watch nothing new: equal apart from when each was made.
    public func isEquivalent(to other: WatchPhoneState) -> Bool {
        guard account == other.account, accountID == other.accountID, upNext == other.upNext,
            upNextCount == other.upNextCount
        else { return false }
        switch (nowPlaying, other.nowPlaying) {
        case (nil, nil): return true
        case (let mine?, let theirs?): return mine.isEquivalent(to: theirs)
        default: return false
        }
    }
}

/// Drops states that would tell the Watch nothing new, so the iPhone sends only on real changes.
public struct WatchStatePublisher: Sendable {
    private var sent: WatchPhoneState?

    public init() {}

    /// The encoded state to send, or nil when it matches the last one sent.
    public mutating func payload(for state: WatchPhoneState) throws -> Data? {
        if let sent, sent.isEquivalent(to: state) { return nil }
        let data = try WatchWire.encode(state)
        sent = state
        return data
    }

    /// Forgets what was sent, so the next state goes out: a newly paired Watch, or a send that failed.
    public mutating func reset() {
        sent = nil
    }
}
