import Foundation
import Network
import Observation
import ServerKit
import SongbirdModels

/// The listening-history services available for a Jellyfin account.
public enum ScrobblingService: String, CaseIterable, Codable, Sendable, Identifiable {
    case listenBrainz

    /// Stable identifier for service rows.
    public var id: String { rawValue }

    /// The service's display name.
    public var name: String {
        switch self {
        case .listenBrainz: "ListenBrainz"
        }
    }
}

/// Account-scoped connections observed by Settings and the playback observer.
@MainActor
@Observable
public final class ScrobblingManager {
    /// The shared connection state; secrets remain in the Keychain.
    public static let shared = ScrobblingManager()

    /// Connected service usernames, indexed by the local server account.
    public private(set) var connections: [UUID: [ScrobblingService: String]] = [:]
    /// Connected services that no longer take the saved sign-in (its token was reset), by account. Finished listens
    /// wait until the listener connects again.
    public private(set) var refusedSignIns: [UUID: Set<ScrobblingService>] = [:]
    @ObservationIgnored let delivery = ScrobblingDelivery()
    @ObservationIgnored private var revisions: [UUID: UUID] = [:]
    @ObservationIgnored private var operations: [UUID: [ScrobblingService: UUID]] = [:]

    private init() {
        Task { [delivery, weak self] in
            await delivery.onSignInAnswer { [weak self] service, accountID, isAccepted in
                await self?.signInAnswered(service, accountID: accountID, isAccepted: isAccepted)
            }
        }
    }

    private func signInAnswered(_ service: ScrobblingService, accountID: UUID, isAccepted: Bool) {
        guard refusedSignIns[accountID, default: []].contains(service) == isAccepted else { return }
        if isAccepted {
            refusedSignIns[accountID]?.remove(service)
        } else if connections[accountID]?[service] != nil {
            refusedSignIns[accountID, default: []].insert(service)
        }
    }

    /// Restores service usernames from the account's Keychain entries.
    public func load(accountID: UUID) async throws {
        let revision = revisions[accountID]
        let names = try await delivery.usernames(accountID: accountID)
        guard revisions[accountID] == revision else { return }
        connections[accountID] = names
    }

    /// Validates and securely saves a ListenBrainz user token for this account.
    public func connectListenBrainz(token: String, accountID: UUID) async throws {
        let operation = begin(.listenBrainz, accountID: accountID)
        let username = try await delivery.connectListenBrainz(token: token, accountID: accountID)
        guard operations[accountID]?[.listenBrainz] == operation else { return }
        connections[accountID, default: [:]][.listenBrainz] = username
        refusedSignIns[accountID]?.remove(.listenBrainz)
    }

    /// Removes a service's credentials and pending submissions for this account.
    public func disconnect(_ service: ScrobblingService, accountID: UUID) async throws {
        let operation = begin(service, accountID: accountID)
        try await delivery.disconnect(service, accountID: accountID)
        guard operations[accountID]?[service] == operation else { return }
        connections[accountID]?[service] = nil
        refusedSignIns[accountID]?.remove(service)
    }

    /// Takes every service's sign-in, and the listens not sent yet, with an account that signs out.
    public func signOut(accountID: UUID) async throws {
        for service in ScrobblingService.allCases { try await disconnect(service, accountID: accountID) }
    }

    private func begin(_ service: ScrobblingService, accountID: UUID) -> UUID {
        let operation = UUID()
        revisions[accountID] = operation
        operations[accountID, default: [:]][service] = operation
        return operation
    }
}

private struct ScrobblingCredential: Codable, Sendable {
    let id: UUID
    let username: String
    let token: String
}

struct ScrobblingListen: Codable, Sendable {
    let id: UUID
    let track: PlayableTrack
    let startedAt: Date
}

private struct PendingScrobble: Codable, Sendable {
    let id: UUID
    let accountID: UUID
    let service: ScrobblingService
    let credentialID: UUID
    let listen: ScrobblingListen
}

private enum ScrobblingError: LocalizedError {
    case invalidToken, rejected, unavailable

    var errorDescription: String? {
        switch self {
        case .invalidToken: "The service didn't accept your sign-in. Connect again to keep scrobbling."
        case .rejected: "The service didn't accept this. Try again."
        case .unavailable: "The service isn't available. Try again."
        }
    }
}

