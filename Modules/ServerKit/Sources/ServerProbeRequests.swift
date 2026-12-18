import Foundation
import SongbirdModels

/// Shares public probes across address selection and reachability without retaining failed checks.
actor ServerProbeRequests {
    static let shared = ServerProbeRequests()

    struct Key: Hashable, Sendable {
        let address: URL
        let session: URLSession
        let securityPolicy: TransportSecurityPolicy
        /// A check made with other headers is another check: one that failed without them says nothing about one
        /// made with them.
        var customHeaders = CustomHeaders()
    }

    private struct Verification {
        let id: UUID
        var result: ServerProbeResult?
        var lastUsed = ContinuousClock.now
    }

    private let flights = AllstarrRequestFlights()
    private var verifications: [Key: Verification] = [:]

    func probe(
        for key: Key, reuseVerified: Bool,
        load: @escaping @Sendable () async throws -> ServerProbeResult
    ) async throws -> ServerProbeResult {
        try Task.checkCancellation()
        if reuseVerified, let result = verifications[key]?.result { return result }
        let id: UUID
        if let verification = verifications[key] {
            id = verification.id
            verifications[key]?.result = nil
            verifications[key]?.lastUsed = .now
        } else {
            if verifications.count >= 64,
                let oldest = verifications.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key
            {
                verifications[oldest] = nil
            }
            id = UUID()
            verifications[key] = Verification(id: id)
        }
        let flight = AllstarrRequestFlights.Key(
            scope: .init(
                baseURL: key.address, userId: "", deviceId: "", authorization: "",
                transport: .object(ObjectIdentifier(key.session))
            ),
            operation: "publicInfo", arguments: [id.uuidString], type: ObjectIdentifier(ServerProbeResult.self)
        )
        let result = try await flights.value(for: flight) { [self] in
            let result = try await load()
            await remember(result, for: key, id: id)
            return result
        }
        remember(result, for: key, id: id)
        return result
    }

    private func remember(_ result: ServerProbeResult, for key: Key, id: UUID) {
        guard !Task.isCancelled, verifications[key]?.id == id else { return }
        verifications[key]?.result = result
    }
}
