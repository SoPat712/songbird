import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine

struct QueueSequenceTests {
    @Test(arguments: [0, 63, 64, 65, 60_000])
    func shuffledInsertionMatchesThePreviousMergeAndPreservesSnapshots(_ count: Int) throws {
        let original = Array(0..<count)
        var sequence = QueueSequence(original)
        let snapshot = sequence
        var generator = QueueSequenceGenerator(seed: 641)
        var referenceGenerator = generator
        let additions = Array(count..<(count + 200))
        let expected = merging(additions, into: original, using: &referenceGenerator)

        sequence.insertShuffled(additions, using: &generator)

        #expect(sequence.elements == expected)
        #expect(sequence.count == expected.count)
        #expect(sequence.first == expected.first)
        #expect(generator.next() == referenceGenerator.next())
        #expect(snapshot.elements == original)
        #expect(try JSONDecoder().decode([Int].self, from: JSONEncoder().encode(sequence)) == expected)
        let restored = try JSONDecoder().decode(QueueSequence<Int>.self, from: JSONEncoder().encode(expected))
        #expect(restored == sequence)
    }

    @Test func repeatedPagesRetainEveryValueAndTheCanonicalSnapshot() {
        var sequence = QueueSequence(Array(0..<200))
        var reference = sequence.elements
        let snapshot = sequence
        var generator = QueueSequenceGenerator(seed: 653)
        var referenceGenerator = generator

        for page in 1..<50 {
            let additions = Array((page * 200)..<((page + 1) * 200))
            sequence.insertShuffled(additions, using: &generator)
            reference = merging(additions, into: reference, using: &referenceGenerator)
            #expect(sequence.count == reference.count)
            #expect(sequence.elements == reference)
        }
        #expect(snapshot.elements == Array(0..<200))
        #expect(sequence.count == 10_000)
        sequence.append(contentsOf: [1, 1, 2])
        #expect(sequence.elements == reference + [1, 1, 2])
    }

    @Test func pagedQueueRetainsTheExistingSavedArrayFormatAndRepeatChoice() throws {
        let tracks = (0..<600).map { PlayableTrack(id: "\($0)", title: "Song \($0)", artist: "Artist") }
        var queue = PlayQueue()
        var generator = QueueSequenceGenerator(seed: 661)
        queue.start(Array(tracks.prefix(200)), at: 0, shuffle: true, using: &generator)
        queue.appendToContext(Array(tracks[200..<400]), using: &generator)
        let snapshot = queue
        queue.appendToContext(Array(tracks[400...]), using: &generator)
        queue.setRepeat(.all)

        let data = try JSONEncoder().encode(queue)
        let legacy = try JSONDecoder().decode(SavedQueueArrays.self, from: data)
        #expect(legacy.continuePlaying == queue.continuePlaying)
        #expect(legacy.restartOrder.count == tracks.count)
        #expect(Set(legacy.restartOrder) == Set(tracks.indices))
        var restored = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(legacy))
        #expect(restored == queue)
        #expect(snapshot.upcomingCount == 399)
        #expect(snapshot.continuePlaying.allSatisfy { Int($0.track.id)! < 400 })
        let last = try #require(restored.continuePlaying.last)
        restored.jump(to: last.id)
        let next = try #require(restored.peekNext())
        #expect(next == legacy.originalContext[legacy.restartOrder[0]].track)
        #expect(restored.advance(using: &generator) == next)
        #expect(restored.upcomingCount == tracks.count - 1)
    }

    @Test func displayAndSerializationCanReadTheSameSnapshotConcurrently() async throws {
        var sequence = QueueSequence(Array(0..<10_000))
        var generator = QueueSequenceGenerator(seed: 673)
        sequence.insertShuffled(Array(10_000..<10_200), using: &generator)
        let snapshot = sequence

        let arrays = try await withThrowingTaskGroup(of: [Int].self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try JSONDecoder().decode([Int].self, from: JSONEncoder().encode(snapshot))
                }
                group.addTask { snapshot.elements }
            }
            var arrays: [[Int]] = []
            for try await array in group { arrays.append(array) }
            return arrays
        }

        #expect(arrays.count == 8)
        #expect(arrays.allSatisfy { $0 == snapshot.elements })
        sequence.append(contentsOf: [10_200])
        #expect(snapshot.count == 10_200)
        #expect(sequence.elements == snapshot.elements + [10_200])
    }

    private func merging(
        _ additions: [Int], into existing: [Int], using generator: inout QueueSequenceGenerator
    ) -> [Int] {
        var positions: Set<Int> = []
        for upper in existing.count..<(existing.count + additions.count) {
            let position = Int.random(in: 0...upper, using: &generator)
            if !positions.insert(position).inserted { positions.insert(upper) }
        }
        var shuffled = additions
        shuffled.shuffle(using: &generator)
        var old = existing.makeIterator()
        var new = shuffled.makeIterator()
        return (0..<(existing.count + additions.count)).map {
            positions.contains($0) ? new.next()! : old.next()!
        }
    }
}

private struct SavedQueueArrays: Codable {
    var history: [QueueEntry]
    var current: QueueEntry?
    var playingNext: [QueueEntry]
    var continuePlaying: [QueueEntry]
    var autoplay: [QueueEntry]
    var context: QueueContext?
    var isShuffled: Bool
    var repeatMode: RepeatMode
    var isAutoplayOn: Bool
    var originalContext: [QueueEntry]
    var restartOrder: [Int]
}

private struct QueueSequenceGenerator: RandomNumberGenerator {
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
