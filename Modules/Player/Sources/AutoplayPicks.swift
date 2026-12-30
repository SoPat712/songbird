import SongbirdModels

/// How Autoplay turns the server's suggestions into the songs it adds: what it leaves out, and, for a fresh list the
/// listener asked for, how suggestions for several recent songs are blended. Removing a song doesn't rebuild the
/// list; it only shapes what Autoplay adds later, and only until playback starts from something new.
struct AutoplayPicks {
    /// Songs taken out of Autoplay, by library identity. They may come back, but after everything else.
    private(set) var removed: Set<String> = []
    /// How many songs by each artist were taken out. An artist taken out twice goes to the end of a fresh list.
    private(set) var removedArtists: [String: Int] = [:]

    /// The songs of every list a fresh one replaced, the newest list first. Leaving out only the last of them brought
    /// the one before it back: a server with the same question gives the same answer, so two lists took turns.
    private(set) var offered: [String] = []

    mutating func noteOffered(_ list: [String]) {
        let known = Set(list)
        offered = list + offered.filter { !known.contains($0) }
    }

    /// The server has nothing else left, so the round begins again without the list on screen.
    mutating func startOver(without list: [String]) { offered = list }

    mutating func noteRemoval(of track: PlayableTrack, id: String) {
        guard removed.insert(id).inserted else { return }
        removedArtists[Self.artistKey(track), default: 0] += 1
    }

    static func artistKey(_ track: PlayableTrack) -> String {
        if let id = track.artistId, !id.isEmpty { return id }
        return track.artist.lowercased()
    }

    /// Blends suggestions for several seeds, the first (the playing song) weighing most. A song suggested for more
    /// than one of them ranks above one suggested for only one; ties keep the order they were first suggested in.
    static func blend(_ lists: [[PlayableTrack]]) -> [PlayableTrack] {
        let weights: [Double] = [1, 0.6, 0.4]
        var scores: [String: Double] = [:]
        var firstSeen: [String: (order: Int, track: PlayableTrack)] = [:]
        for (seed, list) in lists.enumerated() {
            let weight = seed < weights.count ? weights[seed] : 0.3
            var counted: Set<String> = []
            for (rank, track) in list.enumerated() where counted.insert(track.id).inserted {
                scores[track.id, default: 0] += weight * (1 - Double(rank) / Double(list.count))
                if firstSeen[track.id] == nil { firstSeen[track.id] = (firstSeen.count, track) }
            }
        }
        return firstSeen.values.sorted { lhs, rhs in
            let left = scores[lhs.track.id] ?? 0
            let right = scores[rhs.track.id] ?? 0
            return left != right ? left > right : lhs.order < rhs.order
        }.map(\.track)
    }

    /// The songs to add, from suggestions already keyed by library identity: a played one only when too few
    /// unplayed ones are left (a small library runs out), and then none of the last 30 played. Songs taken out go
    /// after the rest rather than away, and a fresh list the listener asked for also puts artists they took out
    /// twice after the rest.
    func choose(
        _ suggestions: [PlayableTrack], played: [String], renewing: Bool, minimum: Int = 5
    ) -> [PlayableTrack] {
        let playedIDs = Set(played)
        var picks = suggestions.filter { !playedIDs.contains($0.id) }
        if picks.count < minimum {
            let recent = Set(played.suffix(30))
            picks += suggestions.filter { playedIDs.contains($0.id) && !recent.contains($0.id) }
        }
        let demotedArtists = renewing ? Set(removedArtists.filter { $0.value >= 2 }.keys) : []
        let isDemoted = { (track: PlayableTrack) in
            removed.contains(track.id) || demotedArtists.contains(Self.artistKey(track))
        }
        return picks.filter { !isDemoted($0) } + picks.filter(isDemoted)
    }
}
