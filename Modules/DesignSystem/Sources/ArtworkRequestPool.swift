import Foundation

actor ArtworkRequestPool<Key: Hashable & Sendable, Value: Sendable> {
    private struct Request {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Value, any Error>]
    }

    private var requests: [Key: Request] = [:]

    func value(
        for key: Key,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let waiterID = UUID()
        // The first caller sets the work's priority: covers a screen is waiting for run as user-initiated.
        let priority = Task.currentPriority
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if var request = requests[key] {
                    request.waiters[waiterID] = continuation
                    requests[key] = request
                    return
                }

                let requestID = UUID()
                let task = Task.detached(priority: priority) {
                    let result: Result<Value, any Error>
                    do {
                        result = .success(try await operation())
                    } catch {
                        result = .failure(error)
                    }
                    await self.finish(key, requestID: requestID, result: result)
                }
                requests[key] = Request(id: requestID, task: task, waiters: [waiterID: continuation])
            }
        } onCancel: {
            Task { await self.cancel(key, waiterID: waiterID) }
        }
    }

    private func finish(_ key: Key, requestID: UUID, result: Result<Value, any Error>) {
        guard let request = requests[key], request.id == requestID else { return }
        requests[key] = nil
        for waiter in request.waiters.values {
            waiter.resume(with: result)
        }
    }

    private func cancel(_ key: Key, waiterID: UUID) {
        guard var request = requests[key], let waiter = request.waiters.removeValue(forKey: waiterID) else { return }
        waiter.resume(throwing: CancellationError())
        if request.waiters.isEmpty {
            requests[key] = nil
            request.task.cancel()
        } else {
            requests[key] = request
        }
    }
}
