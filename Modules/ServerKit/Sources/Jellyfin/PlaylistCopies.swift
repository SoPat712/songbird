import SongbirdModels

/// Tells the copies of a song in one playlist apart.
///
/// Since 10.10 Jellyfin's `PlaylistItemId` is the song's own id, so every copy of a song comes with the same one.
/// The first copy keeps it, and the later ones get their number after it ("id#2"), counted in playlist order.
/// Entry ids that aren't the song's, as from Jellyfin 10.9 and Subsonic, already name one copy and stay as they are.
enum PlaylistCopies {
    /// The server's id for an entry and which copy of the song it is, or nil for an id that names one copy by itself.
    static func copy(of entry: PlaylistDetail.Entry) -> (serverID: String, number: Int)? {
        if PlaylistFilterRules.sameId(entry.id, entry.song.id) { return (entry.id, 1) }
        let (serverID, number) = split(entry.id)
        guard number > 1, PlaylistFilterRules.sameId(serverID, entry.song.id) else { return nil }
        return (serverID, number)
    }

    /// Takes the copy number off an entry id made here; any other id is the server's own, and its first copy.
    static func split(_ entryID: String) -> (serverID: String, number: Int) {
        guard let mark = entryID.lastIndex(of: "#"), let number = Int(entryID[entryID.index(after: mark)...]),
            number > 1
        else { return (entryID, 1) }
        return (String(entryID[..<mark]), number)
    }

    static func entryID(_ serverID: String, copy number: Int) -> String {
        number > 1 ? "\(serverID)#\(number)" : serverID
    }

    /// Counts copies while entries are read in playlist order.
    struct Counter: Sendable {
        private var counts: [String: Int] = [:]

        /// The entry under the id of its place among its song's copies so far, or nil for one whose id names it.
        mutating func numbered(_ entry: PlaylistDetail.Entry) -> PlaylistDetail.Entry? {
            guard let copy = PlaylistCopies.copy(of: entry) else { return nil }
            let number = counts[copy.serverID, default: 0] + 1
            counts[copy.serverID] = number
            let id = PlaylistCopies.entryID(copy.serverID, copy: number)
            return id == entry.id ? entry : PlaylistDetail.Entry(id: id, song: entry.song)
        }
    }
}

extension PlaylistDetail.Entry {
    /// Whether the id tells this entry from the song's other copies in the playlist. Jellyfin 10.10's doesn't, so in a
    /// page of its own such an entry is known by its place alone.
    public var idNamesOneCopy: Bool { PlaylistCopies.copy(of: self) == nil }
}

extension [PlaylistDetail.Entry] {
    /// The entries with every copy of a song under an id of its own.
    public func numberingCopies() -> [PlaylistDetail.Entry] {
        var counter = PlaylistCopies.Counter()
        return map { counter.numbered($0) ?? $0 }
    }
}
