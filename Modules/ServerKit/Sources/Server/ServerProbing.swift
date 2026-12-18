import Foundation
import SongbirdModels

/// Probes unauthenticated server addresses for identity and protocol metadata. Backends derive a stable
/// identity when their protocol does not expose one. Candidate address normalization is separate.
public protocol ServerProbing: Sendable {
    /// Reads public identity, product and protocol metadata without sending listener credentials.
    func probe(
        at address: URL, timeout: TimeInterval, securityPolicy: TransportSecurityPolicy, reuseVerified: Bool
    ) async throws -> ServerProbeResult
    /// Reads public identity information for one address under the supplied transport policy.
    func summary(
        at address: URL, timeout: TimeInterval, securityPolicy: TransportSecurityPolicy, reuseVerified: Bool
    ) async throws -> ServerSummary
    /// Finds the first reachable address, optionally requiring a previously known server identity.
    func firstReachable(
        _ candidates: [URL], timeout: TimeInterval, securityPolicy: TransportSecurityPolicy, serverId: String?,
        reuseVerified: Bool
    ) async throws -> ServerSummary
    /// Copies this probe so that it sends the listener's own headers, for a server behind a protected address.
    func withCustomHeaders(_ headers: CustomHeaders) -> any ServerProbing
}

extension ServerProbing {
    /// A probe that takes no headers of the listener's, such as Subsonic's or a test's stand-in, stays as it is.
    public func withCustomHeaders(_ headers: CustomHeaders) -> any ServerProbing { self }

    /// Reads public protocol metadata using the usual timeout and transport policy.
    public func probe(
        at address: URL, timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy()
    ) async throws -> ServerProbeResult {
        try await probe(at: address, timeout: timeout, securityPolicy: securityPolicy, reuseVerified: false)
    }

    /// Probes one address using the usual timeout.
    public func summary(
        at address: URL, securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(),
        reuseVerified: Bool = false
    ) async throws -> ServerSummary {
        try await summary(at: address, timeout: 6, securityPolicy: securityPolicy, reuseVerified: reuseVerified)
    }

    /// Probes one address without reusing an earlier verification.
    public func summary(
        at address: URL, timeout: TimeInterval, securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy()
    ) async throws -> ServerSummary {
        try await summary(at: address, timeout: timeout, securityPolicy: securityPolicy, reuseVerified: false)
    }

    /// Probes one address with the default transport policy.
    public func summary(at address: URL, timeout: TimeInterval, reuseVerified: Bool) async throws -> ServerSummary {
        try await summary(
            at: address, timeout: timeout, securityPolicy: TransportSecurityPolicy(), reuseVerified: reuseVerified)
    }

    /// Finds an address without reusing an earlier verification.
    public func firstReachable(
        _ candidates: [URL], timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(), serverId: String? = nil
    ) async throws -> ServerSummary {
        try await firstReachable(
            candidates, timeout: timeout, securityPolicy: securityPolicy, serverId: serverId, reuseVerified: false)
    }

    /// Finds an address without requiring a previously known server identity.
    public func firstReachable(
        _ candidates: [URL], timeout: TimeInterval = 6,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(), reuseVerified: Bool
    ) async throws -> ServerSummary {
        try await firstReachable(
            candidates, timeout: timeout, securityPolicy: securityPolicy, serverId: nil, reuseVerified: reuseVerified)
    }

    /// Finds a known server using the usual timeout and default transport policy.
    public func firstReachable(
        _ candidates: [URL], serverId: String?, reuseVerified: Bool
    ) async throws -> ServerSummary {
        try await firstReachable(
            candidates, timeout: 6, securityPolicy: TransportSecurityPolicy(), serverId: serverId,
            reuseVerified: reuseVerified)
    }

    /// Finds a known server using the default transport policy.
    public func firstReachable(
        _ candidates: [URL], timeout: TimeInterval, serverId: String?, reuseVerified: Bool
    ) async throws -> ServerSummary {
        try await firstReachable(
            candidates, timeout: timeout, securityPolicy: TransportSecurityPolicy(), serverId: serverId,
            reuseVerified: reuseVerified)
    }

    /// Finds a known server using the usual timeout.
    public func firstReachable(
        _ candidates: [URL], securityPolicy: TransportSecurityPolicy, serverId: String?, reuseVerified: Bool
    ) async throws -> ServerSummary {
        try await firstReachable(
            candidates, timeout: 6, securityPolicy: securityPolicy, serverId: serverId, reuseVerified: reuseVerified)
    }
}
