import Foundation
import OpenAPIRuntime
import Synchronization

/// Briefly keeps library metadata shared by screens, independently of their longer-lived disk snapshots.
actor JellyfinReadCache {
    static let shared = JellyfinReadCache()

    struct Identity: Hashable, Sendable {
        let server: URL
        let userId: String
    }

    struct Scope: Hashable, Sendable {
        let identity: Identity
        let authorization: String
        let deviceId: String
        let credentialGeneration: UUID?
        let isAllstarr: Bool
        let securityPolicy: TransportSecurityPolicy
        let transport: Transport

        init(connection: JellyfinConnection, transport: (any ClientTransport)?) {
            identity = Identity(server: connection.baseURL, userId: connection.userId)
            authorization = connection.authorization
            deviceId = connection.deviceId
            credentialGeneration = connection.credentialGeneration
            isAllstarr = connection.isAllstarr
            securityPolicy = connection.securityPolicy
            if let transport {
                self.transport =
                    type(of: transport) is AnyObject.Type
                    ? .object(TransportObject(value: transport)) : .instance(UUID())
            } else {
                self.transport = .shared
            }
        }
    }

    enum Transport: Hashable, Sendable {
        case shared
        case object(TransportObject)
        case instance(UUID)
    }

    struct TransportObject: Hashable, Sendable {
        let value: any ClientTransport

        static func == (lhs: Self, rhs: Self) -> Bool {
            ObjectIdentifier(lhs.value as AnyObject) == ObjectIdentifier(rhs.value as AnyObject)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(value as AnyObject))
        }
    }

    private struct Key: Hashable, Sendable {
        let scope: Scope
        let operation: String
        let arguments: [String]
        let type: ObjectIdentifier
        let revision: UUID?
    }

    private struct Entry {
        let value: any Sendable
        let expiresAt: ContinuousClock.Instant
    }

    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<any Sendable, any Error>]
    }

    private nonisolated let revisions = Mutex<[Identity: UUID]>([:])
    private let now: @Sendable () -> ContinuousClock.Instant
    private var entries: [Key: Entry] = [:]
    private var flights: [Key: Flight] = [:]
    private var joinWaiters: [(Scope, String, Int, CheckedContinuation<Void, Never>)] = []

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    /// Synchronous so local edits invalidate reads before another screen can ask for them.
    nonisolated func invalidate(_ identity: Identity) {
        revisions.withLock { $0[identity] = UUID() }
    }

    func value<Value: Sendable>(
        scope: Scope, operation: String, arguments: [String] = [],
        load: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let key = Key(
            scope: scope, operation: operation, arguments: arguments, type: ObjectIdentifier(Value.self),
            revision: revisions.withLock { $0[scope.identity] }
        )
        if let entry = entries[key], entry.expiresAt > now(), let value = entry.value as? Value { return value }
        entries[key] = nil
        let waiter = UUID()
        let value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<any Sendable, any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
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
                notifyJoinWaiters()
            }
        } onCancel: {
            Task { await self.leave(key, waiter: waiter) }
        }
        try Task.checkCancellation()
        // The value's type is part of the key, including for optional metadata.
        guard let value = value as? Value else { throw URLError(.cannotDecodeContentData) }
        return value
    }

    /// Lets request-count tests hold a response until all concurrent readers have joined it.
    func waitForWaiters(scope: Scope, operation: String, count: Int) async {
        guard waiterCount(scope, operation: operation) < count else { return }
        await withCheckedContinuation { joinWaiters.append((scope, operation, count, $0)) }
    }

    private func waiterCount(_ scope: Scope, operation: String) -> Int {
        flights.reduce(0) { total, flight in
            total + (flight.key.scope == scope && flight.key.operation == operation ? flight.value.waiters.count : 0)
        }
    }

    private func notifyJoinWaiters() {
        let ready = joinWaiters.filter { waiterCount($0.0, operation: $0.1) >= $0.2 }
        joinWaiters.removeAll { waiterCount($0.0, operation: $0.1) >= $0.2 }
        for waiter in ready { waiter.3.resume() }
    }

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
        if case .success(let value) = result, revisions.withLock({ $0[key.scope.identity] }) == key.revision {
            let instant = now()
            entries = entries.filter { $0.value.expiresAt > instant }
            if entries.count >= 256, let oldest = entries.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                entries[oldest] = nil
            }
            entries[key] = Entry(value: value, expiresAt: instant.advanced(by: .seconds(3)))
        }
        for continuation in flight.waiters.values { continuation.resume(with: result) }
    }
}
