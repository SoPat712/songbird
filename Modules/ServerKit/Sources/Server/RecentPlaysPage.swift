import Foundation
import SongbirdModels

/// Part of everything the listener has played, newest first. A server that keeps its history lists every play; one
/// that only knows when each song was last played lists each song once.
public struct RecentPlaysPage: Sendable {
    public var plays: [RecentPlay]
    /// Where the next page starts; nil at the end.
    public var next: RecentPlaysCursor?

    public init(plays: [RecentPlay], next: RecentPlaysCursor?) {
        self.plays = plays
        self.next = next
    }
}

/// Where a page of plays starts.
public enum RecentPlaysCursor: Hashable, Sendable {
    /// allstarr's own mark in its history.
    case history(String)
    /// How many of the library's played songs were read.
    case songs(Int)
}
