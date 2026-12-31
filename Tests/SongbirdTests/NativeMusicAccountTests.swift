import CryptoKit
import Foundation
import GRDB
import Observation
import SongbirdModels
import SubsonicAPI
import Synchronization
import Testing

@testable import Persistence
@testable import ServerKit

@MainActor
struct NativeMusicAccountTests {
    @Test func nativeAndJellyfinAccountsSwitchAndSignOutIndependently() async throws {
        let nativeServer = nativeAccountServer(requests: NativeAccountRequests())
        let jellyfinServer = ServerTestSession { request in
            let url = try #require(request.url)
            let isPublicInfo = url.path(percentEncoded: false) == "/System/Info/Public"
            return try nativeAccountResponse(
                request, status: isPublicInfo ? 200 : 404,
                body: isPublicInfo ? #"{"Id":"jellyfin-server","ServerName":"Home Music","Version":"10.11"}"# : ""
            )
        }
        defer { withExtendedLifetime((nativeServer, jellyfinServer)) {} }
        let database = try AppDatabase.makeInMemory()
        let tokens = NativeAccountTokens()
        let manager = nativeAccountManager(database: database, tokens: tokens, server: nativeServer)
        let detected = try await ServerProbe(session: nativeServer.session).detect(at: nativeServer.address)
        let native = try await manager.signIn(
            server: detected, username: "listener", password: "fixture-native-password")
        let summary = try await ServerProbe(session: jellyfinServer.session).summary(at: jellyfinServer.address)
        let jellyfin = try await manager.addAccount(
            server: summary,
            result: SignInResult(
                serverId: summary.id, userId: "other-listener", userName: "Other Listener",
                accessToken: "fixture-jellyfin-token"
            )
        )

        #expect(manager.accounts.count == 2)
        #expect(manager.currentServerKind == .jellyfin)
        #expect(manager.currentConnection?.authorization.contains("fixture-jellyfin-token") == true)
        await manager.switchTo(native.id)
        #expect(manager.currentAccountId == native.id)
        #expect(manager.currentServerKind == .subsonic)
        #expect(manager.currentConnection == nil)
        #expect(manager.currentMusicConnection?.userId == "listener")
        await manager.switchTo(jellyfin.id)
        #expect(manager.currentServerKind == .jellyfin)
        #expect(manager.currentConnection?.userId == "other-listener")
        // Home shows its rows by these: one missing here is a row that never comes.
        #expect(manager.currentMusicCapabilities == manager.currentConnection?.musicLibrary.capabilities)
        #expect(manager.currentMusicCapabilities?.homeAlbums == true)

        let signedOut = await manager.signOut(native.id)
        let nativeCredential = try tokens.token(for: StoredSubsonicCredentials.storageID(for: native.id))
        let jellyfinToken = try tokens.token(for: jellyfin.id)
        #expect(signedOut)
        #expect(nativeCredential == nil)
        #expect(jellyfinToken == "fixture-jellyfin-token")
        #expect(manager.currentAccountId == jellyfin.id)
        #expect(manager.accounts.map(\.id) == [jellyfin.id])
    }

    @Test func dismissingSignInAfterPublicationCannotCancelCommittedAccountSetup() async throws {
        let requests = NativeAccountRequests()
        let server = nativeAccountServer(requests: requests)
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let manager = nativeAccountManager(database: database, tokens: InMemoryTokenStore(), server: server)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        let caller = Mutex<Task<Account, any Error>?>(nil)
        withObservationTracking {
            _ = manager.currentAccountId
        } onChange: {
            // Mirrors the sign-in view disappearing as soon as its account becomes current.
            caller.withLock { $0?.cancel() }
        }
        let signIn = Task {
            try await manager.signIn(server: detected, username: "listener", password: "fixture-native-password")
        }
        caller.withLock { $0 = signIn }

        let account = try await signIn.value

        #expect(signIn.isCancelled)
        #expect(manager.currentAccountId == account.id)
        #expect(manager.currentReachability == .reachable)
        #expect(manager.currentCapabilitiesKnown)
        #expect(manager.currentMusicConnection?.subsonic != nil)
        #expect(manager.currentMusicCapabilities?.lyrics == true)
    }

