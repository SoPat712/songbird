import Foundation
@testable import PlaybackEngine

// `lock` guards virtual time, scheduled work and advance observers.
final class ReconnectTestClock: @unchecked Sendable {
    private struct Scheduled {
        let deadline: TimeInterval
        let work: DispatchWorkItem
    }

    private let lock = NSLock()
    private var instant: TimeInterval = 0
    private var scheduled: [Scheduled] = []
    private var observers: [@Sendable () -> Void] = []

    // Ordinary response tests need real queue delivery but no elapsed-time failure policy.
    static let frozen = StreamClock(
        now: { 0 }, schedule: StreamClock.live.schedule, observeAdvances: { _ in }
    )

    var clock: StreamClock {
        StreamClock(
            now: { [self] in now },
            schedule: { [self] delay, _, work in
                lock.withLock { scheduled.append(Scheduled(deadline: instant + delay, work: work)) }
            },
            observeAdvances: { [self] observer in lock.withLock { observers.append(observer) } }
        )
    }

    var now: TimeInterval { lock.withLock { instant } }

    func hasScheduled(after delay: TimeInterval) -> Bool {
        lock.withLock {
            scheduled.contains { !$0.work.isCancelled && abs($0.deadline - instant - delay) < 0.000_001 }
        }
    }

    func advance(by interval: TimeInterval) {
        let (ready, observers) = lock.withLock { () -> ([Scheduled], [@Sendable () -> Void]) in
            instant += interval
            let ready = scheduled.filter { $0.deadline <= instant }.sorted { $0.deadline < $1.deadline }
            scheduled.removeAll { $0.deadline <= instant || $0.work.isCancelled }
            return (ready, self.observers)
        }
        for entry in ready where !entry.work.isCancelled { entry.work.perform() }
        for observer in observers { observer() }
    }
}

func waitForReconnectEvent(_ predicate: () -> Bool) async -> Bool {
    // Only completed polls consume the budget; a stopped or starved process consumes none.
    for _ in 0..<2_000 {
        if predicate() { return true }
        do { try await Task.sleep(for: .milliseconds(1)) }
        catch { return false }
    }
    return predicate()
}
