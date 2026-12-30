import Foundation
import Observation
import Persistence
import SongbirdModels
import SubsonicAPI

/// Owns the signed-in accounts: which one is current, which of its addresses to use right now,
/// and which native music backend its server uses.
@MainActor
@Observable
public final class AccountManager {
    public private(set) var accounts: [Account] = []
    public private(set) var currentAccountId: UUID?
    /// The fastest reachable address whose server identity was verified for each account.
    public private(set) var activeAddress: [UUID: URL] = [:]
    /// Last confirmed allstarr capabilities per account, restored from the previous launch.
    public private(set) var capabilities: [UUID: AllstarrCapabilities] = [:]
    /// Profile image tags fetched for saved accounts during this launch.
    public private(set) var userImageTags: [UUID: String] = [:]
    /// Whether saved accounts were read successfully, independently of server availability.
    public private(set) var isLoaded = false
    /// Whether reading saved accounts failed and can be retried without signing out.
    public private(set) var loadFailed = false
    /// Connection checks for saved accounts; a missing connection starts as unknown.
    public private(set) var reachability: [UUID: ReachabilityState] = [:]
    /// The capabilities used to choose tabs at launch, before background revalidation.
    public private(set) var launchCapabilities: [UUID: AllstarrCapabilities] = [:]
    /// Accounts with cached capabilities or a completed initial detection attempt.
    public private(set) var knownCapabilities: Set<UUID> = []
    /// Accounts awaiting complete local cleanup; they cannot make requests or be selected.
    public private(set) var pendingSignOuts: Set<UUID> = []
    /// Cleanup failures that can be retried by signing out the same account again.
    public private(set) var signOutFailures: [UUID: String] = [:]
    /// Accounts whose server answers but can't be used until the listener does something about it. Set once the server
    /// has confirmed it, cleared by signing in again or by a check that finds the account well.
    public private(set) var issues: [UUID: AccountIssue] = [:]
    /// Completes shared account cleanup before removing credentials; failures keep sign-out retryable.
    @ObservationIgnored public var prepareForSignOut: (@MainActor @Sendable (UUID) async throws -> Void)?
    /// The playlists each account hid from Library on this device, which its connections carry.
    public let hiddenPlaylists: HiddenPlaylists

    public let identity: ClientIdentity
    /// Headers by token; see `authorizationHeader(token:)`.
    @ObservationIgnored private var authorizationHeaders: [String: String] = [:]
    public let auth: any ServerAuthenticating
    private let database: AppDatabase
    private let tokens: CachedTokenStore
    private let probe: any ServerProbing
    private let detector: AllstarrDetector
    /// Reads and writes of the listener's own allstarr settings; tests point it at their server.
    private let listenerSession: URLSession
    @ObservationIgnored var serverSignOutDelay: Duration = .seconds(2)
    @ObservationIgnored private(set) var serverSignOut: Task<Void, Never>?
    @ObservationIgnored private var musicLibrarySyncs: [UUID: Task<Void, Never>] = [:]
    private let signInAuth: any ServerAuthenticating
    private let subsonicTransport: (any HTTPTransport)?
    private var serverMetadata: [UUID: MusicServerMetadata] = [:]
    private var savedMusicCapabilities: [UUID: MusicServerCapabilities] = [:]
    private var refreshes: [UUID: UUID] = [:]
    private var credentialGenerations: [UUID: UUID] = [:]
    /// The listener's own request headers for accounts whose server sits behind a protected address, read from the
    /// Keychain with their tokens. Connections of either kind carry them (`customHeaders`).
    private var customHeaderValues: [UUID: CustomHeaders] = [:]
    /// Accounts marked in the database as having custom headers in the Keychain. Only they are looked up there, so
    /// an account without any costs no second Keychain read at launch and no second removal when it signs out.
    @ObservationIgnored private var customHeaderAccounts: Set<UUID> = []
    @ObservationIgnored private var customHeaderWrites: [UUID: Task<Void, any Error>] = [:]
    /// The certificates the listener chose to trust for accounts whose server iOS doesn't vouch for (a self-signed
    /// certificate, or one signed by a private authority), read from the Keychain with their tokens. `serverTrust`
    /// is told of them, and every session asks it before it lets such a server through.
    private var trustedCertificateValues: [UUID: ServerTrustPins] = [:]
    /// Accounts marked in the database as having trusted certificates in the Keychain, as for custom headers.
    @ObservationIgnored private var trustedCertificateAccounts: Set<UUID> = []
    @ObservationIgnored private var trustedCertificateWrites: [UUID: Task<Void, any Error>] = [:]
    /// Where the sessions look up what is trusted; tests give their own, apart from the app's.
    private let serverTrust: ServerTrust
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var capabilitySaveTask: Task<Void, Never>?
    @ObservationIgnored private var loadedUserImages: Set<UUID> = []
    @ObservationIgnored private var userImageTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var addressChecks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var subsonicConnections: [UUID: SubsonicAccountSnapshot] = [:]
    @ObservationIgnored private var credentialWrites: [UUID: Task<PreviousCredentials, any Error>] = [:]
    @ObservationIgnored private var credentialRollbacks: [UUID: Task<Void, any Error>] = [:]
    @ObservationIgnored private var savingAccounts: Set<AccountSignInIdentity> = []
    @ObservationIgnored private var committedRefreshes: [UUID: CommittedAccountRefresh] = [:]
    @ObservationIgnored private var signInWatches: [UUID: SignInWatch] = [:]
    @ObservationIgnored private var signInChecks: [UUID: Task<Void, Never>] = [:]
    /// When the server last took an account's sign-in after some request was refused, so one route that always
    /// answers 401 doesn't ask about the sign-in again and again.
    @ObservationIgnored private var signInConfirmed: [UUID: ContinuousClock.Instant] = [:]
    /// How many checks in a row found no server, which gives the next one longer.
    @ObservationIgnored private var missedChecks: [UUID: Int] = [:]

    public init(
        database: AppDatabase,
        tokens: any TokenStore,
        identity: ClientIdentity,
        auth: any ServerAuthenticating,
        probe: any ServerProbing = ServerProbe(),
        detector: AllstarrDetector = AllstarrDetector(),
        hiddenPlaylists: HiddenPlaylists = HiddenPlaylists(),
        subsonicTransport: (any HTTPTransport)? = nil,
        listenerSession: URLSession = .api,
        serverTrust: ServerTrust = .shared
    ) {
        self.listenerSession = listenerSession
        self.serverTrust = serverTrust
        self.database = database
        self.tokens = CachedTokenStore(tokens)
        self.identity = identity
        self.signInAuth = auth
        self.auth = auth.withTransportSecurityPolicy(TransportSecurityPolicy())
        self.probe = probe
        self.detector = detector
        self.hiddenPlaylists = hiddenPlaylists
        self.subsonicTransport = subsonicTransport
        hiddenPlaylists.didChange = { [weak self] accountId in self?.invalidateLibraryReads(for: accountId) }
    }

    public var currentAccount: Account? {
        accounts.first { $0.id == currentAccountId }
    }

    public var currentCapabilities: AllstarrCapabilities? {
        currentAccountId.flatMap { capabilities[$0] }
    }

    /// The active account's native protocol, when an account is selected.
    public var currentServerKind: MusicServerKind? {
        currentAccountId.map { serverKind(for: $0) }
    }

    /// Restores older accounts as Jellyfin or allstarr when no explicit backend was saved.
    public func serverKind(for accountId: UUID) -> MusicServerKind {
        if let kind = serverMetadata[accountId]?.kind { return kind }
        if accounts.first(where: { $0.id == accountId })?.serverId.hasPrefix("subsonic-") == true { return .subsonic }
        if StoredSubsonicCredentials.isStoredCredential(tokens.cachedToken(for: accountId)) { return .subsonic }
        return accounts.first(where: { $0.id == accountId })?.isAllstarr == true ? .allstarr : .jellyfin
    }

    /// Public product metadata restored for a saved account, without its credentials.
    public func detectedServer(for accountId: UUID) -> DetectedMusicServer? {
        guard let account = accounts.first(where: { $0.id == accountId }),
            let address = activeAddress[accountId] ?? account.addresses.first
        else { return nil }
        return serverMetadata[accountId]?.detectedServer(for: account, address: address)
            ?? DetectedMusicServer(
                summary: ServerSummary(id: account.serverId, name: account.serverName, version: nil, address: address),
                kind: serverKind(for: accountId)
            )
    }

    /// The current native connection, carrying the same account and filter identity as the library.
    public var currentMusicConnection: MusicAccountConnection? {
        currentAccountId.flatMap { musicConnection(for: $0) }
    }

    /// The selected account's last confirmed features, retained when its server is offline.
    public var currentMusicCapabilities: MusicServerCapabilities? {
        currentAccountId.flatMap { musicCapabilities(for: $0) }
    }

    /// The last confirmed features for an account, independent of its active address and folder filters.
    public func musicCapabilities(for accountId: UUID) -> MusicServerCapabilities? {
        guard !pendingSignOuts.contains(accountId), accounts.contains(where: { $0.id == accountId }) else { return nil }
        return savedMusicCapabilities[accountId]
            ?? (serverKind(for: accountId) == .subsonic ? nil : MusicCapabilitySnapshot.jellyfin)
    }

    /// The current account's connection check, without treating absence as failure.
    public var currentReachability: ServerReachability {
        currentAccountId.flatMap { reachability[$0]?.phase } ?? .unknown
    }

    /// What keeps the current account from working although its server answers, or nil.
    public var currentIssue: AccountIssue? {
        currentAccountId.flatMap { issues[$0] }
    }

    /// Whether launch may use the cached or initially resolved capability decision.
    public var currentCapabilitiesKnown: Bool {
        currentAccountId.map { knownCapabilities.contains($0) } ?? false
    }

