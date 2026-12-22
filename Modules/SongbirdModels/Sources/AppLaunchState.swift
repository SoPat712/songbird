import Foundation

/// The result of checking the selected server, independently of download preferences.
public enum ServerReachability: Sendable, Hashable {
    /// No server check has started yet.
    case unknown
    /// A check is in progress; it has not established that the server is offline.
    case checking
    /// A server check succeeded.
    case reachable
    /// A server check failed or reached its deadline.
    case unreachable

    /// Whether a check has reached a definite outcome.
    public var isResolved: Bool { self == .reachable || self == .unreachable }
}

/// Rejects results from checks that belong to an earlier connection or retry.
public struct ReachabilityState: Sendable, Equatable {
    /// The last published state, initially unknown.
    public private(set) var phase: ServerReachability
    private var probeID: UUID?
    private var previous: ServerReachability

    /// Whether the last finished check failed. A server that is gone stays gone while it is looked for again: only an
    /// answer brings it back.
    public var isUnreachable: Bool { phase == .unreachable || (phase == .checking && previous == .unreachable) }

    /// Creates a state without inferring failure from a missing connection.
    public init(phase: ServerReachability = .unknown) {
        self.phase = phase
        previous = phase
    }

    /// Starts a check and returns the identity required to complete it.
    public mutating func beginChecking() -> UUID {
        if phase != .checking { previous = phase }
        let id = UUID()
        probeID = id
        phase = .checking
        return id
    }

    /// Publishes a matching result; cancellation restores the preceding state.
    public mutating func complete(_ reachable: Bool?, probeID: UUID) {
        guard self.probeID == probeID else { return }
        self.probeID = nil
        phase = reachable.map { $0 ? .reachable : .unreachable } ?? previous
        previous = phase
    }

    /// Adopts a completed account probe while allowing an ongoing check to finish normally.
    public mutating func resolve(_ phase: ServerReachability) {
        guard phase.isResolved else { return }
        self.phase = phase
        previous = phase
    }
}

/// Chooses the first screen only after the persisted session and its server are ready.
public enum AppLaunchGate {
    /// A screen that can be shown after evaluating launch readiness.
    public enum Destination: Sendable, Equatable {
        case waiting, onboarding, main
    }

    /// Cached capabilities satisfy readiness even while a newer check is running.
    public static func destination(
        databaseReady: Bool, accountsLoaded: Bool, hasAccounts: Bool,
        reachability: ServerReachability, capabilitiesKnown: Bool
    ) -> Destination {
        guard databaseReady, accountsLoaded else { return .waiting }
        guard hasAccounts else { return .onboarding }
        guard reachability.isResolved, capabilitiesKnown else { return .waiting }
        return .main
    }
}
