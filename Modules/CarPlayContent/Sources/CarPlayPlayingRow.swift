import Foundation
import PlaybackEngine

/// What a car list row plays, so the row of whatever is playing can show the playing indicator.
public enum CarPlayItemKey: Hashable, Sendable {
    /// A song, by its server id.
    case song(String)
    /// An album, playlist, mix or artist, matched against the queue's context.
    case collection(QueueContext.Kind, String)
}

/// The fields the playing indicator follows: the current song and the collection it plays from.
public struct CarPlayNowPlaying: Equatable, Sendable {
    public var trackID: String?
    public var context: QueueContext?

    public init(trackID: String?, context: QueueContext?) {
        self.trackID = trackID
        self.context = context
    }
}

public enum CarPlayPlayingRow {
    public static func matches(_ key: CarPlayItemKey, _ nowPlaying: CarPlayNowPlaying) -> Bool {
        switch key {
        case .song(let id):
            nowPlaying.trackID == id
        case .collection(let kind, let id):
            nowPlaying.trackID != nil && nowPlaying.context?.kind == kind && nowPlaying.context?.id == id
        }
    }

    /// The one row in a section that shows the indicator: the first that matches, so a song listed twice
    /// marks only once. Rows without a key (More…) never match.
    public static func index(in keys: [CarPlayItemKey?], nowPlaying: CarPlayNowPlaying) -> Int? {
        guard nowPlaying.trackID != nil else { return nil }
        return keys.firstIndex { $0.map { matches($0, nowPlaying) } == true }
    }
}
