import Foundation
import SongbirdModels

/// Part of everything the listener has played, newest first. A server that keeps its history lists every play; one
/// that only knows when each song was last played lists each song once.
public struct RecentPlaysPage: Sendable {
    /// The two lists have different times for the same song, so their pages don't go together.
    public enum Kind: Sendable {
        /// Every play, from the server's history.
        case history
        /// Each song once, by its last play.
        case songs
    }

    public var plays: [RecentPlay]
    /// Where the next page starts; nil at the end.
    public var next: RecentPlaysCursor?
    public var kind: Kind

    public init(plays: [RecentPlay], next: RecentPlaysCursor?, kind: Kind) {
        self.plays = plays
        self.next = next
        self.kind = kind
    }
}

/// Where a page of plays starts. A list that is handed the other kind's mark starts at its top.
public enum RecentPlaysCursor: Hashable, Sendable {
    /// allstarr's own mark in its history.
    case history(String)
    /// How many of the library's played songs were read.
    case songs(Int)
}