    @Test func passwordSignInStoresNativeCredentialsAndRestoresTheBackend() async throws {
        let requests = NativeAccountRequests()
        let server = nativeAccountServer(requests: requests)
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let tokens = NativeAccountTokens()
        let manager = nativeAccountManager(database: database, tokens: tokens, server: server)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        let password = "fixture-native-password"

        let account = try await manager.signIn(server: detected, username: "listener", password: password)
        let storageId = StoredSubsonicCredentials.storageID(for: account.id)
        let savedCredential = try #require(try tokens.token(for: storageId))
        let accessToken = try tokens.token(for: account.id)
        let connection = try #require(manager.currentMusicConnection)
        #expect(storageId != account.id)
        #expect(storageId == StoredSubsonicCredentials.storageID(for: account.id))
        #expect(storageId.uuid.6 & 0xf0 == 0x50)
        #expect(accessToken == nil)
        #expect(tokens.storageIds == [storageId])
        #expect(StoredSubsonicCredentials.decode(savedCredential) == .password(password))
        #expect(!savedCredential.contains(password))
        #expect(manager.currentServerKind == .subsonic)
        #expect(manager.currentConnection == nil)
        #expect(manager.connection(for: account.id) == nil)
        #expect(connection.jellyfin == nil)
        #expect(connection.subsonic != nil)
        #expect(connection.authorization.isEmpty)
        #expect(connection.headers.isEmpty)
        #expect(manager.authorization(for: account.id).isEmpty)
        #expect(connection.capabilities.lyrics)
        #expect(!String(describing: connection).contains(password))
        #expect(connection.scope == manager.currentMusicConnection?.scope)
        let folders = try await connection.musicLibrary.musicLibraries()
        #expect(folders.map(\.id) == ["folder-1", "folder-2"])

        let metadataKey = "musicServerMetadata.\(account.id.uuidString)"
        let metadata = try #require(try database.setting(MusicServerMetadata.self, forKey: metadataKey))
        let publicMetadata = String(decoding: try JSONEncoder().encode(metadata), as: UTF8.self)
        let savedAccounts = try database.accounts()
        let accountJSON = String(decoding: try JSONEncoder().encode(savedAccounts), as: UTF8.self)
        #expect(metadata.kind == .subsonic)
        #expect(!publicMetadata.contains(password))
        #expect(!publicMetadata.contains(savedCredential))
        #expect(!accountJSON.contains(password))
        #expect(!accountJSON.contains(savedCredential))

        let reopened = nativeAccountManager(database: database, tokens: tokens, server: server)
        await reopened.load()
        #expect(reopened.currentAccount?.id == account.id)
        #expect(reopened.serverKind(for: account.id) == .subsonic)
        #expect(reopened.detectedServer(for: account.id)?.productName == "Navidrome")
        #expect(reopened.currentMusicConnection?.subsonic != nil)
        #expect(reopened.currentConnection == nil)
        await reopened.loadUserImage(for: account.id)
        #expect(reopened.userImageURL(for: account.id) == nil)

        let sent = await requests.values
        let signedPing = try #require(
            sent.first { request in
                request.url?.lastPathComponent == "ping.view" && nativeAccountQuery(request)["t"] != nil
            })
        let query = nativeAccountQuery(signedPing)
        let salt = try #require(query["s"])
        let expectedToken = Insecure.MD5.hash(data: Data((password + salt).utf8))
            .map { String(format: "%02x", $0) }.joined()
        #expect(query["u"] == "listener")
        #expect(query["t"] == expectedToken)
        #expect(query["p"] == nil)
        #expect(sent.allSatisfy { !($0.url?.absoluteString.contains(password) ?? false) })
        #expect(!sent.contains { $0.url?.path(percentEncoded: false).contains("allstarr") == true })
        #expect(!sent.contains { $0.url?.path(percentEncoded: false).contains("Users/") == true })

