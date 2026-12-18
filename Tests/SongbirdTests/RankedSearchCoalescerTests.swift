import Foundation
import ServerKit
import SongbirdModels
import Synchronization
import Testing

@Suite(.patientLimit)
@MainActor
struct RankedSearchCoalescerTests {
    @Test func firstPaintIsImmediateAndTheNewestReplacementWaitsFor250Milliseconds() async {
        let clock = RankedSearchTestClock()
        var applied: [(revision: Int?, instant: ContinuousClock.Instant)] = []
        let coalescer = RankedSearchCoalescer(now: { clock.now }, wait: { try await clock.sleep(until: $0) }) {
            applied.append(($0.snapshot?.revision, clock.now))
        }
        let start = clock.now
        let firstAccepted = coalescer.receive(.init(revision: 1))
        #expect(firstAccepted)
        #expect(applied.map(\.revision) == [1])

        clock.advance(by: .milliseconds(100))
        coalescer.receive(.init(revision: 2))
        await clock.waitForSleeper()
        clock.advance(by: .milliseconds(149))
        coalescer.receive(.init(revision: 3))
        #expect(applied.map(\.revision) == [1])
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(1))
        await coalescer.finish()
        #expect(applied.map(\.revision) == [1, 3])
        #expect(applied.map { start.duration(to: $0.instant) } == [.zero, .milliseconds(250)])
    }

    @Test func staleAndRepeatedRevisionsCannotReplaceThePendingSnapshot() async {
        let clock = RankedSearchTestClock()
        var revisions: [Int] = []
        let coalescer = RankedSearchCoalescer(now: { clock.now }, wait: { try await clock.sleep(until: $0) }) {
            if let snapshot = $0.snapshot { revisions.append(snapshot.revision) }
        }
        coalescer.receive(.init(revision: 2))
        coalescer.receive(.init(revision: 5))
        let olderAccepted = coalescer.receive(.init(revision: 4, done: true))
        let repeatedAccepted = coalescer.receive(.init(revision: 5, done: true))
        #expect(!olderAccepted)
        #expect(!repeatedAccepted)
        await clock.waitForSleeper()
        clock.advance(by: .milliseconds(250))
        await coalescer.finish()
        #expect(revisions == [2, 5])
    }

    @Test func doneDrainsAtTheSameDeadlineAndEveryWindowKeepsOnlyItsNewestSnapshot() async {
        let clock = RankedSearchTestClock()
        var snapshots: [RankedSearchSnapshot] = []
        let coalescer = RankedSearchCoalescer(now: { clock.now }, wait: { try await clock.sleep(until: $0) }) {
            if let snapshot = $0.snapshot { snapshots.append(snapshot) }
        }
        coalescer.receive(.init(revision: 1))
        coalescer.receive(.init(revision: 2))
        await clock.waitForSleeper()
        clock.advance(by: .milliseconds(250))
        await coalescer.finish()

        coalescer.receive(.init(revision: 3))
        let final = RankedSearchSnapshot(revision: 4, done: true, providers: ["one"], late: ["slow"])
        coalescer.receive(final)
        await clock.waitForSleeper()
        clock.advance(by: .milliseconds(249))
        #expect(snapshots.map(\.revision) == [1, 2])
        clock.advance(by: .milliseconds(1))
        await coalescer.finish()
        #expect(snapshots.map(\.revision) == [1, 2, 4])
        #expect(snapshots.last == final)
    }

    @Test func aSnapshotArrivingOnTheDeadlineDoesNotCauseADuplicateDelivery() async {
        let clock = RankedSearchTestClock()
        var revisions: [Int] = []
        let coalescer = RankedSearchCoalescer(now: { clock.now }, wait: { try await clock.sleep(until: $0) }) {
            if let snapshot = $0.snapshot { revisions.append(snapshot.revision) }
        }
        coalescer.receive(.init(revision: 1))
        coalescer.receive(.init(revision: 2))
        await clock.waitForSleeper()
        clock.advance(by: .milliseconds(250))
        coalescer.receive(.init(revision: 3))
        await coalescer.finish()
        #expect(revisions == [1, 3])
    }

    @Test func theFirstTopPinsEvenWhenItsSnapshotIsCoalescedAway() async {
        let clock = RankedSearchTestClock()
        var results: [SearchResults] = []
        let coalescer = RankedSearchCoalescer(now: { clock.now }, wait: { try await clock.sleep(until: $0) }) {
            results.append($0.results)
        }
        let first = SearchHit.artist(ArtistSummary(id: "first", name: "Moon"))
        let later = SearchHit.artist(ArtistSummary(id: "later", name: "Moon"))
        coalescer.receive(.init(revision: 1))
        coalescer.receive(.init(revision: 2, top: first))
        coalescer.receive(.init(revision: 3, done: true, top: later, items: [later, first]))
        await clock.waitForSleeper()
        clock.advance(by: .milliseconds(250))
        await coalescer.finish()
        #expect(results.last == SearchResults(top: first, merged: [first, later]))
    }

    @Test func cancellingTheQueryDropsItsPendingReplacement() async {
        let clock = RankedSearchTestClock()
        var revisions: [Int] = []
        let coalescer = RankedSearchCoalescer(now: { clock.now }, wait: { try await clock.sleep(until: $0) }) {
            if let snapshot = $0.snapshot { revisions.append(snapshot.revision) }
        }
        coalescer.receive(.init(revision: 1))
        coalescer.receive(.init(revision: 2, done: true))
        await clock.waitForSleeper()
        coalescer.cancel()
        clock.advance(by: .milliseconds(250))
        await coalescer.finish()
        #expect(revisions == [1])
    }
}

private final class RankedSearchTestClock: Sendable {
    private struct Sleeper {
        let deadline: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = ContinuousClock.now
        var sleepers: [UUID: Sleeper] = [:]
        var observers: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var now: ContinuousClock.Instant { state.withLock { $0.now } }
    var sleeperCount: Int { state.withLock { $0.sleepers.count } }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let registration = state.withLock { state in
                    if Task.isCancelled {
                        return (cancelled: true, ready: false, observers: [CheckedContinuation<Void, Never>]())
                    }
                    if deadline <= state.now {
                        return (cancelled: false, ready: true, observers: [CheckedContinuation<Void, Never>]())
                    }
                    state.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                    let observers = state.observers
                    state.observers = []
                    return (cancelled: false, ready: false, observers: observers)
                }
                for observer in registration.observers { observer.resume() }
                if registration.cancelled {
                    continuation.resume(throwing: CancellationError())
                } else if registration.ready {
                    continuation.resume()
                }
            }
        } onCancel: {
            let sleeper = self.state.withLock { $0.sleepers.removeValue(forKey: id) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func waitForSleeper() async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state in
                if !state.sleepers.isEmpty { return true }
                state.observers.append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func advance(by duration: Duration) {
        let ready = state.withLock { state in
            state.now = state.now.advanced(by: duration)
            let ready = state.sleepers.filter { $0.value.deadline <= state.now }
            for id in ready.keys { state.sleepers.removeValue(forKey: id) }
            return Array(ready.values)
        }
        for sleeper in ready { sleeper.continuation.resume() }
    }
}