    /// Shares the initial saved-account load, then checks the current one's server.
    /// Launch can use cached capabilities while their revalidation continues in the background.
    public func load(waitForCapabilityRefresh: Bool = true) async {
        if let loadTask {
            await loadTask.value
            return
        }
        guard !isLoaded else { return }
        loadFailed = false
        let task = Task {
            defer { loadTask = nil }
            let result = await Task.detached { [database, tokens] in
                Result {
                    let saved = try database.accounts()
                    let selected = try database.currentAccountId
                    let pending = try database.setting([UUID].self, forKey: Self.pendingSignOutsKey) ?? []
                    var cached: [UUID: AllstarrCapabilities] = [:]
                    var known: Set<UUID> = []
                    var metadata: [UUID: MusicServerMetadata] = [:]
                    var musicFeatures: [UUID: MusicServerCapabilities] = [:]
                    var headers: [UUID: CustomHeaders] = [:]
                    var marked: Set<UUID> = []
                    var trusted: [UUID: ServerTrustPins] = [:]
                    var trustMarked: Set<UUID> = []
                    for account in saved {
                        if let value = try? database.setting(
                            MusicServerMetadata.self, forKey: Self.serverMetadataKey(for: account.id))
                        {
                            metadata[account.id] = value
                            if value.kind == .subsonic { known.insert(account.id) }
                        }
                        let isSubsonic =
                            metadata[account.id]?.kind == .subsonic
                            || (metadata[account.id] == nil && account.serverId.hasPrefix("subsonic-"))
                        if isSubsonic { known.insert(account.id) }
                        let hasHeaders =
                            (try? database.setting(Bool.self, forKey: Self.customHeadersKey(for: account.id))) == true
                        if hasHeaders { marked.insert(account.id) }
                        // Any kind of server can have a certificate iOS doesn't trust, Subsonic's too.
                        let hasTrust =
                            (try? database.setting(
                                Bool.self, forKey: Self.trustedCertificatesKey(for: account.id)
                            )) == true
                        if hasTrust { trustMarked.insert(account.id) }
                        if !pending.contains(account.id) {
                            let storageId =
                                isSubsonic ? StoredSubsonicCredentials.storageID(for: account.id) : account.id
                            _ = try? tokens.token(for: storageId)
                            if hasHeaders,
                                let stored = try? tokens.token(for: StoredCustomHeaders.storageID(for: account.id))
                            {
                                headers[account.id] = StoredCustomHeaders.decode(stored)
                            }
                            if hasTrust,
                                let stored = try? tokens.token(for: StoredServerTrust.storageID(for: account.id))
                            {
                                trusted[account.id] = StoredServerTrust.decode(stored)
                            }
                        }
                        if let value = try? database.setting(
                            MusicCapabilitySnapshot.self, forKey: Self.musicCapabilitiesKey(for: account.id)
                        ) {
                            musicFeatures[account.id] = value.capabilities
                        }
                        if let value = try? database.setting(
                            AllstarrCapabilities.self, forKey: Self.capabilitiesKey(for: account.id)
                        ) {
                            cached[account.id] = value
                            known.insert(account.id)
                        }
                        if (try? database.setting(Bool.self, forKey: Self.capabilitiesKnownKey(for: account.id)))
                            == true
                        {
                            known.insert(account.id)
                        }
                    }
                    return (
                        saved, selected, cached, pending, known, metadata, musicFeatures, headers, marked,
                        SavedTrust(certificates: trusted, marked: trustMarked)
                    )
                }
            }.value
            switch result {
            case .success(
                let (saved, selected, cached, pending, known, metadata, musicFeatures, headers, marked, trust)):
                accounts = saved
                customHeaderValues = headers
                customHeaderAccounts = marked
                trustedCertificateValues = trust.certificates
                trustedCertificateAccounts = trust.marked
                pendingSignOuts = Set(pending)
                // Before the first request of the launch: a server with a pinned certificate answers nothing
                // until the sessions know its pin.
                for account in saved { publishTrustedCertificates(for: account.id) }
                let selectable = saved.filter { !pendingSignOuts.contains($0.id) }
                currentAccountId = selectable.first { $0.id == selected }?.id ?? selectable.first?.id
                OfflineGate.follow(account: currentAccountId)
                capabilities = cached
                launchCapabilities = cached
                knownCapabilities = known
                serverMetadata = metadata
                savedMusicCapabilities = musicFeatures
                for (id, value) in metadata where value.kind == .subsonic {
                    setCapabilities(nil, for: id)
                    launchCapabilities[id] = nil
                }
                isLoaded = true
            case .failure:
                loadFailed = true
                return
            }
            for id in pendingSignOuts { await signOut(id) }
            if let account = currentAccount {
                await refresh(account, waitForCapabilityRefresh: waitForCapabilityRefresh)
            }
            for account in accounts where account.id != currentAccountId && !pendingSignOuts.contains(account.id) {
                addressChecks[account.id] = Task { await resolveSavedAddress(for: account) }
            }
        }
        loadTask = task
        await task.value
    }

    /// Saves a freshly signed-in account and makes it current. `customHeaders` are the ones the sign-in was made
    /// with, for a server behind a protected address; they are kept in the Keychain with the account's token.
    /// `trustedCertificates` are the ones the listener trusted to reach the server at all, kept the same way.
    @discardableResult
    public func addAccount(
        server: ServerSummary, result: SignInResult, allowsInsecureHTTP: Bool = false,
        customHeaders: CustomHeaders = CustomHeaders(), trustedCertificates: ServerTrustPins = ServerTrustPins()
    ) async throws -> Account {
        try await saveAccount(
            server: DetectedMusicServer(summary: server), result: result, allowsInsecureHTTP: allowsInsecureHTTP,
            customHeaders: customHeaders, trustedCertificates: trustedCertificates
        )
    }

    /// Saves a Jellyfin or allstarr sign-in together with its detected product metadata.
    @discardableResult
    public func addAccount(
        server: DetectedMusicServer, result: SignInResult, allowsInsecureHTTP: Bool = false,
        customHeaders: CustomHeaders = CustomHeaders(), trustedCertificates: ServerTrustPins = ServerTrustPins()
    ) async throws -> Account {
        guard server.kind != .subsonic else {
            throw ServerError.unexpected(String(localized: "Sign out and add this server again."))
        }
        return try await saveAccount(
            server: server, result: result, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders,
            trustedCertificates: trustedCertificates
        )
    }

    /// Authenticates with the detected native protocol before storing any account credentials. The sign-in sends
    /// `customHeaders` and saves them with the account.
    /// `trustedCertificates` are saved with an account of any kind. The sign-in itself only gets through to a
    /// server with such a certificate while `ServerTrust` knows the pin, which the sign-in screens see to for as
    /// long as they are up.
    @discardableResult
    public func signIn(
        server: DetectedMusicServer, username: String, password: String, allowsInsecureHTTP: Bool = false,
        customHeaders: CustomHeaders = CustomHeaders(), trustedCertificates: ServerTrustPins = ServerTrustPins()
    ) async throws -> Account {
        if server.kind == .subsonic {
            return try await signInSubsonic(
                server: server, username: username, credentials: .password(password),
                allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders,
                trustedCertificates: trustedCertificates
            )
        }
        let result = try await authentication(
            at: server.summary.address, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders
        ).signIn(at: server.summary.address, username: username, password: password)
        try Task.checkCancellation()
        return try await saveAccount(
            server: server, result: result, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders,
            trustedCertificates: trustedCertificates
        )
    }

    /// Verifies an advertised OpenSubsonic API key before saving the account, with the listener's headers as for a
    /// password.
    @discardableResult
    public func signIn(
        server: DetectedMusicServer, username: String, apiKey: String, allowsInsecureHTTP: Bool = false,
        customHeaders: CustomHeaders = CustomHeaders(), trustedCertificates: ServerTrustPins = ServerTrustPins()
    ) async throws -> Account {
        guard server.kind == .subsonic, server.supportsAPIKey, !apiKey.isEmpty else {
            throw SubsonicLibraryError.apiKeyAuthenticationUnavailable
        }
        return try await signInSubsonic(
            server: server, username: username, credentials: .apiKey(apiKey), allowsInsecureHTTP: allowsInsecureHTTP,
            customHeaders: customHeaders, trustedCertificates: trustedCertificates
        )
    }

    private func signInSubsonic(
        server: DetectedMusicServer, username: String, credentials: SubsonicCredentials, allowsInsecureHTTP: Bool,
        customHeaders: CustomHeaders, trustedCertificates: ServerTrustPins
    ) async throws -> Account {
        let policy = Self.signInPolicy(at: server.summary.address, allowsInsecureHTTP: allowsInsecureHTTP)
        let connection = try await SubsonicAuthClient(
            transport: subsonicTransport, securityPolicy: policy, customHeaders: customHeaders
        ).authenticate(at: server.summary.address, username: username, credentials: credentials)
        try Task.checkCancellation()
        let result = SignInResult(
            serverId: server.summary.id, userId: username, userName: username,
            accessToken: try StoredSubsonicCredentials.encode(credentials)
        )
        let native = connection.serverCapabilities
        let verified = DetectedMusicServer(
            summary: ServerSummary(
                id: server.summary.id, name: server.summary.name,
                version: native?.serverVersion ?? server.summary.version, address: server.summary.address
            ),
            kind: .subsonic, productName: native?.serverType ?? server.productName,
            isOpenSubsonic: native?.isOpenSubsonic ?? server.isOpenSubsonic,
            supportsAPIKey: SubsonicConnection.supports("apiKeyAuthentication", in: native)
        )
        return try await saveAccount(
            server: verified, result: result, allowsInsecureHTTP: allowsInsecureHTTP, verifiedSubsonic: connection,
            customHeaders: customHeaders, trustedCertificates: trustedCertificates
        )
    }