actor ScrobblingDelivery {
    private let http = ScrobblingHTTP()
    private let queueURL: URL
    private let store: @Sendable (ScrobblingService) -> any TokenStore
    private var pending: [PendingScrobble] = []
    private var queueIsLoaded = false
    private var activeAccountID: UUID?
    private var flushing = false
    private var retryTask: Task<Void, Never>?
    private var retrySeconds: Double = 30
    private var monitor: NWPathMonitor?
    private var networkRoute: NetworkRoute?
    private var operations: [UUID: [ScrobblingService: UUID]] = [:]
    private var signInAnswered: (@Sendable (ScrobblingService, UUID, Bool) async -> Void)?

    init(
        queueURL: URL = URL.applicationSupportDirectory
            .appending(path: "Songbird/Scrobbling", directoryHint: .isDirectory)
            .appending(path: "pending.json"),
        store: @escaping @Sendable (ScrobblingService) -> any TokenStore = {
            KeychainTokenStore(service: "me.joshpatra.songbird.scrobbling.\($0.rawValue)")
        }
    ) {
        self.queueURL = queueURL
        self.store = store
    }

    deinit {
        retryTask?.cancel()
        monitor?.cancel()
    }

    /// Told whether a service took the account's saved sign-in, each time one says so.
    func onSignInAnswer(_ answered: @escaping @Sendable (ScrobblingService, UUID, Bool) async -> Void) {
        signInAnswered = answered
    }

    func usernames(accountID: UUID) throws -> [ScrobblingService: String] {
        var names: [ScrobblingService: String] = [:]
        for service in ScrobblingService.allCases {
            names[service] = try credential(service, accountID: accountID)?.username
        }
        return names
    }

    func connectListenBrainz(token: String, accountID: UUID) async throws -> String {
        let operation = begin(.listenBrainz, accountID: accountID)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw ScrobblingError.invalidToken }
        let username = try await http.validateListenBrainz(token)
        guard operations[accountID]?[.listenBrainz] == operation, !Task.isCancelled else { throw CancellationError() }
        // Signing in again as the same listener keeps the listens that waited for it; another's are not theirs.
        let earlier = try? credential(.listenBrainz, accountID: accountID)
        let id = earlier?.username == username ? earlier?.id : nil
        try save(
            ScrobblingCredential(id: id ?? UUID(), username: username, token: token), service: .listenBrainz,
            accountID: accountID)
        retrySeconds = 30
        Task { await retry() }
        return username
    }

    func disconnect(_ service: ScrobblingService, accountID: UUID) throws {
        _ = begin(service, accountID: accountID)
        try store(service).removeToken(for: accountID)
        try loadQueue()
        pending.removeAll { $0.accountID == accountID && $0.service == service }
        try persistQueue()
    }

    func activate(accountID: UUID?) async {
        activeAccountID = accountID
        guard accountID != nil else {
            retryTask?.cancel()
            retryTask = nil
            monitor?.cancel()
            monitor = nil
            networkRoute = nil
            return
        }
        if monitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let route = NetworkRoute(path)
                Task { await self?.networkReported(route) }
            }
            monitor.start(queue: DispatchQueue(label: "me.joshpatra.songbird.scrobbling"))
            self.monitor = monitor
        }
        Task { await flush() }
    }

    func nowPlaying(
        _ listen: ScrobblingListen, accountID: UUID, services: Set<ScrobblingService>
    ) async -> Set<ScrobblingService> {
        var delivered: Set<ScrobblingService> = []
        for service in services {
            guard activeAccountID == accountID, !Task.isCancelled else { break }
            do {
                guard let credential = try credential(service, accountID: accountID) else { continue }
                try await http.submit(listen, service: service, token: credential.token, nowPlaying: true)
                delivered.insert(service)
                await signInAnswered?(service, accountID, true)
            } catch ScrobblingError.invalidToken {
                await signInAnswered?(service, accountID, false)
            } catch {
                // Now-playing updates expire; only completed listens are persisted for retry.
            }
        }
        return delivered
    }

    func enqueue(_ listen: ScrobblingListen, accountID: UUID, services: Set<ScrobblingService>) async throws {
        try loadQueue()
        for service in services {
            guard let credential = try credential(service, accountID: accountID) else { continue }
            guard
                !pending.contains(where: {
                    $0.accountID == accountID && $0.service == service && $0.credentialID == credential.id
                        && $0.listen.id == listen.id
                })
            else { continue }
            pending.append(
                PendingScrobble(
                    id: UUID(), accountID: accountID, service: service,
                    credentialID: credential.id, listen: listen
                ))
        }
        do { try persistQueue() } catch {
            scheduleRetry()
            throw error
        }
        Task { await flush() }
    }

    private func networkReported(_ route: NetworkRoute) async {
        guard route != networkRoute else { return }
        networkRoute = route
        if route.isConnected { await retry() }
    }

    private func retry() async {
        retryTask?.cancel()
        retryTask = nil
        await flush()
    }

    private func flush() async {
        guard !flushing, let accountID = activeAccountID else { return }
        flushing = true
        defer {
            flushing = false
            if activeAccountID != accountID, activeAccountID != nil {
                Task { await flush() }
            }
        }
        do {
            try loadQueue()
            try persistQueue()
            var needsRetry = false
            var failedServices: Set<ScrobblingService> = []
            var attempted: Set<UUID> = []
            while activeAccountID == accountID {
                // Re-read after each batch so arrivals during a request are not stranded.
                let batch = pending.filter {
                    $0.accountID == accountID && !attempted.contains($0.id) && !failedServices.contains($0.service)
                }
                guard !batch.isEmpty else { break }
                for item in batch {
                    guard activeAccountID == accountID else { return }
                    attempted.insert(item.id)
                    guard !failedServices.contains(item.service) else { continue }
                    guard let credential = try credential(item.service, accountID: accountID),
                        credential.id == item.credentialID
                    else {
                        pending.removeAll { $0.id == item.id }
                        try persistQueue()
                        continue
                    }
                    do {
                        try await http.submit(
                            item.listen, service: item.service, token: credential.token, nowPlaying: false)
                        pending.removeAll { $0.id == item.id }
                        try persistQueue()
                        await signInAnswered?(item.service, accountID, true)
                    } catch ScrobblingError.invalidToken {
                        // Asking again can't help until the listener connects again: the listens wait for that.
                        failedServices.insert(item.service)
                        await signInAnswered?(item.service, accountID, false)
                    } catch ScrobblingError.rejected {
                        // Invalid metadata or an expired timestamp cannot succeed on retry.
                        pending.removeAll { $0.id == item.id }
                        try persistQueue()
                    } catch {
                        needsRetry = true
                        failedServices.insert(item.service)
                    }
                }
            }
            if needsRetry { scheduleRetry() } else { retrySeconds = 30 }
        } catch {
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        let seconds = retrySeconds
        retrySeconds = min(3_600, retrySeconds * 2)
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            await self?.retry()
        }
    }

    private func credential(_ service: ScrobblingService, accountID: UUID) throws -> ScrobblingCredential? {
        guard let value = try store(service).token(for: accountID) else { return nil }
        return try JSONDecoder().decode(ScrobblingCredential.self, from: Data(value.utf8))
    }

    private func begin(_ service: ScrobblingService, accountID: UUID) -> UUID {
        let operation = UUID()
        operations[accountID, default: [:]][service] = operation
        return operation
    }

    private func save(_ credential: ScrobblingCredential, service: ScrobblingService, accountID: UUID) throws {
        let data = try JSONEncoder().encode(credential)
        try store(service).setToken(String(decoding: data, as: UTF8.self), for: accountID)
    }

    private func loadQueue() throws {
        guard !queueIsLoaded else { return }
        if FileManager.default.fileExists(atPath: queueURL.path) {
            let saved = try Data(contentsOf: queueURL)
            // Nothing can be sent from a file that doesn't read, such as one with a service the app no longer has. Kept,
            // it would hold up every later listen, and signing out.
            pending = (try? JSONDecoder().decode([PendingScrobble].self, from: saved)) ?? []
        }
        queueIsLoaded = true
    }

    private func persistQueue() throws {
        try FileManager.default.createDirectory(
            at: queueURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(pending).write(to: queueURL, options: .atomic)
    }
}

