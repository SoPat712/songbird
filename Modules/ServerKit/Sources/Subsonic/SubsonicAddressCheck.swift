import Foundation
import SongbirdModels
import SubsonicAPI

/// Whether another address reaches the server of a saved Subsonic account.
///
/// Subsonic has no server identity to compare, so the address has to answer as the same product, take the account's
/// sign-in and, when the server can be asked at its present address too, hold the same albums. The product is
/// compared first: nothing signed goes to an address that is something else.
struct SubsonicAddressCheck: Sendable {
    let account: Account
    let credentials: SubsonicCredentials
    let productName: String?
    /// The account's connection at the address in use, or nil while none answers.
    let current: SubsonicConnection?
    let securityPolicy: TransportSecurityPolicy
    let transport: (any HTTPTransport)?
    /// The account's own headers, which a protected address wants before it lets the server answer.
    var customHeaders = CustomHeaders()
    var timeout: TimeInterval = 6

    private enum Result: Sendable {
        case same(ServerSummary)
        case different
        case unreachable
    }

    /// The first address that reaches the account's server, named as that server.
    func firstMatch(among candidates: [URL]) async throws -> ServerSummary {
        try await withThrowingTaskGroup(of: Result.self) { group in
            for address in candidates { group.addTask { try await check(address) } }
            var answered = false
            for try await result in group {
                switch result {
                case .same(let summary):
                    group.cancelAll()
                    return summary
                case .different: answered = true
                case .unreachable: break
                }
            }
            throw answered ? AccountManager.AddressError.differentServer : AccountManager.AddressError.unreachable
        }
    }

    private func check(_ address: URL) async throws -> Result {
        let info: SubsonicServerInfo
        do {
            info = try await SubsonicServerProbe(transport: transport, customHeaders: customHeaders)
                .details(at: address, timeout: timeout, securityPolicy: securityPolicy)
        } catch SubsonicLibraryError.notSubsonic {
            return .different
        } catch {
            try Task.checkCancellation()
            return .unreachable
        }
        // Named the way a saved account names it, also when the server gives no name of its own.
        let found = DetectedMusicServer(
            summary: info.summary, kind: .subsonic, productName: info.serverType, isOpenSubsonic: info.isOpenSubsonic)
        if let productName, found.productName.caseInsensitiveCompare(productName) != .orderedSame {
            return .different
        }
        let connection: SubsonicConnection
        do {
            connection = try await SubsonicAuthClient(
                transport: transport, securityPolicy: securityPolicy, customHeaders: customHeaders
            ).authenticate(at: address, username: account.userId, credentials: credentials)
        } catch {
            try Task.checkCancellation()
            return ServerError.refusesSignIn(error) ? .different : .unreachable
        }
        guard try await holdsTheSameAlbums(connection) else { return .different }
        return .same(
            ServerSummary(
                id: account.serverId, name: account.serverName, version: info.summary.version, address: address))
    }

    /// Two servers of the same product can share a name and password. Their album ids differ; without an answer from
    /// both there is nothing to compare, and the sign-in decides.
    private func holdsTheSameAlbums(_ connection: SubsonicConnection) async throws -> Bool {
        guard let current else { return true }
        async let here = Self.albumIDs(current)
        async let there = Self.albumIDs(connection)
        let (known, found) = await (here, there)
        try Task.checkCancellation()
        guard let known, let found else { return true }
        return known.isEmpty && found.isEmpty || !known.isDisjoint(with: found)
    }

    private static func albumIDs(_ connection: SubsonicConnection) async -> Set<String>? {
        (try? await connection.writingClient.getAlbumList2(type: .alphabeticalByName, size: 20)).map {
            Set($0.map(\.id))
        }
    }
}