    private func saveAccount(
        server detected: DetectedMusicServer, result: SignInResult, allowsInsecureHTTP: Bool,
        verifiedSubsonic: SubsonicConnection? = nil, customHeaders: CustomHeaders = CustomHeaders(),
        trustedCertificates: ServerTrustPins = ServerTrustPins()
    ) async throws -> Account {
        let server = detected.summary
        guard detected.kind == .subsonic || !StoredSubsonicCredentials.isStoredCredential(result.accessToken) else {
            throw ServerError.unexpected(String(localized: "Sign out and add this server again."))
        }
        let policy = Self.signInPolicy(at: server.address, allowsInsecureHTTP: allowsInsecureHTTP)
        try policy.validate(server.address)
        let approvedHost =
            allowsInsecureHTTP && TransportSecurityPolicy.requiresInsecureHTTPApproval(server.address)
            ? TransportSecurityPolicy.host(for: server.address) : nil
        let draft = Account(
            serverId: result.serverId.isEmpty ? server.id : result.serverId,
            serverName: server.name,
            userId: result.userId,
            userName: result.userName,
            addresses: [server.address],
            isAllstarr: detected.kind == .allstarr,
            allowsInsecureHTTP: approvedHost != nil,
            insecureHTTPHosts: approvedHost.map { [$0] } ?? []
        )
        let signInIdentity = AccountSignInIdentity(serverId: draft.serverId, userId: draft.userId)
        guard savingAccounts.insert(signInIdentity).inserted else {
            throw ServerError.unexpected("A sign-in for this account is already in progress.")
        }
        defer { savingAccounts.remove(signInIdentity) }
        let existing = try database.accounts().first {
            $0.serverId == draft.serverId && $0.userId == draft.userId
        }
        let accountId = existing?.id ?? draft.id
        let storageId = detected.kind == .subsonic ? StoredSubsonicCredentials.storageID(for: accountId) : accountId
        guard !pendingSignOuts.contains(accountId) else {
            throw ServerError.unexpected("Finish signing out of this account before signing in again.")
        }
        let metadata = MusicServerMetadata(detected)
        let previousMetadata = try database.setting(
            MusicServerMetadata.self, forKey: Self.serverMetadataKey(for: accountId))
        // Headers typed at sign-in replace the account's; signing in again without any keeps the ones it has.
        let headersId = StoredCustomHeaders.storageID(for: accountId)
        let newHeaders: String? = try customHeaders.isEmpty ? nil : StoredCustomHeaders.encode(customHeaders)
        let hadHeaders = customHeaderAccounts.contains(accountId)
        if newHeaders != nil {
            // The mark goes down before the secret, so a Keychain item is never there unmarked.
            try database.setSetting(true, forKey: Self.customHeadersKey(for: accountId))
            customHeaderAccounts.insert(accountId)
        }
        // Certificates trusted at sign-in join the account's, host by host; signing in again without any keeps
        // the ones it has. What another account of this listener's trusts at the same address is copied, so this
        // account goes on reaching its server when the other one signs out.
        let trustId = StoredServerTrust.storageID(for: accountId)
        let knownTrust = trustedCertificateValues[accountId] ?? ServerTrustPins()
        let trust = inheritedTrust(at: server.address, besides: accountId)
            .merging(knownTrust).merging(trustedCertificates)
        let newTrust: String? = try trust == knownTrust ? nil : StoredServerTrust.encode(trust)
        let hadTrust = trustedCertificateAccounts.contains(accountId)
        if newTrust != nil {
            try database.setSetting(true, forKey: Self.trustedCertificatesKey(for: accountId))
            trustedCertificateAccounts.insert(accountId)
        }
        // Persist credentials first so a failed Keychain write cannot insert or change an account.
        let write = Task<PreviousCredentials, any Error>.detached { [tokens] in
            let previousToken = try tokens.token(for: storageId)
            // Read only when they are about to be replaced, to put them back should the sign-in fail.
            var previousHeaders: String?
            if newHeaders != nil { previousHeaders = try tokens.token(for: headersId) }
            var previousTrust: String?
            if newTrust != nil { previousTrust = try tokens.token(for: trustId) }
            try tokens.setToken(result.accessToken, for: storageId)
            do {
                if let newHeaders { try tokens.setToken(newHeaders, for: headersId) }
                if let newTrust { try tokens.setToken(newTrust, for: trustId) }
            } catch {
                // None of them changes when one can't be written.
                if let previousToken {
                    try? tokens.setToken(previousToken, for: storageId)
                } else {
                    try? tokens.removeToken(for: storageId)
                }
                // Headers are written before certificates, so they may have gone in before the failure.
                if newHeaders != nil, newTrust != nil {
                    if let previousHeaders {
                        try? tokens.setToken(previousHeaders, for: headersId)
                    } else {
                        try? tokens.removeToken(for: headersId)
                    }
                }
                throw error
            }
            return PreviousCredentials(token: previousToken, headers: previousHeaders, trust: previousTrust)
        }
        credentialWrites[accountId] = write
        defer { credentialWrites[accountId] = nil }
        let previous: PreviousCredentials
        do {
            previous = try await write.value
        } catch {
            if newHeaders != nil, !hadHeaders { forgetCustomHeadersMark(for: accountId) }
            if newTrust != nil, !hadTrust { forgetTrustedCertificatesMark(for: accountId) }
            throw error
        }
        let saved: Account
        do {
            try Task.checkCancellation()
            guard !pendingSignOuts.contains(accountId) else {
                throw ServerError.unexpected("Finish signing out of this account before signing in again.")
            }
            if existing != nil {
                guard try database.accounts().contains(where: { $0.id == accountId }) else {
                    throw ServerError.unexpected("This account was signed out before sign-in finished. Try again.")
                }
            }
            try database.setSetting(metadata, forKey: Self.serverMetadataKey(for: accountId))
            saved = try database.save(draft)
        } catch {
            let accountRemains = (try? database.accounts().contains { $0.id == accountId }) == true
            let canRestore = !pendingSignOuts.contains(accountId) && (existing == nil || accountRemains)
            if canRestore {
                try? database.setSetting(previousMetadata, forKey: Self.serverMetadataKey(for: accountId))
            }
            let restoresHeaders = canRestore && previous.headers != nil
            let restoresTrust = canRestore && previous.trust != nil
            let rollback = Task<Void, any Error>.detached { [tokens] in
                if canRestore, let previousToken = previous.token {
                    try tokens.setToken(previousToken, for: storageId)
                } else {
                    try tokens.removeToken(for: storageId)
                }
                // Headers this sign-in wrote go the same way; headers it left alone stay as they are.
                if newHeaders != nil {
                    if restoresHeaders, let previousHeaders = previous.headers {
                        try tokens.setToken(previousHeaders, for: headersId)
                    } else {
                        try tokens.removeToken(for: headersId)
                    }
                }
                // And so do the certificates it wrote.
                if newTrust != nil {
                    if restoresTrust, let previousTrust = previous.trust {
                        try tokens.setToken(previousTrust, for: trustId)
                    } else {
                        try tokens.removeToken(for: trustId)
                    }
                }
            }
            credentialRollbacks[accountId] = rollback
            defer { credentialRollbacks[accountId] = nil }
            try await rollback.value
            if newHeaders != nil, !restoresHeaders { forgetCustomHeadersMark(for: accountId) }
            if newTrust != nil, !restoresTrust { forgetTrustedCertificatesMark(for: accountId) }
            throw error
        }
        credentialGenerations[saved.id] = UUID()
        forgetSignInCheck(for: saved.id)
        setIssue(nil, for: saved.id)
        serverMetadata[saved.id] = metadata
        if newHeaders != nil { customHeaderValues[saved.id] = customHeaders }
        if newTrust != nil { trustedCertificateValues[saved.id] = trust }
        if let verifiedSubsonic {
            persistMusicCapabilities(verifiedSubsonic.capabilities, for: saved.id)
        } else if detected.kind != .subsonic {
            setMusicCapabilities(MusicCapabilitySnapshot.jellyfin, for: saved.id)
        }
        subsonicConnections[saved.id] = nil
        if let verifiedSubsonic, saved.musicLibraries.isEmpty, hiddenPlaylists.ids(for: saved.id).isEmpty {
            subsonicConnections[saved.id] = SubsonicAccountSnapshot(
                connection: verifiedSubsonic, credentialGeneration: credentialGenerations[saved.id]
            )
        }
        if let currentAccountId { invalidateLibraryReads(for: currentAccountId) }
        invalidateLibraryReads(for: saved.id)
        try database.setCurrentAccountId(saved.id)
        accounts = try database.accounts()
        // Once the account has the address: its pins count for the hosts of its addresses alone.
        publishTrustedCertificates(for: saved.id)
        currentAccountId = saved.id
        OfflineGate.follow(account: currentAccountId)
        setActiveAddress(server.address, for: saved.id)
        await finishCommittedSignIn(saved, verifiedServer: server)
        return saved
    }