private struct ScrobblingHTTP: Sendable {
    private let session = URLSession(configuration: URLSessionConfiguration.ephemeral.gatedByOfflineMode())

    func validateListenBrainz(_ token: String) async throws -> String {
        struct Validation: Decodable {
            let valid: Bool
            let user_name: String?
        }
        var request = URLRequest(url: URL(string: "https://api.listenbrainz.org/1/validate-token")!)
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        let data = try await send(request)
        let validation = try JSONDecoder().decode(Validation.self, from: data)
        guard validation.valid, let name = validation.user_name, !name.isEmpty else {
            throw ScrobblingError.invalidToken
        }
        return name
    }

    func submit(_ listen: ScrobblingListen, service: ScrobblingService, token: String, nowPlaying: Bool) async throws {
        switch service {
        case .listenBrainz:
            struct Metadata: Encodable {
                let artist_name: String
                let track_name: String
                let release_name: String?
            }
            struct Listen: Encodable {
                let listened_at: Int?
                let track_metadata: Metadata
            }
            struct Submission: Encodable {
                let listen_type: String
                let payload: [Listen]
            }
            let payload = Submission(
                listen_type: nowPlaying ? "playing_now" : "single",
                payload: [
                    Listen(
                        listened_at: nowPlaying ? nil : Int(listen.startedAt.timeIntervalSince1970),
                        track_metadata: Metadata(
                            artist_name: listen.track.artist, track_name: listen.track.title,
                            release_name: listen.track.album)
                    )
                ])
            var request = URLRequest(url: URL(string: "https://api.listenbrainz.org/1/submit-listens")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONEncoder().encode(payload)
            _ = try await send(request)
        }
    }

    private static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return "Songbird/\(version ?? "1.0") (https://github.com/SoPat712/songbird)"
    }()

    private func send(_ request: URLRequest) async throws -> Data {
        var request = request
        request.timeoutInterval = 20
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await TransportSecurityPolicy().data(for: request, session: session)
        guard let response = response as? HTTPURLResponse else { throw ScrobblingError.unavailable }
        switch response.statusCode {
        case 200..<300: return data
        case 401, 403: throw ScrobblingError.invalidToken
        case 408, 429, 500...599: throw ScrobblingError.unavailable
        default: throw ScrobblingError.rejected
        }
    }
}
