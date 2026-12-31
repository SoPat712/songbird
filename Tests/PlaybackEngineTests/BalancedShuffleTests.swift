import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine

struct BalancedShuffleTests {
    /// As many songs of each artist as `counts` says, and `unnamed` ones without an artist.
    private func songs(_ counts: [Int], albums: Int = 1, unnamed: Int = 0) -> [PlayableTrack] {
        counts.enumerated().flatMap { artist, count in
            (0..<count).map { index in
                PlayableTrack(
                    id: "\(artist)-\(index)", title: "Song \(index)", artist: "Artist \(artist)",
                    album: "Album \(index % albums) by \(artist)")
            }
        } + (0..<unnamed).map { PlayableTrack(id: "unnamed-\($0)", title: "Song", artist: "") }
    }

    /// The songs of a round, the playing one first.
    private func round(_ queue: PlayQueue) throws -> [PlayableTrack] {
        [try #require(queue.current).track] + queue.continuePlaying.map(\.track)
    }

    private func neighbours(_ songs: [PlayableTrack]) -> Int {
        zip(songs, songs.dropFirst()).count { !$0.artist.isEmpty && $0.artist == $1.artist }
    }

    /// The fewest neighbours by one artist that any order after the first song has: every song that isn't by the largest
    /// artist parts two of theirs, and one more goes in front if somebody else plays first.
    private func fewestNeighbours(_ songs: [PlayableTrack]) -> Int {
        let rest = songs.dropFirst().map(\.artist)
        return Set(rest).subtracting([""]).map { artist in
            let count = rest.count { $0 == artist }
            return max(0, count - (rest.count - count) - (songs[0].artist == artist ? 0 : 1))
        }.max() ?? 0
    }

    @Test func anArtistsSongsAreNeighboursOnlyWhereTheMixLeavesNoOtherWay() throws {
        var generator = ShuffleGenerator(seed: 11)
        for _ in 0..<400 {
            let counts = (0..<Int.random(in: 1...8, using: &generator)).map { _ in
                Int.random(in: 1...Int.random(in: 1...12, using: &generator), using: &generator)
            }
            let tracks = songs(
                counts, albums: Int.random(in: 1...3, using: &generator),
                unnamed: Int.random(in: 0...3, using: &generator))
            var queue = PlayQueue()
            queue.start(tracks, shuffle: true, using: &generator)
            queue.setRepeat(.all)

            let first = try round(queue)
            while queue.upcomingCount > 0 { queue.advance(using: &generator) }
            let last = try #require(queue.current).track
            queue.advance(using: &generator)
            let second = try round(queue)

            for order in [first, second] {
                try #require(neighbours(order) == fewestNeighbours(order))
                try #require(order.count == tracks.count && Set(order) == Set(tracks))
            }
            let isByOne = Set(tracks.map(\.artist)).count == 1
            try #require(second[0].artist != last.artist || last.artist.isEmpty || isByOne)
        }
    }

    @Test func turningShuffleOnGoesOnWithAnotherArtist() throws {
        let tracks = songs([6, 6, 6])
        var generator = ShuffleGenerator(seed: 23)
        for _ in 0..<200 {
            var queue = PlayQueue()
            queue.start(tracks, at: 0)
            queue.setShuffle(true, using: &generator)
            #expect(try neighbours(round(queue)) == 0)
        }
    }

    /// Six songs in sixty are about ten apart, and an artist's two albums take turns.
    @Test func songsAreSpreadOverTheListAndAlbumsOverTheArtist() throws {
        let tracks = songs([Int](repeating: 6, count: 10), albums: 2)
        var generator = ShuffleGenerator(seed: 31)
        var close = 0
        for _ in 0..<200 {
            var queue = PlayQueue()
            queue.start(tracks, shuffle: true, using: &generator)
            let order = try round(queue)
            close += (2..<order.count).count { order[$0].artist == order[$0 - 2].artist }
            for artist in Set(order.map(\.artist)) {
                let albums = order.filter { $0.artist == artist }.map(\.album)
                #expect(zip(albums, albums.dropFirst()).allSatisfy { $0 != $1 })
            }
        }
        // Plain chance leaves about five in every list.
        #expect(close < 20)
    }

    @Test func everySongIsAsLikelyToBeTheFirst() throws {
        let tracks = songs([1, 2, 3, 6, 8])
        let samples = 6_000
        var generator = ShuffleGenerator(seed: 41)
        var firsts: [String: Int] = [:]
        var nextFirsts: [String: Int] = [:]
        for _ in 0..<samples {
            var queue = PlayQueue()
            queue.start(tracks, shuffle: true, using: &generator)
            firsts[try #require(queue.current).track.id, default: 0] += 1
            let order = BalancedShuffle.round(of: tracks, after: nil, using: &generator)
            nextFirsts[tracks[order[0]].id, default: 0] += 1
        }
        let expected = Double(samples) / Double(tracks.count)
        for counts in [firsts, nextFirsts] {
            #expect(counts.count == tracks.count)
            // Chi-squared with 19 degrees of freedom stays below 45 in 999 of 1,000 fair draws.
            #expect(counts.values.reduce(0) { $0 + pow(Double($1) - expected, 2) / expected } < 45)
        }
    }

    @Test func oneArtistUnderDifferentSpellingsIsOneArtist() {
        let spellings = ["Beyoncé", "BEYONCE", "beyoncé"].enumerated().map {
            PlayableTrack(id: "b\($0.offset)", title: "Song", artist: $0.element)
        }
        let duet = PlayableTrack(
            id: "b3", title: "Song", artist: "Beyoncé, Shakira",
            artists: [TrackArtist(id: "1", name: "Beyoncé"), TrackArtist(id: "2", name: "Shakira")])
        let others = songs([1, 1, 1])
        let tracks = spellings + [duet] + others
        var generator = ShuffleGenerator(seed: 53)
        for _ in 0..<200 {
            let order = BalancedShuffle.order(of: tracks, after: nil, using: &generator)
            #expect(order.enumerated().allSatisfy { ($0.offset % 2 == 0) == ($0.element < 4) })
        }
    }

    /// Long lists come in pages while the first songs play. The songs already there keep their order.
    @Test func addedPagesKeepArtistsApart() throws {
        var generator = ShuffleGenerator(seed: 61)
        let tracks = (0..<2_000).map { index in
            PlayableTrack(
                id: "\(index)", title: "Song", artist: "Artist \(Int.random(in: 0..<50, using: &generator))")
        }
        var queue = PlayQueue()
        queue.start(Array(tracks[..<200]), shuffle: true, using: &generator)
        queue.setRepeat(.all)
        for start in stride(from: 200, to: tracks.count, by: 200) {
            let before = queue.continuePlaying
            queue.appendToContext(Array(tracks[start..<(start + 200)]), using: &generator)
            let kept = Set(before.map(\.id))
            #expect(queue.continuePlaying.filter { kept.contains($0.id) } == before)
        }
        let order = try round(queue)
        #expect(Set(order) == Set(tracks) && order.count == tracks.count)
        // About 40 by plain chance.
        #expect(neighbours(order) <= 1)

        let last = try #require(queue.continuePlaying.last)
        queue.jump(to: last.id)
        queue.advance(using: &generator)
        let next = try round(queue)
        #expect(next[0].artist != last.track.artist)
        #expect(neighbours(next) <= 1)
    }
}

private struct ShuffleGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