    private func finishCommittedSignIn(_ account: Account, verifiedServer: ServerSummary) async {
        let id = UUID()
        let generation = credentialGenerations[account.id]
        committedRefreshes[account.id]?.task.cancel()
        // Publishing the account dismisses sign-in UI, whose task cancellation must not cancel setup.
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            defer {
                if committedRefreshes[account.id]?.id == id { committedRefreshes[account.id] = nil }
            }
            guard !pendingSignOuts.contains(account.id), credentialGenerations[account.id] == generation else {
                return false
            }
            return await refresh(account, verifiedServer: verifiedServer)
        }
        committedRefreshes[account.id] = CommittedAccountRefresh(id: id, task: task)
        _ = await task.value
    }

    public func switchTo(_ accountId: UUID) async {
        guard !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId })
        else { return }
        if let currentAccountId { invalidateLibraryReads(for: currentAccountId) }
        invalidateLibraryReads(for: accountId)
        try? database.setCurrentAccountId(accountId)
        currentAccountId = accountId
        OfflineGate.follow(account: currentAccountId)
        await refresh(account)
    }

    /// Forgets the token and account, retaining a blocked, retryable state if cleanup fails.
    @discardableResult
    public func signOut(_ accountId: UUID) async -> Bool {
        let storageId = credentialStorageID(for: accountId)
        // Taken while the account still has its token; nil for Subsonic, which has no sessions, and without a server.
        let endedConnection = connection(for: accountId)
        invalidateLibraryReads(for: accountId)
        pendingSignOuts.insert(accountId)
        refreshes[accountId] = nil
        committedRefreshes[accountId]?.task.cancel()
        committedRefreshes[accountId] = nil
        addressChecks[accountId]?.cancel()
        addressChecks[accountId] = nil
        userImageTasks[accountId]?.cancel()
        setCapabilities(nil, for: accountId)
        launchCapabilities[accountId] = nil
        knownCapabilities.remove(accountId)
        setReachability(nil, for: accountId)
        forgetSignInCheck(for: accountId)
        signInWatches[accountId] = nil
        missedChecks[accountId] = nil
        setIssue(nil, for: accountId)
        setActiveAddress(nil, for: accountId)
        userImageTags[accountId] = nil
        loadedUserImages.remove(accountId)
        credentialGenerations[accountId] = nil
        customHeaderValues[accountId] = nil
        trustedCertificateValues[accountId] = nil
        subsonicConnections[accountId] = nil
        savedMusicCapabilities[accountId] = nil
        let wasCurrent: Bool
        do {
            // Record intent before either removal so a restart cannot select a tokenless account.
            try database.setSetting(Array(pendingSignOuts), forKey: Self.pendingSignOutsKey)
            try await prepareForSignOut?(accountId)
            // Any sign-in already writing or rolling back must finish before credentials are removed.
            _ = await credentialWrites[accountId]?.result
            _ = await credentialRollbacks[accountId]?.result
            _ = await customHeaderWrites[accountId]?.result
            _ = await trustedCertificateWrites[accountId]?.result
            wasCurrent = currentAccountId == accountId
            // Looked up once every write has finished: a sign-in or an edit under way may just have marked the account.
            let headersId =
                customHeaderAccounts.contains(accountId) ? StoredCustomHeaders.storageID(for: accountId) : nil
            let trustId =
                trustedCertificateAccounts.contains(accountId) ? StoredServerTrust.storageID(for: accountId) : nil
            try await Task<Void, any Error>.detached { [tokens] in
                try tokens.removeToken(for: storageId)
                if let headersId { try tokens.removeToken(for: headersId) }
                if let trustId { try tokens.removeToken(for: trustId) }
            }.value
            if headersId != nil { forgetCustomHeadersMark(for: accountId) }
            if trustId != nil { forgetTrustedCertificatesMark(for: accountId) }
            // The account's server is trusted no longer than the account is signed in.
            serverTrust.removePins(for: accountId)
            try database.delete(accountId: accountId)
            try database.setSetting(nil as MusicServerMetadata?, forKey: Self.serverMetadataKey(for: accountId))
            try? database.setSetting(nil as MusicLibrarySyncState?, forKey: Self.musicLibrarySyncKey(for: accountId))
            try? database.setSetting(nil as Int?, forKey: Self.musicLibraryRevisionKey(for: accountId))
            serverMetadata[accountId] = nil
            let savedSelection = try database.currentAccountId
            if wasCurrent || savedSelection == accountId {
                let next = wasCurrent ? accounts.first { !pendingSignOuts.contains($0.id) }?.id : currentAccountId
                try database.setCurrentAccountId(next)
                currentAccountId = next
                OfflineGate.follow(account: currentAccountId)
            }
            let remaining = pendingSignOuts.subtracting([accountId])
            try database.setSetting(Array(remaining), forKey: Self.pendingSignOutsKey)
            pendingSignOuts = remaining
            accounts.removeAll { $0.id == accountId }
            signOutFailures[accountId] = nil
        } catch {
            signOutFailures[accountId] = "Couldn't finish signing out. Try again."
            return false
        }
        await persistCapabilities(nil, for: accountId, known: false)
        if let endedConnection { endServerSession(endedConnection) }
        if wasCurrent, let next = currentAccount {
            invalidateLibraryReads(for: next.id)
            await refresh(next)
        }
        return true
    }

    /// Tells Jellyfin the listener signed out, so the token stops working there and the phone leaves the server's
    /// list of devices. The phone is signed out whether or not the server hears of it, so nothing waits for this.
    private func endServerSession(_ connection: JellyfinConnection) {
        guard let url = try? connection.url(path: ["Sessions", "Logout"], query: []) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        connection.customHeaders.apply(to: &request)
        request.setValue(connection.authorization, forHTTPHeaderField: "Authorization")
        let logout = request
        serverSignOut = Task { [listenerSession, serverSignOutDelay] in
            // The song that was playing still reports where it stopped, with the same token.
            try? await Task.sleep(for: serverSignOutDelay)
            _ = try? await connection.securityPolicy.data(for: logout, session: listenerSession)
        }
    }

    /// The `Authorization` header from credentials loaded before publishing the account.
    public func authorization(for accountId: UUID) -> String {
        guard serverKind(for: accountId) != .subsonic else { return "" }
        guard !pendingSignOuts.contains(accountId) else { return authorizationHeader(token: nil) }
        let token = tokens.cachedToken(for: accountId)
        guard !StoredSubsonicCredentials.isStoredCredential(token) else { return "" }
        return authorizationHeader(token: token)
    }

    /// The header for a token, made once: views read the current connection in their bodies (each song row's menu,
    /// each mix cover), and building the escaped header every time showed in the phone's stall stacks when a page
    /// of rows was pushed. The identity never changes, so the token alone decides it.
    private func authorizationHeader(token: String?) -> String {
        let key = token.map { "t" + $0 } ?? "none"
        if let cached = authorizationHeaders[key] { return cached }
        let header = identity.authorizationHeader(token: token)
        if authorizationHeaders.count > 16 { authorizationHeaders.removeAll() }
        authorizationHeaders[key] = header
        return header
    }

    /// Scopes a sign-in attempt's explicit HTTP consent to that address's host only. `customHeaders` are the ones
    /// the listener entered for a server behind a protected address; every request of the attempt carries them.
    public func authentication(
        at address: URL, allowsInsecureHTTP: Bool = false, customHeaders: CustomHeaders = CustomHeaders()
    ) -> any ServerAuthenticating {
        let auth = customHeaders.isEmpty ? signInAuth : signInAuth.withCustomHeaders(customHeaders)
        return auth.withTransportSecurityPolicy(Self.signInPolicy(at: address, allowsInsecureHTTP: allowsInsecureHTTP))
    }

    /// Builds public sign-in resources with the same consent and headers as the authentication attempt.
    public func signInConnection(
        at address: URL, allowsInsecureHTTP: Bool = false, customHeaders: CustomHeaders = CustomHeaders()
    ) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: address, authorization: identity.authorizationHeader(token: nil),
            deviceId: identity.deviceId, userId: "", isAllstarr: false,
            securityPolicy: Self.signInPolicy(at: address, allowsInsecureHTTP: allowsInsecureHTTP),
            customHeaders: customHeaders
        )
    }

    /// The headers the listener added for an account's server, or none.
    public func customHeaders(for accountId: UUID) -> CustomHeaders {
        guard !pendingSignOuts.contains(accountId) else { return CustomHeaders() }
        return customHeaderValues[accountId] ?? CustomHeaders()
    }

    /// Saves the headers an account's server is asked with (none removes them) and looks for the server again
    /// with them, so the next request already carries them. They are kept in the Keychain beside the account's
    /// token, since their values are secrets.
    public func setCustomHeaders(_ headers: CustomHeaders, for accountId: UUID) async throws {
        guard !pendingSignOuts.contains(accountId), accounts.contains(where: { $0.id == accountId }) else {
            throw AddressError.noAccount
        }
        guard headers != customHeaders(for: accountId) else { return }
        let headersId = StoredCustomHeaders.storageID(for: accountId)
        let stored: String? = try headers.isEmpty ? nil : StoredCustomHeaders.encode(headers)
        if stored != nil {
            // The mark goes down before the secret and comes off after it, so a Keychain item is never there unmarked.
            try database.setSetting(true, forKey: Self.customHeadersKey(for: accountId))
            customHeaderAccounts.insert(accountId)
        }
        // One write at a time per account, in the order they were asked for.
        let earlier = customHeaderWrites[accountId]
        let write = Task<Void, any Error>.detached { [tokens] in
            _ = await earlier?.result
            if let stored {
                try tokens.setToken(stored, for: headersId)
            } else {
                try tokens.removeToken(for: headersId)
            }
        }
        customHeaderWrites[accountId] = write
        defer {
            if customHeaderWrites[accountId] == write { customHeaderWrites[accountId] = nil }
        }
        try await write.value
        // A later save decides what the account ends with; a sign-out that began meanwhile removes it all.
        guard customHeaderWrites[accountId] == write, !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId })
        else { return }
        if stored == nil { forgetCustomHeadersMark(for: accountId) }
        customHeaderValues[accountId] = headers.isEmpty ? nil : headers
        // New credentials for the address in front of the server: reads and prepared streams made with the old
        // ones are dropped, and a check already under way was made with them.
        credentialGenerations[accountId] = UUID()
        forgetSignInCheck(for: accountId)
        invalidateLibraryReads(for: accountId)
        refreshes[accountId] = nil
        await refresh(account)
    }

    private func forgetCustomHeadersMark(for accountId: UUID) {
        try? database.setSetting(nil as Bool?, forKey: Self.customHeadersKey(for: accountId))
        customHeaderAccounts.remove(accountId)
    }

    /// The certificates the listener trusted for an account's server, by host, or none. Only the hosts of the
    /// account's addresses count: trust given at an address the account no longer has is not kept alive.
    public func trustedCertificates(for accountId: UUID) -> ServerTrustPins {
        guard !pendingSignOuts.contains(accountId), let certificates = trustedCertificateValues[accountId],
            let account = accounts.first(where: { $0.id == accountId })
        else { return ServerTrustPins() }
        return certificates.limited(to: account.addresses)
    }

    /// Saves the certificates an account's server is trusted with (none removes them), tells the sessions, and
    /// looks for the server again, so that trust given or taken back counts from the next connection. They are
    /// kept in the Keychain beside the account's token. Accounts of every kind take them, Subsonic's too.
    public func setTrustedCertificates(_ certificates: ServerTrustPins, for accountId: UUID) async throws {
        guard !pendingSignOuts.contains(accountId), accounts.contains(where: { $0.id == accountId }) else {
            throw AddressError.noAccount
        }
        guard certificates != (trustedCertificateValues[accountId] ?? ServerTrustPins()) else { return }
        let trustId = StoredServerTrust.storageID(for: accountId)
        let stored: String? = try certificates.isEmpty ? nil : StoredServerTrust.encode(certificates)
        if stored != nil {
            // The mark goes down before the Keychain item and comes off after it, as for custom headers.
            try database.setSetting(true, forKey: Self.trustedCertificatesKey(for: accountId))
            trustedCertificateAccounts.insert(accountId)
        }
        // One write at a time per account, in the order they were asked for.
        let earlier = trustedCertificateWrites[accountId]
        let write = Task<Void, any Error>.detached { [tokens] in
            _ = await earlier?.result
            if let stored {
                try tokens.setToken(stored, for: trustId)
            } else {
                try tokens.removeToken(for: trustId)
            }
        }
        trustedCertificateWrites[accountId] = write
        defer {
            if trustedCertificateWrites[accountId] == write { trustedCertificateWrites[accountId] = nil }
        }
        try await write.value
        // A later save decides what the account ends with; a sign-out that began meanwhile removes it all.
        guard trustedCertificateWrites[accountId] == write, !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId })
        else { return }
        if stored == nil { forgetTrustedCertificatesMark(for: accountId) }
        trustedCertificateValues[accountId] = certificates.isEmpty ? nil : certificates
        publishTrustedCertificates(for: accountId)
        // What the server may answer with changed: reads and prepared streams made before are dropped, and a
        // check already under way was made under the old trust.
        credentialGenerations[accountId] = UUID()
        forgetSignInCheck(for: accountId)
        invalidateLibraryReads(for: accountId)
        refreshes[accountId] = nil
        await refresh(account)
    }

    private func forgetTrustedCertificatesMark(for accountId: UUID) {
        try? database.setSetting(nil as Bool?, forKey: Self.trustedCertificatesKey(for: accountId))
        trustedCertificateAccounts.remove(accountId)
    }

    /// Tells the sessions what an account trusts now: after its pins were read or changed, and after its
    /// addresses changed.
    private func publishTrustedCertificates(for accountId: UUID) {
        serverTrust.setPins(trustedCertificates(for: accountId), for: accountId)
    }

    /// What another signed-in account trusts at this address's host, for a new account at the same server.
    private func inheritedTrust(at address: URL, besides accountId: UUID) -> ServerTrustPins {
        guard address.scheme?.lowercased() == "https", let host = ServerTrust.hostKey(for: address) else {
            return ServerTrustPins()
        }
        for account in accounts where account.id != accountId {
            if let certificate = trustedCertificates(for: account.id).certificate(forHost: host) {
                return ServerTrustPins(host: host, certificate: certificate)
            }
        }
        return ServerTrustPins()
    }

    /// The cached profile image URL at the account's verified active address.
    public func userImageURL(for accountId: UUID, size: Int = 128) -> URL? {
        guard serverKind(for: accountId) != .subsonic, !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId }),
            let address = activeAddress[accountId]
        else { return nil }
        let images = UserImage(
            connection: JellyfinConnection(
                baseURL: address, authorization: authorization(for: accountId),
                deviceId: identity.deviceId, userId: account.userId, isAllstarr: account.isAllstarr,
                securityPolicy: TransportSecurityPolicy(account: account), customHeaders: customHeaders(for: accountId)
            ))
        return images.url(userId: account.userId, tag: userImageTags[accountId], size: size)
    }

    /// Fetches a missing profile image tag once per launch; failed requests can be retried.
    public func loadUserImage(for accountId: UUID) async {
        guard serverKind(for: accountId) != .subsonic else { return }
        if let task = userImageTasks[accountId] {
            await task.value
            return
        }
        guard !pendingSignOuts.contains(accountId), !loadedUserImages.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId })
        else { return }
        let task = Task {
            defer { userImageTasks[accountId] = nil }
            do {
                let policy = TransportSecurityPolicy(account: account)
                if activeAddress[accountId] == nil {
                    await loadTask?.value
                    await addressChecks[accountId]?.value
                }
                guard let address = activeAddress[accountId] else { return }
                try Task.checkCancellation()
                guard !pendingSignOuts.contains(accountId), accounts.contains(where: { $0.id == accountId }) else {
                    return
                }
                setActiveAddress(address, for: accountId)
                let connection = JellyfinConnection(
                    baseURL: address, authorization: authorization(for: accountId),
                    deviceId: identity.deviceId, userId: account.userId, isAllstarr: account.isAllstarr,
                    securityPolicy: policy, customHeaders: customHeaders(for: accountId)
                )
                let tag = try await UserImage(connection: connection).currentTag()
                try Task.checkCancellation()
                guard !pendingSignOuts.contains(accountId), activeAddress[accountId] == address,
                    accounts.contains(where: { $0.id == accountId })
                else { return }
                userImageTags[accountId] = tag
                loadedUserImages.insert(accountId)
            } catch {
                // Keep the initial when the server is unavailable; the next appearance can retry.
            }
        }
        userImageTasks[accountId] = task
        await task.value
    }

    private func resolveSavedAddress(for account: Account) async {
        let policy = TransportSecurityPolicy(account: account)
        let candidates = account.addresses.filter { (try? policy.validate($0)) != nil }
        let accountProbe = nativeProbe(for: account.id)
        guard
            let summary = try? await accountProbe.firstReachable(
                candidates, timeout: 5, securityPolicy: policy, serverId: account.serverId, reuseVerified: true
            ), !Task.isCancelled, !pendingSignOuts.contains(account.id), activeAddress[account.id] == nil,
            accounts.contains(where: { $0.id == account.id && $0.addresses.contains(summary.address) })
        else { return }
        setActiveAddress(summary.address, for: account.id)
    }

    /// The current account's active authenticated connection, once an address is available.
    public var currentConnection: JellyfinConnection? {
        currentAccountId.flatMap { connection(for: $0) }
    }

    /// Takes an immutable snapshot for requests that may outlive an account switch.
    public func connection(for accountId: UUID) -> JellyfinConnection? {
        guard serverKind(for: accountId) != .subsonic, !pendingSignOuts.contains(accountId),
            !StoredSubsonicCredentials.isStoredCredential(tokens.cachedToken(for: accountId)),
            let account = accounts.first(where: { $0.id == accountId }),
            let address = activeAddress[accountId]
        else { return nil }
        let policy = TransportSecurityPolicy(account: account)
        guard (try? policy.validate(address)) != nil else { return nil }
        return JellyfinConnection(
            baseURL: address,
            authorization: authorization(for: accountId),
            deviceId: identity.deviceId,
            userId: account.userId,
            isAllstarr: account.isAllstarr || capabilities[accountId] != nil,
            securityPolicy: policy,
            credentialGeneration: credentialGenerations[accountId],
            musicLibraryIds: account.musicLibraries.map(\.id),
            hiddenPlaylistIds: hiddenPlaylists.ids(for: accountId),
            allstarrTrackLyrics: capabilities[accountId]?.supports(.trackLyrics) == true,
            customHeaders: customHeaders(for: accountId), signInWatch: signInWatch(for: accountId)
        )
    }

    /// Takes a native connection snapshot; missing or invalid stored credentials cannot connect Subsonic.
    public func musicConnection(for accountId: UUID) -> MusicAccountConnection? {
        guard serverKind(for: accountId) == .subsonic else {
            return connection(for: accountId).map(MusicAccountConnection.init)
        }
        guard !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId }),
            let address = activeAddress[accountId]
        else { return nil }
        let policy = TransportSecurityPolicy(account: account)
        guard (try? policy.validate(address)) != nil else { return nil }
        var seenFolders: Set<String> = []
        let folderIds = account.musicLibraries.map(\.id).filter { !$0.isEmpty && seenFolders.insert($0).inserted }
        let hiddenIds = hiddenPlaylists.ids(for: accountId)
        let headers = customHeaders(for: accountId)
        let generation = credentialGenerations[accountId]
        if let snapshot = subsonicConnections[accountId], snapshot.credentialGeneration == generation,
            snapshot.connection.baseURL == address, snapshot.connection.username == account.userId,
            snapshot.connection.securityPolicy == policy, snapshot.connection.musicFolderIds == folderIds,
            snapshot.connection.hiddenPlaylistIds == hiddenIds,
            // A sign-in made without any headers leaves the account the ones it has, which its own connection lacks.
            snapshot.connection.customHeaders == headers
        {
            return MusicAccountConnection(
                snapshot.connection, deviceId: identity.deviceId, credentialGeneration: generation)
        }
        guard
            let credentials = StoredSubsonicCredentials.decode(
                tokens.cachedToken(for: StoredSubsonicCredentials.storageID(for: accountId)))
        else {
            subsonicConnections[accountId] = nil
            return nil
        }
        let underlying = subsonicTransport ?? SubsonicSessionTransport(session: .api, securityPolicy: policy)
        let connection = SubsonicConnection(
            baseURL: address, username: account.userId, credentials: credentials, securityPolicy: policy,
            musicFolderIds: folderIds, hiddenPlaylistIds: hiddenIds, customHeaders: headers,
            transport: AccountSubsonicTransport(underlying: underlying)
        )
        subsonicConnections[accountId] = SubsonicAccountSnapshot(
            connection: connection, credentialGeneration: generation)
        return MusicAccountConnection(connection, deviceId: identity.deviceId, credentialGeneration: generation)
    }

    /// Saves which music libraries the account's lists come from, none for all of them, and
    /// counts as having asked. The account's screen snapshots go first, so screens reload from the new choice.
    public func setMusicLibraries(
        _ libraries: [MusicLibrary], for accountId: UUID, cache: ResponseCache = .shared
    ) async throws {
        guard !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId })
        else { return }
        let changes = Set(account.musicLibraries.map(\.id)) != Set(libraries.map(\.id))
        guard changes || !account.hasAskedForMusicLibrary else { return }
        if changes {
            invalidateLibraryReads(for: accountId)
            try? await cache.removeSnapshots(accountID: accountId)
        }
        guard !pendingSignOuts.contains(accountId),
            let saved = try database.saveMusicLibraries(libraries, asked: true, accountId: accountId),
            let index = accounts.firstIndex(where: { $0.id == accountId })
        else { return }
        accounts[index] = saved
    }

    /// Whether allstarr keeps this account's library choice, so Autoplay, mixes and other apps follow it too.
    public func serverKeepsMusicLibraries(for accountId: UUID) -> Bool {
        capabilities[accountId]?.supports(.myLibraries) == true
    }

    /// Saves a choice of music libraries made on this phone and, where allstarr keeps the listener's choice, sends it
    /// there. A choice that couldn't be sent stays marked and goes up with the next `syncMusicLibraries`.
    public func chooseMusicLibraries(
        _ libraries: [MusicLibrary], for accountId: UUID, cache: ResponseCache = .shared
    ) async throws {
        try await setMusicLibraries(libraries, for: accountId, cache: cache)
        guard serverKeepsMusicLibraries(for: accountId) else { return }
        try? database.setSetting(MusicLibrarySyncState.pending, forKey: Self.musicLibrarySyncKey(for: accountId))
        await syncMusicLibraries(for: accountId, cache: cache)
    }

    /// Brings the account's library choice in line with the one allstarr keeps for the listener (Autoplay
    /// played songs from libraries the listener hadn't chosen, because the choice lived only on the phone). The
    /// phone's earlier choice goes up the first time; after that the server's choice, which another app may have
    /// changed, is taken (`MusicLibrarySync`). The phone's lists keep filtering by the same choice.
    public func syncMusicLibraries(for accountId: UUID, cache: ResponseCache = .shared) async {
        // One comparison at a time per account: two at once would both send the phone's first choice.
        let previous = musicLibrarySyncs[accountId]
        let task = Task { [weak self] in
            await previous?.value
            await self?.compareMusicLibraries(for: accountId, cache: cache)
        }
        musicLibrarySyncs[accountId] = task
        await task.value
        if musicLibrarySyncs[accountId] == task { musicLibrarySyncs[accountId] = nil }
    }

    private func compareMusicLibraries(for accountId: UUID, cache: ResponseCache) async {
        guard !pendingSignOuts.contains(accountId),
            let connection = musicConnection(for: accountId)?.jellyfin,
            let client = AllstarrMyLibrariesClient(
                connection: connection, capabilities: capabilities[accountId], session: listenerSession
            ),
            let server = try? await client.load(),
            !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId })
        else { return }
        let key = Self.musicLibrarySyncKey(for: accountId)
        let revisionKey = Self.musicLibraryRevisionKey(for: accountId)
        let state = try? database.setting(MusicLibrarySyncState.self, forKey: key)
        let lastRevision = try? database.setting(Int.self, forKey: revisionKey)
        var revision = server.revision
        switch MusicLibrarySync.plan(
            phone: account.musicLibraries, server: server, state: state, lastRevision: lastRevision
        ) {
        case .none:
            break
        case .unresolved:
            return
        case .adopt(let libraries):
            try? await setMusicLibraries(libraries, for: accountId, cache: cache)
        case .upload(let ids):
            // A failed upload leaves the state as it was, so the same choice is sent next time.
            guard let saved = try? await client.select(ids) else { return }
            try? await setMusicLibraries(saved.chosen, for: accountId, cache: cache)
            revision = saved.revision
        }
        try? database.setSetting(MusicLibrarySyncState.synced, forKey: key)
        // The latest seen, also when it is lower: after a rollback the count starts again from the server's.
        if let revision { try? database.setSetting(revision, forKey: revisionKey) }
    }

    /// Adds another address the account's server answers at, such as its home network address beside a public one
    /// It must answer as the same server, over HTTPS unless it's on the local network, and, for allstarr
    /// accounts, with allstarr in front of it; otherwise nothing is saved. Songbird then picks the fastest address.
    public func addAddress(_ input: String, to accountId: UUID) async throws {
        guard !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId })
        else { throw AddressError.noAccount }
        let candidates = ServerProbe.candidates(for: input)
        guard !candidates.isEmpty else { throw AddressError.badAddress }
        guard
            !candidates.contains(where: { candidate in
                account.addresses.contains(where: { Self.sameAddress($0, candidate) })
            })
        else {
            throw AddressError.alreadyAdded
        }
        let policy = TransportSecurityPolicy(account: account)
        let allowed = candidates.filter { (try? policy.validate($0)) != nil }
        guard !allowed.isEmpty else { throw AddressError.needsHTTPS }
        let summary: ServerSummary
        if serverKind(for: accountId) == .subsonic {
            let storageId = credentialStorageID(for: accountId)
            guard let credentials = StoredSubsonicCredentials.decode(tokens.cachedToken(for: storageId)) else {
                throw AddressError.noAccount
            }
            summary = try await SubsonicAddressCheck(
                account: account, credentials: credentials, productName: serverMetadata[accountId]?.productName,
                current: musicConnection(for: accountId)?.subsonic, securityPolicy: policy,
                transport: subsonicTransport, customHeaders: customHeaders(for: accountId)
            ).firstMatch(among: allowed)
        } else {
            let accountProbe = nativeProbe(for: accountId)
            do {
                // Another server on the same computer may answer sooner at a port of its own.
                summary = try await accountProbe.firstReachable(
                    allowed, timeout: 6, securityPolicy: policy, serverId: account.serverId)
            } catch {
                let other = try? await accountProbe.firstReachable(allowed, timeout: 6, securityPolicy: policy)
                throw other == nil ? AddressError.unreachable : AddressError.differentServer
            }
        }
        if serverKind(for: accountId) == .allstarr {
            let found = try? await detector.capabilities(
                at: summary.address, authorization: authorization(for: accountId), securityPolicy: policy,
                customHeaders: customHeaders(for: accountId)
            )
            guard found != nil else { throw AddressError.noAllstarr }
        }
        guard !pendingSignOuts.contains(accountId),
            let current = accounts.first(where: { $0.id == accountId }),
            !current.addresses.contains(where: { Self.sameAddress($0, summary.address) })
        else { return }
        refreshes[accountId] = nil
        guard let saved = try await database.saveAddresses(current.addresses + [summary.address], accountId: accountId),
            !pendingSignOuts.contains(accountId),
            let index = accounts.firstIndex(where: { $0.id == accountId })
        else { return }
        // A check started while the write was pending also used the previous address list.
        refreshes[accountId] = nil
        accounts[index] = saved
        publishTrustedCertificates(for: accountId)
        await refresh(saved, quietly: true)
    }

    /// Forgets one of the account's addresses; the last one always stays. Removing the address in use looks
    /// for the server again among the rest.
    public func removeAddress(_ address: URL, from accountId: UUID) async throws {
        guard !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId }),
            account.addresses.count > 1,
            account.addresses.contains(address)
        else { return }
        refreshes[accountId] = nil
        guard
            let saved = try await database.saveAddresses(
                account.addresses.filter { $0 != address }, accountId: accountId),
            !pendingSignOuts.contains(accountId),
            let index = accounts.firstIndex(where: { $0.id == accountId })
        else { return }
        refreshes[accountId] = nil
        accounts[index] = saved
        // Trust given at the removed address goes with it.
        publishTrustedCertificates(for: accountId)
        guard activeAddress[accountId] == address else { return }
        setActiveAddress(nil, for: accountId)
        await refresh(saved)
    }

    /// Why an address couldn't be added, in words for the listener.
    public enum AddressError: LocalizedError, Equatable {
        case noAccount, badAddress, alreadyAdded, needsHTTPS, unreachable, differentServer, noAllstarr

        public var errorDescription: String? {
            switch self {
            case .noAccount: String(localized: "This account is no longer signed in.")
            case .badAddress: String(localized: "That doesn't look like a server address.")
            case .alreadyAdded: String(localized: "This account already uses that address.")
            case .needsHTTPS: String(localized: "Addresses outside your home network need https://.")
            case .unreachable: String(localized: "Couldn't reach your server at that address from here.")
            case .differentServer: String(localized: "That address answers as a different server.")
            case .noAllstarr:
                String(
                    localized: "That address reaches Jellyfin but not allstarr. Use the address allstarr answers at.")
            }
        }
    }

    /// The same address whatever its trailing slash or letter case.
    private static func sameAddress(_ lhs: URL, _ rhs: URL) -> Bool {
        func key(_ url: URL) -> String {
            url.absoluteString.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return key(lhs) == key(rhs)
    }

    /// Checks the account's choice against the server's music libraries, returning whether to ask which
    /// to show. Chosen libraries that are gone drop out, and with none left the account shows all of them;
    /// with one library or none, there's nothing to ask, so the account counts as asked.
    public func reconcileMusicLibraries(
        with libraries: [MusicLibrary], for accountId: UUID, cache: ResponseCache = .shared
    ) async -> Bool {
        guard !pendingSignOuts.contains(accountId),
            let account = accounts.first(where: { $0.id == accountId })
        else { return false }
        let chosen = Set(account.musicLibraries.map(\.id))
        if !chosen.isEmpty {
            let remaining = libraries.filter { chosen.contains($0.id) }
            if remaining.count < chosen.count {
                try? await setMusicLibraries(remaining, for: accountId, cache: cache)
            }
            return false
        }
        guard !account.hasAskedForMusicLibrary else { return false }
        if libraries.count > 1 { return true }
        try? await setMusicLibraries([], for: accountId, cache: cache)
        return false
    }

    /// Picks the fastest reachable address and re-checks allstarr.
    /// `quietly` looks again in the background after the network changed: it never shows a check in progress,
    /// never marks the server unreachable and never drops the address in use, so it can only move to an address that
    /// answers; it also leaves any check already running alone. Returns whether the server answered.
    @discardableResult
    public func refresh(_ account: Account, waitForCapabilityRefresh: Bool = true, quietly: Bool = false) async -> Bool
    {
        await refresh(
            account, waitForCapabilityRefresh: waitForCapabilityRefresh, quietly: quietly, verifiedServer: nil)
    }

    @discardableResult
    private func refresh(
        _ account: Account, waitForCapabilityRefresh: Bool = true, quietly: Bool = false, verifiedServer: ServerSummary?
    ) async -> Bool {
        guard !Task.isCancelled,
            !pendingSignOuts.contains(account.id),
            !(quietly && refreshes[account.id] != nil),
            let saved = accounts.first(where: { $0.id == account.id })
        else { return false }
        let refreshId = UUID()
        refreshes[account.id] = refreshId
        var continuesInBackground = false
        defer {
            if !continuesInBackground, refreshes[account.id] == refreshId { refreshes[account.id] = nil }
        }
        let storageId = credentialStorageID(for: account.id)
        // Headers the Keychain couldn't give at launch, as before the phone's first unlock, are asked for again.
        let headersId =
            customHeaderAccounts.contains(account.id) && customHeaderValues[account.id] == nil
            ? StoredCustomHeaders.storageID(for: account.id) : nil
        let trustId =
            trustedCertificateAccounts.contains(account.id) && trustedCertificateValues[account.id] == nil
            ? StoredServerTrust.storageID(for: account.id) : nil
        let (storedHeaders, storedTrust) = await Task<(String?, String?), Never>.detached { [tokens] in
            _ = try? tokens.token(for: storageId)
            return (headersId.flatMap { try? tokens.token(for: $0) }, trustId.flatMap { try? tokens.token(for: $0) })
        }.value
        guard isCurrentRefresh(refreshId, for: account.id), !pendingSignOuts.contains(account.id) else { return false }
        if let storedHeaders, customHeaderValues[account.id] == nil {
            customHeaderValues[account.id] = StoredCustomHeaders.decode(storedHeaders)
        }
        if let storedTrust, trustedCertificateValues[account.id] == nil {
            trustedCertificateValues[account.id] = StoredServerTrust.decode(storedTrust)
            publishTrustedCertificates(for: account.id)
        }

        let policy = TransportSecurityPolicy(account: saved)
        let permittedAddresses = saved.addresses.filter { (try? policy.validate($0)) != nil }
        var state = reachability[account.id] ?? ReachabilityState()
        let probeID = quietly ? nil : state.beginChecking()
        if probeID != nil { setReachability(state, for: account.id) }
        defer {
            // An address edit can supersede this check without starting another.
            if let probeID, var latest = reachability[account.id] {
                latest.complete(nil, probeID: probeID)
                setReachability(latest, for: account.id)
            }
        }
        let summary: ServerSummary? =
            if let verifiedServer, verifiedServer.id == saved.serverId,
                permittedAddresses.contains(verifiedServer.address)
            {
                verifiedServer
            } else {
                await Self.launchProbe(
                    nativeProbe(for: account.id), addresses: permittedAddresses, securityPolicy: policy,
                    serverId: saved.serverId, limit: Self.probeLimit(afterMisses: missedChecks[account.id] ?? 0)
                )
            }
        guard isCurrentRefresh(refreshId, for: account.id) else { return false }
        if let summary {
            guard accounts.contains(where: { $0.id == account.id && $0.addresses.contains(summary.address) }) else {
                return false
            }
        }
        if let probeID {
            state.complete(summary != nil, probeID: probeID)
            setReachability(state, for: account.id)
        } else if summary != nil {
            var found = reachability[account.id] ?? ReachabilityState()
            found.resolve(.reachable)
            setReachability(found, for: account.id)
        }
        guard let summary, summary.id == saved.serverId else {
            missedChecks[account.id, default: 0] += 1
            if quietly { return false }
            setActiveAddress(nil, for: account.id)
            // A failed connection cannot discover features; retain the last persisted decision.
            markCapabilitiesKnown(account.id)
            return false
        }
        missedChecks[account.id] = nil
        setActiveAddress(summary.address, for: account.id)
        let address = summary.address
        if serverKind(for: account.id) == .subsonic {
            await updateSubsonicCapabilities(account: saved, address: address, refreshId: refreshId)
            return true
        }
        noteServerVersion(summary.version, for: account.id)
        // An account the server turned away is asked about again: an admin may have let it back in.
        if issues[account.id] == .signInExpired { checkSignIn(for: account.id) }
        persistMusicCapabilities(MusicCapabilitySnapshot.jellyfin, for: account.id)
        if !waitForCapabilityRefresh, knownCapabilities.contains(account.id) {
            continuesInBackground = true
            Task {
                await updateCapabilities(account: saved, address: address, policy: policy, refreshId: refreshId)
            }
            return true
        }
        await updateCapabilities(account: saved, address: address, policy: policy, refreshId: refreshId)
        return true
    }

    // Each write below notifies every view that reads the dictionary, equal value or not, and every song row reads
    // the current connection: a refresh that found nothing new still redrew every list, hidden tabs included.
    private func setActiveAddress(_ address: URL?, for id: UUID) {
        if activeAddress[id] != address { activeAddress[id] = address }
    }

    private func setCapabilities(_ found: AllstarrCapabilities?, for id: UUID) {
        if capabilities[id] != found { capabilities[id] = found }
    }

    private func setMusicCapabilities(_ found: MusicServerCapabilities, for id: UUID) {
        if savedMusicCapabilities[id] != found { savedMusicCapabilities[id] = found }
    }

    private func markCapabilitiesKnown(_ id: UUID) {
        if !knownCapabilities.contains(id) { knownCapabilities.insert(id) }
    }

    private func setReachability(_ state: ReachabilityState?, for id: UUID) {
        if reachability[id] != state { reachability[id] = state }
    }

    private func updateCapabilities(
        account: Account, address: URL, policy: TransportSecurityPolicy, refreshId: UUID
    ) async {
        guard isCurrentRefresh(refreshId, for: account.id) else { return }
        defer {
            if refreshes[account.id] == refreshId { refreshes[account.id] = nil }
        }
        let hadKnownCapabilities = knownCapabilities.contains(account.id)
        let found: AllstarrCapabilities?
        do {
            found = try await detector.capabilities(
                at: address, authorization: authorization(for: account.id), securityPolicy: policy,
                customHeaders: customHeaders(for: account.id)
            )
        } catch {
            guard isCurrentRefresh(refreshId, for: account.id) else { return }
            markCapabilitiesKnown(account.id)
            guard let refusal = error as? AllstarrServiceError else { return }
            if case .server(401, _, _) = refusal { checkSignIn(for: account.id) }
            // An account taken for allstarr because a proxy turned the first look away: allstarr has never answered
            // it, and the signed-in look is still refused in words that aren't allstarr's.
            if refusal.isSomeoneElsesRefusal, account.isAllstarr, capabilities[account.id] == nil {
                saveServerKind(isAllstarr: false, for: account.id, address: address)
            }
            return
        }
        guard isCurrentRefresh(refreshId, for: account.id),
            let savedAccounts = try? database.accounts(),
            savedAccounts.contains(where: { $0.id == account.id })
        else { return }
        setCapabilities(found, for: account.id)
        markCapabilitiesKnown(account.id)
        if !hadKnownCapabilities { launchCapabilities[account.id] = found }
        saveServerKind(isAllstarr: found != nil, for: account.id, address: address)
        if found != nil, case .serverTooOld = issues[account.id] { setIssue(nil, for: account.id) }
        await persistCapabilities(found, for: account.id)
        if found?.supports(.myLibraries) == true {
            let accountId = account.id
            Task { await syncMusicLibraries(for: accountId) }
        }
    }

    private func saveServerKind(isAllstarr: Bool, for accountId: UUID, address: URL) {
        guard var updated = (try? database.accounts())?.first(where: { $0.id == accountId }) else { return }
        if updated.isAllstarr != isAllstarr {
            updated.isAllstarr = isAllstarr
            if let saved = try? database.save(updated), let index = accounts.firstIndex(where: { $0.id == accountId }) {
                accounts[index] = saved
            }
        }
        let kind: MusicServerKind = isAllstarr ? .allstarr : .jellyfin
        guard let metadata = serverMetadata[accountId], metadata.kind != .subsonic, metadata.kind != kind else {
            return
        }
        let detected = DetectedMusicServer(
            summary: ServerSummary(
                id: updated.serverId, name: updated.serverName, version: metadata.version, address: address),
            kind: kind, productName: metadata.productName
        )
        let value = MusicServerMetadata(detected)
        if (try? database.setSetting(value, forKey: Self.serverMetadataKey(for: accountId))) != nil {
            serverMetadata[accountId] = value
        }
    }

    // MARK: - What keeps an account from working

    private func setIssue(_ issue: AccountIssue?, for id: UUID) {
        if issues[id] != issue { issues[id] = issue }
    }

    /// Marks a plain Jellyfin server older than Songbird can use, and clears the mark once it was updated. allstarr
    /// may give its own version there, so it isn't judged by it.
    private func noteServerVersion(_ version: String?, for accountId: UUID) {
        if serverKind(for: accountId) == .jellyfin, JellyfinVersion.isTooOld(version) {
            setIssue(.serverTooOld(version: version ?? ""), for: accountId)
        } else if case .serverTooOld = issues[accountId] {
            setIssue(nil, for: accountId)
        }
    }

    private func signInWatch(for accountId: UUID) -> SignInWatch {
        if let watch = signInWatches[accountId] { return watch }
        let watch = SignInWatch { [weak self] in
            Task { @MainActor [weak self] in self?.signInRefused(for: accountId) }
        }
        signInWatches[accountId] = watch
        return watch
    }

    private func signInRefused(for accountId: UUID) {
        guard issues[accountId] != .signInExpired else { return }
        if let confirmed = signInConfirmed[accountId], confirmed.duration(to: .now) < .seconds(60) { return }
        checkSignIn(for: accountId)
    }

    /// Asks the server whose sign-in this is, once at a time per account, and marks the account when the server
    /// itself says the sign-in is no good. A proxy that wants its own headers answers 401 too, so the server must
    /// still say who it is at the same address before the listener is told to sign in again.
    private func checkSignIn(for accountId: UUID) {
        guard signInChecks[accountId] == nil, let connection = connection(for: accountId),
            let serverId = accounts.first(where: { $0.id == accountId })?.serverId,
            let url = try? connection.url(path: ["Users", "Me"], query: [])
        else { return }
        let generation = credentialGenerations[accountId]
        let probe = nativeProbe(for: accountId)
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        connection.customHeaders.apply(to: &request)
        request.setValue(connection.authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let ask = request
        signInChecks[accountId] = Task { [listenerSession] in
            let answer = try? await connection.securityPolicy.data(for: ask, session: listenerSession)
            let status = (answer?.1 as? HTTPURLResponse)?.statusCode
            var isServer = false
            if status == 401 {
                let summary = try? await probe.summary(
                    at: connection.baseURL, timeout: 6, securityPolicy: connection.securityPolicy, reuseVerified: false)
                isServer = summary?.id == serverId
            }
            // Signing in again, signing out or new headers during the check make its answer an old one.
            guard !Task.isCancelled, credentialGenerations[accountId] == generation else { return }
            signInChecks[accountId] = nil
            if status == 200 {
                signInConfirmed[accountId] = .now
                if issues[accountId] == .signInExpired { setIssue(nil, for: accountId) }
            } else if isServer {
                setIssue(.signInExpired, for: accountId)
            }
        }
    }

    /// Lets tests wait for a check under way.
    func finishSignInCheck(for accountId: UUID) async {
        await signInChecks[accountId]?.value
    }

    private func forgetSignInCheck(for accountId: UUID) {
        signInChecks[accountId]?.cancel()
        signInChecks[accountId] = nil
        signInConfirmed[accountId] = nil
    }

    private func updateSubsonicCapabilities(account: Account, address: URL, refreshId: UUID) async {
        guard isCurrentRefresh(refreshId, for: account.id) else { return }
        guard let connection = musicConnection(for: account.id)?.subsonic else {
            markCapabilitiesKnown(account.id)
            return
        }
        do {
            _ = try await connection.loadCapabilities()
        } catch {
            if isCurrentRefresh(refreshId, for: account.id) { markCapabilitiesKnown(account.id) }
            return
        }
        guard isCurrentRefresh(refreshId, for: account.id), activeAddress[account.id] == address,
            let native = connection.serverCapabilities
        else { return }
        let featureSave = persistMusicCapabilities(connection.capabilities, for: account.id)
        setCapabilities(nil, for: account.id)
        if launchCapabilities[account.id] != nil { launchCapabilities[account.id] = nil }
        markCapabilitiesKnown(account.id)
        let metadata = serverMetadata[account.id]
        let detected = DetectedMusicServer(
            summary: ServerSummary(
                id: account.serverId, name: account.serverName, version: native.serverVersion ?? native.apiVersion,
                address: address
            ),
            kind: .subsonic, productName: native.serverType ?? metadata?.productName,
            isOpenSubsonic: native.isOpenSubsonic,
            supportsAPIKey: SubsonicConnection.supports("apiKeyAuthentication", in: native)
        )
        let value = MusicServerMetadata(detected)
        if value != metadata,
            (try? database.setSetting(value, forKey: Self.serverMetadataKey(for: account.id))) != nil
        {
            serverMetadata[account.id] = value
        }
        await featureSave.value
    }

    private func nativeProbe(for accountId: UUID) -> any ServerProbing {
        var probe = probe
        if serverKind(for: accountId) == .subsonic {
            let account = accounts.first { $0.id == accountId }
            probe =
                account.map {
                    SubsonicServerProbe(transport: subsonicTransport, serverId: $0.serverId, addresses: $0.addresses)
                } ?? SubsonicServerProbe(transport: subsonicTransport)
        }
        let headers = customHeaders(for: accountId)
        return headers.isEmpty ? probe : probe.withCustomHeaders(headers)
    }

    private func credentialStorageID(for accountId: UUID) -> UUID {
        serverKind(for: accountId) == .subsonic ? StoredSubsonicCredentials.storageID(for: accountId) : accountId
    }

    /// How long a check waits for the server, in seconds. The first is short, so a launch away from home doesn't hold
    /// anything up; after that the server gets longer, or one that is slow to answer would never be found.
    nonisolated static func probeLimit(afterMisses misses: Int) -> TimeInterval {
        switch misses {
        case ..<1: 4
        case 1: 8
        default: 15
        }
    }

    /// iOS can put the app to sleep in the middle of the check. It wakes with the time long up and the request cut off,
    /// which says nothing about the server, so a check that took far longer than it may is made once more.
    nonisolated static func launchProbe(
        _ probe: any ServerProbing, addresses: [URL], securityPolicy: TransportSecurityPolicy, serverId: String,
        limit: TimeInterval
    ) async -> ServerSummary? {
        for _ in 0..<2 {
            let start = ContinuousClock.now
            if let summary = await answer(
                from: probe, addresses: addresses, securityPolicy: securityPolicy, serverId: serverId, limit: limit)
            {
                return summary
            }
            guard !Task.isCancelled, start.duration(to: .now) > .seconds(limit * 1.5) else { return nil }
        }
        return nil
    }

    private nonisolated static func answer(
        from probe: any ServerProbing, addresses: [URL], securityPolicy: TransportSecurityPolicy, serverId: String,
        limit: TimeInterval
    ) async -> ServerSummary? {
        await withTaskGroup(of: ServerSummary?.self) { group in
            group.addTask {
                try? await probe.firstReachable(
                    addresses, timeout: limit, securityPolicy: securityPolicy, serverId: serverId)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(limit))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    private func persistCapabilities(_ value: AllstarrCapabilities?, for accountId: UUID, known: Bool = true) async {
        let previous = capabilitySaveTask
        let key = Self.capabilitiesKey(for: accountId)
        // Preserve write order so sign-out removes the cache after any pending refresh save.
        let task = Task<Void, Never>.detached { [database] in
            await previous?.value
            try? database.setSetting(value, forKey: key)
            try? database.setSetting(known ? true : nil, forKey: Self.capabilitiesKnownKey(for: accountId))
            if !known {
                try? database.setSetting(
                    nil as MusicCapabilitySnapshot?, forKey: Self.musicCapabilitiesKey(for: accountId))
            }
        }
        capabilitySaveTask = task
        await task.value
    }

    nonisolated private static func musicLibrarySyncKey(for accountId: UUID) -> String {
        "musicLibrarySync.\(accountId.uuidString)"
    }

    nonisolated private static func musicLibraryRevisionKey(for accountId: UUID) -> String {
        "musicLibraryRevision.\(accountId.uuidString)"
    }

    nonisolated private static func capabilitiesKey(for accountId: UUID) -> String {
        "allstarrCapabilities.\(accountId.uuidString)"
    }

    nonisolated private static func capabilitiesKnownKey(for accountId: UUID) -> String {
        "allstarrCapabilitiesKnown.\(accountId.uuidString)"
    }

    nonisolated private static let pendingSignOutsKey = "pendingSignOuts"

    /// Marks an account as having custom headers in the Keychain. The headers themselves are never stored here.
    nonisolated private static func customHeadersKey(for accountId: UUID) -> String {
        "customHeaders.\(accountId.uuidString)"
    }

    /// Marks an account as having trusted certificates in the Keychain. The pins themselves are never stored here.
    nonisolated private static func trustedCertificatesKey(for accountId: UUID) -> String {
        "serverTrust.\(accountId.uuidString)"
    }

    nonisolated private static func serverMetadataKey(for accountId: UUID) -> String {
        "musicServerMetadata.\(accountId.uuidString)"
    }

    nonisolated private static func musicCapabilitiesKey(for accountId: UUID) -> String {
        "musicServerCapabilities.\(accountId.uuidString)"
    }

    @discardableResult
    private func persistMusicCapabilities(_ value: MusicServerCapabilities, for accountId: UUID) -> Task<Void, Never> {
        setMusicCapabilities(value, for: accountId)
        let previous = capabilitySaveTask
        let snapshot = MusicCapabilitySnapshot(value)
        let task = Task<Void, Never>.detached { [database] in
            await previous?.value
            try? database.setSetting(snapshot, forKey: Self.musicCapabilitiesKey(for: accountId))
        }
        capabilitySaveTask = task
        return task
    }

    private func isCurrentRefresh(_ refreshId: UUID, for accountId: UUID) -> Bool {
        !Task.isCancelled && refreshes[accountId] == refreshId && accounts.contains { $0.id == accountId }
    }

    private func invalidateLibraryReads(for accountId: UUID) {
        guard let account = accounts.first(where: { $0.id == accountId }) else { return }
        if serverKind(for: accountId) == .subsonic {
            subsonicConnections[accountId]?.connection.musicLibrary.invalidateReads()
            return
        }
        for address in account.addresses {
            JellyfinReadCache.shared.invalidate(.init(server: address, userId: account.userId))
        }
    }

    private static func signInPolicy(at address: URL, allowsInsecureHTTP: Bool) -> TransportSecurityPolicy {
        let host = allowsInsecureHTTP ? TransportSecurityPolicy.host(for: address) : nil
        return TransportSecurityPolicy(approvedInsecureHTTPHosts: host.map { [$0] } ?? [])
    }
}

private struct SubsonicAccountSnapshot {
    let connection: SubsonicConnection
    let credentialGeneration: UUID?
}

/// What an account's Keychain items held before a sign-in replaced them, to put back should it fail.
private struct PreviousCredentials: Sendable {
    let token: String?
    let headers: String?
    let trust: String?
}

/// The trusted certificates read at launch, and the accounts marked as having some.
private struct SavedTrust: Sendable {
    let certificates: [UUID: ServerTrustPins]
    let marked: Set<UUID>
}

private struct AccountSignInIdentity: Hashable {
    let serverId: String
    let userId: String
}

private struct CommittedAccountRefresh {
    let id: UUID
    let task: Task<Bool, Never>
}
