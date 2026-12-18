import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

struct PlayQueueAppendTests {
    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: "Song \(id)", artist: "Artist", album: "Paper Moons")
    }

    private func songs(_ count: Int) -> [PlayableTrack] {
        (0..<count).map { track(String($0)) }
    }

    @Test(arguments: [false, true])
    func contextPagesRetainCurrentHistoryAndEveryOccurrence(_ shuffle: Bool) throws {
        let tracks = songs(2_000)
        let pageSize = 200
        let context = QueueContext(kind: .playlist, id: "paged", title: "Paper Moons")
        var queue = PlayQueue()
        var generator = ContextAppendGenerator(seed: 227)
        queue.start([track("earlier")])
        queue.start(Array(tracks.prefix(pageSize)), at: 0, context: context, shuffle: shuffle, using: &generator)
        queue.playLast([track("queued")])
        queue.appendAutoplay([track("similar")])
        let original = queue

        for pageStart in stride(from: pageSize, to: tracks.count, by: pageSize) {
            let previous = queue.continuePlaying
            let previousIDs = Set(previous.map(\.id))
            queue.appendToContext(Array(tracks[pageStart..<(pageStart + pageSize)]), using: &generator)

            #expect(queue.current == original.current)
            #expect(queue.history == original.history)
            #expect(queue.context == context)
            #expect(queue.playingNext == original.playingNext)
            #expect(queue.autoplay == original.autoplay)
            #expect(queue.continuePlaying.filter { previousIDs.contains($0.id) } == previous)
            let entries = [try #require(queue.current)] + queue.continuePlaying
            #expect(entries.count == pageStart + pageSize)
            #expect(Set(entries.map(\.id)).count == entries.count)
            #expect(Set(entries.map(\.track)) == Set(tracks.prefix(pageStart + pageSize)))
            #expect(entries.allSatisfy { $0.origin == .context })
        }

        let upcomingIDs = Set(queue.continuePlaying.map(\.id))
        queue.setShuffle(false, using: &generator)
        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.continuePlaying.map(\.track) == Array(tracks.dropFirst()))
        #expect(Set(queue.continuePlaying.map(\.id)) == upcomingIDs)
    }

    @Test func appendedPagesExtendTheRetainedShuffledRepeatPermutation() throws {
        let tracks = songs(2_000)
        let pageSize = 200
        var queue = PlayQueue()
        var generator = ContextAppendGenerator(seed: 251)
        queue.start(Array(tracks.prefix(pageSize)), at: 37, shuffle: true, using: &generator)
        let current = queue.current
        let history = queue.history
        var previousOrder = try nextRepeatCycle(queue, using: generator).map(\.track)

        for pageStart in stride(from: pageSize, to: tracks.count, by: pageSize) {
            let previousTracks = Set(previousOrder)
            queue.appendToContext(Array(tracks[pageStart..<(pageStart + pageSize)]), using: &generator)
            let cycle = try nextRepeatCycle(queue, using: generator)
            let order = cycle.map(\.track)

            #expect(queue.current == current)
            #expect(queue.history == history)
            #expect(order.filter { previousTracks.contains($0) } == previousOrder)
            #expect(order.count == pageStart + pageSize)
            #expect(Set(order) == Set(tracks.prefix(pageStart + pageSize)))
            #expect(Set(cycle.map(\.id)).count == cycle.count)
            let currentPass = [try #require(queue.current)] + queue.continuePlaying
            #expect(Set(cycle.map(\.id)).isDisjoint(with: Set(currentPass.map(\.id))))
            previousOrder = order
        }

        let data = try JSONEncoder().encode(queue)
        let restored = try JSONDecoder().decode(PlayQueue.self, from: data)
        #expect(restored == queue)
        #expect(try nextRepeatCycle(restored, using: generator).map(\.track) == previousOrder)
    }

    @Test(arguments: [200, 60_000])
    func shuffledContextAppendScalesRandomDrawsWithThePageSize(_ existingCount: Int) {
        let pageSize = 200
        var queue = PlayQueue()
        var generator = ContextAppendGenerator(seed: 277)
        queue.start(songs(existingCount), at: 0, shuffle: true, using: &generator)
        let previousCalls = generator.calls
        let additions = (0..<pageSize).map { track("appended-\($0)") }

        queue.appendToContext(additions, using: &generator)

        // Allow bounded-integer rejection while ruling out draws per retained entry.
        #expect(generator.calls - previousCalls < pageSize * 8)
        #expect(queue.upcomingCount == existingCount + pageSize - 1)
    }

    @Test(arguments: [1, 2])
    func seededContextAppendProducesUniformUpcomingAndRepeatPermutations(_ pageSize: Int) throws {
        let tracks = songs(4)
        let sampleCount = 12_000
        var upcomingCounts: [String: Int] = [:]
        var repeatCounts: [String: Int] = [:]

        for seed in 0..<sampleCount {
            var queue = PlayQueue()
            var generator = ContextAppendGenerator(seed: UInt64(seed))
            queue.start(Array(tracks.prefix(2)), at: 0, shuffle: true, using: &generator)
            for pageStart in stride(from: 2, to: tracks.count, by: pageSize) {
                queue.appendToContext(Array(tracks[pageStart..<(pageStart + pageSize)]), using: &generator)
            }
            let upcoming = queue.continuePlaying.map(\.track.id).joined(separator: ",")
            upcomingCounts[upcoming, default: 0] += 1
            let cycle = try nextRepeatCycle(queue, using: generator).map(\.track.id).joined(separator: ",")
            repeatCounts[cycle, default: 0] += 1
        }

        // Broad chi-squared bounds check all permutations over fixed, reproducible samples.
        expectUniformCounts(upcomingCounts, permutations: 6, samples: sampleCount, limit: 40)
        expectUniformCounts(repeatCounts, permutations: 24, samples: sampleCount, limit: 80)
    }

    private func nextRepeatCycle(_ queue: PlayQueue, using generator: ContextAppendGenerator) throws -> [QueueEntry] {
        var queue = queue
        var generator = generator
        queue.setRepeat(.all)
        if let last = queue.continuePlaying.last { queue.jump(to: last.id) }
        #expect(queue.upcomingCount == 0)
        let next = try #require(queue.peekNext())
        #expect(queue.advance(using: &generator) == next)
        return [try #require(queue.current)] + queue.continuePlaying
    }

    private func expectUniformCounts(_ counts: [String: Int], permutations: Int, samples: Int, limit: Double) {
        #expect(counts.count == permutations)
        let expected = Double(samples) / Double(permutations)
        let statistic = counts.values.reduce(0.0) { sum, count in
            let difference = Double(count) - expected
            return sum + difference * difference / expected
        }
        #expect(statistic < limit)
    }
}

private struct ContextAppendGenerator: RandomNumberGenerator {
    private var state: UInt64
    private(set) var calls = 0

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        calls += 1
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
