import Foundation

/// Shares identical allstarr reads that are already on their way, so a second caller waits for the first answer
/// instead of asking again (allstarr, 2026-11-08). A caller that's cancelled stops waiting at once; the request
/// itself is cancelled only when nobody is waiting for it anymore.
actor AllstarrRequestFlights {
    static let shared = AllstarrRequestFlights()

    /// Who may share a read: services for the same server and listener, over the same transport.
    struct Scope: Hashable, Sendable {
        let baseURL: URL
        let userId: String
        let deviceId: String
        let authorization: String
        let transport: Transport
    }

    enum Transport: Hashable, Sendable {
        /// The app's own URLSession transport, which every service shares.
        case shared
        /// An injected transport object, shared by the services given that same object.
        case object(ObjectIdentifier)
        /// An injected value transport, which stays with its own service.
        case instance(UUID)
    }

    struct Key: Hashable, Sendable {
        let scope: Scope
        let operation: String
        let arguments: [String]
        let type: ObjectIdentifier
    }

    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<any Sendable, any Error>]
    }

    private var flights: [Key: Flight] = [:]
    private var joinWaiters: [(scope: Scope, operation: String, count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    /// The answer to `key`'s read, starting `load` only when no identical read is on its way.
    func value<Value: Sendable>(for key: Key, load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let waiter = UUID()
        let value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<any Sendable, any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                join(key, waiter: waiter, continuation: continuation, load: load)
            }
        } onCancel: {
            Task { await self.leave(key, waiter: waiter) }
        }
        // The key includes the value's type, so a shared answer always has the caller's type.
        guard let value = value as? Value else { throw URLError(.cannotDecodeContentData) }
        return value
    }

    /// Waits until `count` callers in `scope` are waiting for `operation`; tests use it to know a caller joined.
    func waitForWaiters(_ scope: Scope, operation: String, count: Int) async {
        guard waiterCount(scope, operation: operation) < count else { return }
        await withCheckedContinuation { joinWaiters.append((scope, operation, count, $0)) }
    }

    private func waiterCount(_ scope: Scope, operation: String) -> Int {
        flights.reduce(0) { total, flight in
            total + (flight.key.scope == scope && flight.key.operation == operation ? flight.value.waiters.count : 0)
        }
    }

    private func join<Value: Sendable>(
        _ key: Key, waiter: UUID, continuation: CheckedContinuation<any Sendable, any Error>,
        load: @escaping @Sendable () async throws -> Value
    ) {
        if flights[key] != nil {
            flights[key]?.waiters[waiter] = continuation
        } else {
            let id = UUID()
            let task = Task { [weak self] in
                let result: Result<any Sendable, any Error>
                do { result = .success(try await load()) } catch { result = .failure(error) }
                await self?.finish(key, id: id, result: result)
            }
            flights[key] = Flight(id: id, task: task, waiters: [waiter: continuation])
        }
        guard !joinWaiters.isEmpty else { return }
        let ready = joinWaiters.filter { waiterCount($0.scope, operation: $0.operation) >= $0.count }
        joinWaiters.removeAll { waiterCount($0.scope, operation: $0.operation) >= $0.count }
        for waiter in ready { waiter.continuation.resume() }
    }

    /// A cancelled caller stops waiting; the read stops too when it was the last one waiting.
    private func leave(_ key: Key, waiter: UUID) {
        guard var flight = flights[key], let continuation = flight.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if flight.waiters.isEmpty {
            flights[key] = nil
            flight.task.cancel()
        } else {
            flights[key] = flight
        }
    }

    private func finish(_ key: Key, id: UUID, result: Result<any Sendable, any Error>) {
        guard let flight = flights[key], flight.id == id else { return }
        flights[key] = nil
        for continuation in flight.waiters.values { continuation.resume(with: result) }
    }
}
