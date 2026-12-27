import Foundation
import SongbirdModels

/// Delivers full ranked replacements no more often than every quarter second.
@MainActor
public final class RankedSearchCoalescer {
    /// Whether a ranked answer has replaced the independent library answer.
    public var hasSnapshot: Bool { state.snapshot != nil }

    private var state = RankedSearchResults()
    private var pending = false
    private var lastDelivery: ContinuousClock.Instant?
    private var delivery: Task<Void, Never>?
    private var generation = UUID()
    private let now: @Sendable () -> ContinuousClock.Instant
    private let wait: @Sendable (ContinuousClock.Instant) async throws -> Void
    private let ranksTop: Bool
    private let keepsTop: @MainActor (SearchHit) -> Bool
    private let apply: @MainActor (RankedSearchResults) -> Void

    /// Uses a monotonic clock; tests can inject both its instant and cancellable deadline wait. `keepsTop` says whether
    /// a top match can stand once chosen, or gives way to a later revision's; it isn't asked where the server
    /// `ranksTop` itself.
    public init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        wait: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = {
            try await Task.sleep(until: $0, clock: .continuous)
        },
        ranksTop: Bool = false, keepsTop: @escaping @MainActor (SearchHit) -> Bool = { _ in true },
        apply: @escaping @MainActor (RankedSearchResults) -> Void
    ) {
        self.now = now
        self.wait = wait
        self.ranksTop = ranksTop
        self.keepsTop = keepsTop
        self.apply = apply
    }

    /// Accepts only newer revisions, retaining the newest replacement and the first pinned top.
    @discardableResult
    public func receive(_ snapshot: RankedSearchSnapshot) -> Bool {
        guard state.receive(snapshot, ranksTop: ranksTop, keepsTop: keepsTop) else { return false }
        pending = true
        let instant = now()
        guard let lastDelivery, instant < lastDelivery.advanced(by: .milliseconds(250)) else {
            delivery?.cancel()
            delivery = nil
            generation = UUID()
            deliver()
            return true
        }
        if delivery == nil {
            let deadline = lastDelivery.advanced(by: .milliseconds(250))
            let request = generation
            let wait = wait
            delivery = Task { [weak self] in
                do { try await wait(deadline) } catch { return }
                guard !Task.isCancelled, let self, self.generation == request else { return }
                self.delivery = nil
                self.deliver()
            }
        }
        return true
    }

    /// Drains the final replacement at its scheduled deadline, preserving the delivery interval.
    public func finish() async {
        await withTaskCancellationHandler {
            await delivery?.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    /// Drops a query's pending replacement and invalidates any resumed deadline wait.
    public func cancel() {
        generation = UUID()
        delivery?.cancel()
        delivery = nil
        pending = false
    }

    private func deliver() {
        guard pending else { return }
        pending = false
        lastDelivery = now()
        apply(state)
    }
}
