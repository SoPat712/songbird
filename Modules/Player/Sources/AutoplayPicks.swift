import SongbirdModels

/// How Autoplay turns the server's suggestions into the songs it adds: what it leaves out, and, for a fresh list the
/// listener asked for, how suggestions for several recent songs are blended. Removing a song doesn't rebuild the
/// list; it only shapes what Autoplay adds later.
struct AutoplayPicks {
    /// Songs taken out of Autoplay, by library identity. They are never offered again in this queue.
    private(set) var removed: Set<String> = []
    /// How many songs by each artist were taken out. An artist taken out twice goes to the end of a fresh list.
    private(set) var removedArtists: [String: Int] = [:]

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
            let left = scores[lhs.track.id] ?? 0, right = scores[rhs.track.id] ?? 0
            return left != right ? left > right : lhs.order < rhs.order
        }.map(\.track)
    }

    /// The songs to add, from suggestions already keyed by library identity: never a removed song, and a played
    /// one only when too few unplayed ones are left (a small library runs out), and then none of the last 30
    /// played. A fresh list the listener asked for puts artists they took out twice last.
    func choose(
        _ suggestions: [PlayableTrack], played: [String], renewing: Bool, minimum: Int = 5
    ) -> [PlayableTrack] {
        let kept = suggestions.filter { !removed.contains($0.id) }
        let playedIDs = Set(played)
        var picks = kept.filter { !playedIDs.contains($0.id) }
        if picks.count < minimum {
            let recent = Set(played.suffix(30))
            picks += kept.filter { playedIDs.contains($0.id) && !recent.contains($0.id) }
        }
        let demoted = Set(removedArtists.filter { $0.value >= 2 }.keys)
        guard renewing, !demoted.isEmpty else { return picks }
        return picks.filter { !demoted.contains(Self.artistKey($0)) } + picks.filter { demoted.contains(Self.artistKey($0)) }
    }
}
