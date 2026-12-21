import Foundation
import SongbirdModels

/// The field used to order the occurrences in a playlist.
public enum PlaylistSortOption: String, CaseIterable, Codable, Hashable, Sendable {
    /// The order supplied by the playlist.
    case playlistOrder
    /// Song title, using localized numeric comparison.
    case title
    /// Song artist, using localized numeric comparison.
    case artist
    /// Album title, with missing albums before known albums.
    case album
    /// Date added, oldest first and missing dates before known dates; equal dates in playlist order.
    case dateAdded
    /// Song duration, shortest first and missing durations before known durations.
    case duration
}

/// A persisted playlist display order, independent of the server's playlist order.
public struct PlaylistSortPreference: Codable, Equatable, Sendable {
    /// The field used for ordering.
    public var option: PlaylistSortOption
    /// Whether to reverse the field's comparison while preserving the order of ties.
    public var isReversed: Bool

    /// Creates a preference that defaults to the server's playlist order.
    public init(option: PlaylistSortOption = .playlistOrder, isReversed: Bool = false) {
        self.option = option
        self.isReversed = isReversed
    }

    /// Whether this preference displays the original playlist order.
    public var isDefault: Bool { option == .playlistOrder && !isReversed }

    /// Returns the preference key scoped to one account and playlist.
    public static func settingKey(accountID: UUID, playlistID: String) -> String {
        "playlistSort.\(accountID.uuidString).\(playlistID)"
    }

    /// Orders occurrences without changing the relative order of equal field values.
    /// Missing and nonfinite numeric values precede known values in ascending order.
    ///
    /// By date added, entries with the same date follow their place in the playlist in the direction of the sort:
    /// the date is the day the song's file joined the library, which whole imports share to the second, and a
    /// playlist grows at its end. Newest first, the later of two such songs comes first (two
    /// songs added one after the other showed up flipped).
    public func orderedEntries(
        _ entries: [PlaylistDetail.Entry],
        dateAddedByEntryID: [String: Date] = [:]
    ) -> [PlaylistDetail.Entry] {
        guard option != .playlistOrder else {
            return isReversed ? Array(entries.reversed()) : entries
        }

        return entries.enumerated().sorted { lhs, rhs in
            let comparison = compare(lhs.element, rhs.element, dateAddedByEntryID: dateAddedByEntryID)
            if comparison == .orderedSame {
                return option == .dateAdded && isReversed ? lhs.offset > rhs.offset : lhs.offset < rhs.offset
            }
            return comparison == (isReversed ? .orderedDescending : .orderedAscending)
        }.map(\.element)
    }

    private func compare(
        _ lhs: PlaylistDetail.Entry,
        _ rhs: PlaylistDetail.Entry,
        dateAddedByEntryID: [String: Date]
    ) -> ComparisonResult {
        switch option {
        case .playlistOrder:
            return .orderedSame
        case .title:
            return lhs.song.track.title.localizedStandardCompare(rhs.song.track.title)
        case .artist:
            return lhs.song.track.artist.localizedStandardCompare(rhs.song.track.artist)
        case .album:
            return compareOptional(lhs.song.track.album, rhs.song.track.album) {
                $0.localizedStandardCompare($1)
            }
        case .dateAdded:
            return compareNumbers(
                dateAddedByEntryID[lhs.id]?.timeIntervalSinceReferenceDate,
                dateAddedByEntryID[rhs.id]?.timeIntervalSinceReferenceDate
            )
        case .duration:
            return compareNumbers(lhs.song.track.duration, rhs.song.track.duration)
        }
    }

    private func compareNumbers(_ lhs: Double?, _ rhs: Double?) -> ComparisonResult {
        let left = lhs.flatMap { $0.isFinite ? $0 : nil }
        let right = rhs.flatMap { $0.isFinite ? $0 : nil }
        return compareOptional(left, right) { left, right in
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
            return .orderedSame
        }
    }

    private func compareOptional<Value>(
        _ lhs: Value?,
        _ rhs: Value?,
        compare: (Value, Value) -> ComparisonResult
    ) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): .orderedSame
        case (nil, _): .orderedAscending
        case (_, nil): .orderedDescending
        case (let left?, let right?): compare(left, right)
        }
    }
}

/// Accumulates overlapping playlist pages while preserving distinct song occurrences.
///
/// Where the server gives every copy of a song the same id, the copies are numbered in the order they are added
/// (`PlaylistCopies`), so pages belong in here in playlist order.
public struct PlaylistEntryCollection: Sendable {
    /// The first payload for each occurrence, in first-seen playlist order.
    public private(set) var entries: [PlaylistDetail.Entry]
    /// The first known date for each retained occurrence.
    public private(set) var dateAddedByEntryID: [String: Date]

    private var entryIDs: Set<String>
    private var copies = PlaylistCopies.Counter()

    /// Creates a collection, retaining the first entry for each occurrence identifier.
    public init(
        entries: [PlaylistDetail.Entry] = [],
        dateAddedByEntryID: [String: Date] = [:]
    ) {
        self.entries = []
        self.dateAddedByEntryID = [:]
        self.entryIDs = []
        append(contentsOf: entries, dateAddedByEntryID: dateAddedByEntryID)
    }

    /// Adds unseen occurrences and fills missing dates without replacing existing entries.
    public mutating func append(
        contentsOf entries: [PlaylistDetail.Entry],
        dateAddedByEntryID: [String: Date] = [:]
    ) {
        for given in entries {
            let entry = copies.numbered(given) ?? given
            if entryIDs.insert(entry.id).inserted {
                self.entries.append(entry)
            }
            if self.dateAddedByEntryID[entry.id] == nil,
                let date = dateAddedByEntryID[given.id]
            {
                self.dateAddedByEntryID[entry.id] = date
            }
        }
    }
}