        let signedOut = await reopened.signOut(account.id)
        let removedToken = try tokens.token(for: storageId)
        let removedAccessToken = try tokens.token(for: account.id)
        let removedMetadata = try database.setting(MusicServerMetadata.self, forKey: metadataKey)
        #expect(signedOut)
        #expect(removedToken == nil)
        #expect(removedAccessToken == nil)
        #expect(removedMetadata == nil)
        #expect(reopened.currentMusicConnection == nil)
        #expect(tokens.writes == 1)
        #expect(tokens.removals == 1)
    }

    @Test func incorrectPasswordCannotInsertAnAccountOrCredentials() async throws {
        let requests = NativeAccountRequests()
        let server = nativeAccountServer(requests: requests, rejectsAuthentication: true)
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let tokens = NativeAccountTokens()
        let manager = nativeAccountManager(database: database, tokens: tokens, server: server)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        do {
            _ = try await manager.signIn(server: detected, username: "listener", password: "fixture-native-password")
            Issue.record("Incorrect credentials signed in.")
        } catch let error as ServerError {
            #expect(error == .wrongCredentials)
            #expect(!error.localizedDescription.contains("fixture-native-password"))
        }
        let saved = try database.accounts()
        #expect(saved.isEmpty)
        #expect(manager.accounts.isEmpty)
        #expect(manager.currentMusicConnection == nil)
        #expect(tokens.writes == 0)
    }

    @Test func missingOrInvalidNativeCredentialsNeverCreateAConnection() async throws {
        let requests = NativeAccountRequests()
        let server = nativeAccountServer(requests: requests)
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let tokens = InMemoryTokenStore()
        let manager = nativeAccountManager(database: database, tokens: tokens, server: server)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        let account = try await manager.signIn(
            server: detected, username: "listener", password: "fixture-native-password")
        let storageId = StoredSubsonicCredentials.storageID(for: account.id)
        try tokens.removeToken(for: storageId)

        let missing = nativeAccountManager(database: database, tokens: tokens, server: server)
        await missing.load()
        #expect(missing.currentAccount?.id == account.id)
        #expect(missing.currentMusicConnection == nil)
        #expect(missing.currentConnection == nil)
        try tokens.setToken("untyped-legacy-token", for: storageId)
        let invalid = nativeAccountManager(database: database, tokens: tokens, server: server)
        await invalid.load()
        #expect(invalid.currentMusicConnection == nil)
        #expect(invalid.authorization(for: account.id).isEmpty)
    }

    @Test func missingProductMetadataStillRestoresTheIsolatedNativeCredential() async throws {
        let requests = NativeAccountRequests()
        let server = nativeAccountServer(requests: requests)
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let tokens = NativeAccountTokens()
        let manager = nativeAccountManager(database: database, tokens: tokens, server: server)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        let account = try await manager.signIn(
            server: detected, username: "listener", password: "fixture-native-password")
        try database.setSetting(nil as MusicServerMetadata?, forKey: "musicServerMetadata.\(account.id.uuidString)")

        let reopened = nativeAccountManager(database: database, tokens: tokens, server: server)
        await reopened.load()

        let accessToken = try tokens.token(for: account.id)
        #expect(reopened.currentServerKind == .subsonic)
        #expect(reopened.currentMusicConnection?.subsonic != nil)
        #expect(reopened.currentConnection == nil)
        #expect(accessToken == nil)
        #expect(tokens.storageIds == [StoredSubsonicCredentials.storageID(for: account.id)])
    }

    @Test func folderChangesAndNewCredentialsReplaceTheNativeReadScope() async throws {
        let requests = NativeAccountRequests()
        let server = nativeAccountServer(requests: requests)
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let manager = nativeAccountManager(database: database, tokens: InMemoryTokenStore(), server: server)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        let account = try await manager.signIn(server: detected, username: "listener", password: "first-password")
        let first = try #require(manager.currentMusicConnection)
        let features = manager.currentMusicCapabilities
        try await manager.setMusicLibraries([MusicLibrary(id: "folder-2", name: "Shared")], for: account.id)
        let filtered = try #require(manager.currentMusicConnection)
        #expect(filtered.musicLibraryIds == ["folder-2"])
        #expect(filtered.subsonic?.musicFolderIds == ["folder-2"])
        #expect(filtered.scope != first.scope)
        #expect(filtered.scope == manager.currentMusicConnection?.scope)
        #expect(manager.currentMusicCapabilities == features)
        manager.hiddenPlaylists.hide(
            PlaylistSummary(id: "hidden-playlist", name: "Private", songCount: 0, duration: 0), for: account.id)
        defer { manager.hiddenPlaylists.unhide("hidden-playlist", for: account.id) }
        let hidden = try #require(manager.currentMusicConnection)
        #expect(hidden.scope != filtered.scope)
        #expect(hidden.hiddenPlaylistIds == ["hidden-playlist"])
        #expect(hidden.subsonic?.hiddenPlaylistIds == ["hidden-playlist"])
        let signedIn = try await manager.signIn(
            server: detected, username: "listener", password: "replacement-password")
        let replaced = try #require(manager.currentMusicConnection)
        #expect(signedIn.id == account.id)
        #expect(replaced.musicLibraryIds == ["folder-2"])
        #expect(replaced.hiddenPlaylistIds == ["hidden-playlist"])
        #expect(replaced.credentialGeneration != filtered.credentialGeneration)
        #expect(replaced.scope != filtered.scope)
    }

    @Test func apiKeyAuthenticationRequiresAndVerifiesTheAdvertisedExtension() async throws {
        let requests = NativeAccountRequests()
        let server = nativeAccountServer(requests: requests)
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let tokens = InMemoryTokenStore()
        let manager = nativeAccountManager(database: database, tokens: tokens, server: server)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        let account = try await manager.signIn(server: detected, username: "listener", apiKey: "fixture-api-key")
        let credential = try tokens.token(for: StoredSubsonicCredentials.storageID(for: account.id))
        let accessToken = try tokens.token(for: account.id)
        #expect(StoredSubsonicCredentials.decode(credential) == .apiKey("fixture-api-key"))
        #expect(accessToken == nil)
        let sent = await requests.values
        let signed = sent.filter { nativeAccountQuery($0)["apiKey"] != nil }
        #expect(!signed.isEmpty)
        #expect(signed.allSatisfy { nativeAccountQuery($0)["t"] == nil && nativeAccountQuery($0)["p"] == nil })
        #expect(manager.currentMusicConnection?.authorization == "")
    }

    @Test func nativeFeaturesRemainAvailableWhenRefreshAndRelaunchAreOffline() async throws {
        let requests = NativeAccountRequests()
        let availability = NativeAccountAvailability()
        let server = nativeAccountServer(requests: requests, availability: availability)
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let tokens = InMemoryTokenStore()
        let manager = nativeAccountManager(database: database, tokens: tokens, server: server)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        let account = try await manager.signIn(
            server: detected, username: "listener", password: "fixture-native-password")
        let features = try #require(manager.currentMusicCapabilities)
        #expect(features.lyrics)
        #expect(features.jumpBackIn)
        await availability.goOffline()

        let reachable = await manager.refresh(account)
        #expect(!reachable)
        #expect(manager.currentMusicConnection == nil)
        #expect(manager.currentMusicCapabilities == features)

        let reopened = nativeAccountManager(database: database, tokens: tokens, server: server)
        await reopened.load()
        #expect(reopened.currentMusicConnection == nil)
        #expect(reopened.currentMusicCapabilities == features)
        let signedOut = await reopened.signOut(account.id)
        #expect(signedOut)
        #expect(reopened.currentMusicCapabilities == nil)
        let removed = try database.setting(
            MusicCapabilitySnapshot.self, forKey: "musicServerCapabilities.\(account.id.uuidString)")
        #expect(removed == nil)
    }

    @Test func featuresSavedBeforeAnUpdateStillLoadAndMissOnlyTheNewOne() throws {
        let saved = try JSONEncoder().encode(
            MusicCapabilitySnapshot(MusicServerCapabilities(jumpBackIn: true, albumLists: true, lyrics: true)))
        var older = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        older["albumLists"] = nil

        let loaded = try JSONDecoder().decode(
            MusicCapabilitySnapshot.self, from: JSONSerialization.data(withJSONObject: older))

        #expect(loaded.capabilities == MusicServerCapabilities(jumpBackIn: true, lyrics: true))
    }

    @Test func accountWriteFailureRestoresThePreviousNativeSecretAndReadScope() async throws {
        let requests = NativeAccountRequests()
        let server = nativeAccountServer(requests: requests)
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let tokens = NativeAccountTokens()
        let manager = nativeAccountManager(database: database, tokens: tokens, server: server)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        let account = try await manager.signIn(server: detected, username: "listener", password: "first-password")
        let previous = try #require(manager.currentMusicConnection)
        let storageId = StoredSubsonicCredentials.storageID(for: account.id)
        let previousToken = try tokens.token(for: storageId)
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER native_account_update_failure BEFORE UPDATE ON account
                    BEGIN SELECT RAISE(ABORT, 'account save unavailable'); END;
                    """)
        }

        var failed = false
        do {
            _ = try await manager.signIn(server: detected, username: "listener", password: "replacement-password")
        } catch {
            failed = true
        }
        let restored = try tokens.token(for: storageId)
        let accessToken = try tokens.token(for: account.id)
        #expect(failed)
        #expect(restored == previousToken)
        #expect(accessToken == nil)
        #expect(manager.currentMusicConnection?.scope == previous.scope)
        #expect(manager.currentMusicConnection?.credentialGeneration == previous.credentialGeneration)
        #expect(manager.currentServerKind == .subsonic)
        #expect(tokens.writes == 3)
    }
}

@MainActor
private func nativeAccountManager(
    database: AppDatabase, tokens: any TokenStore, server: ServerTestSession
) -> AccountManager {
    let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "native-device")
    return AccountManager(
        database: database, tokens: tokens, identity: identity,
        auth: JellyfinAuthClient(identity: identity, session: server.session),
        probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session),
        subsonicTransport: SubsonicSessionTransport(session: server.session, securityPolicy: TransportSecurityPolicy())
    )
}

private func nativeAccountServer(
    requests: NativeAccountRequests, rejectsAuthentication: Bool = false, availability: NativeAccountAvailability? = nil
) -> ServerTestSession {
    ServerTestSession { request in
        await requests.record(request)
        if await availability?.isOffline == true { throw URLError(.notConnectedToInternet) }
        let url = try #require(request.url)
        let query = nativeAccountQuery(request)
        let signed = query["t"] != nil || query["apiKey"] != nil
        let body: String
        switch url.lastPathComponent {
        case "ping.view":
            body = signed && !rejectsAuthentication ? nativeAccountPing : nativeAccountRejectedPing
        case "getOpenSubsonicExtensions.view":
            body = nativeAccountExtensions
        case "getMusicFolders.view":
            body =
                #"{"subsonic-response":{"status":"ok","version":"1.16.1","musicFolders":{"musicFolder":[{"id":"folder-1","name":"Music"},{"id":"folder-2","name":"Shared"}]}}}"#
        default:
            return try nativeAccountResponse(request, status: 404, body: "")
        }
        return try nativeAccountResponse(request, status: 200, body: body)
    }
}

private let nativeAccountPing =
    #"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.54.4","openSubsonic":true}}"#
private let nativeAccountRejectedPing =
    #"{"subsonic-response":{"status":"failed","version":"1.16.1","type":"navidrome","serverVersion":"0.54.4","openSubsonic":true,"error":{"code":40,"message":"Rejected fixture-native-password"}}}"#
private let nativeAccountExtensions =
    #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"apiKeyAuthentication","versions":[1]},{"name":"songLyrics","versions":[1]}]}}"#

private actor NativeAccountRequests {
    private(set) var values: [URLRequest] = []
    func record(_ request: URLRequest) { values.append(request) }
}

private actor NativeAccountAvailability {
    private(set) var isOffline = false
    func goOffline() { isOffline = true }
}

private final class NativeAccountTokens: TokenStore, Sendable {
    private struct State {
        var values: [UUID: String] = [:]
        var writes = 0
        var removals = 0
    }

    private let state = Mutex(State())
    var writes: Int { state.withLock { $0.writes } }
    var removals: Int { state.withLock { $0.removals } }
    var storageIds: Set<UUID> { state.withLock { Set($0.values.keys) } }

    func token(for accountId: UUID) throws -> String? { state.withLock { $0.values[accountId] } }

    func setToken(_ token: String, for accountId: UUID) throws {
        state.withLock {
            $0.values[accountId] = token
            $0.writes += 1
        }
    }

    func removeToken(for accountId: UUID) throws {
        state.withLock {
            $0.values[accountId] = nil
            $0.removals += 1
        }
    }
}

private func nativeAccountQuery(_ request: URLRequest) -> [String: String] {
    guard let url = request.url else { return [:] }
    return Dictionary(
        uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
}

private func nativeAccountResponse(_ request: URLRequest, status: Int, body: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}
