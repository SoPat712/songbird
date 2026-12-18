import Foundation
import Persistence
import SongbirdModels
import Testing

@testable import ServerKit

/// A server whose certificate iOS doesn't trust, self-signed or signed by a private authority, is reached once the
/// listener has trusted that one certificate for that one host: what is decided for each certificate a
/// server presents, how a fingerprint is written and read, which hosts a pin counts for, and where pins are kept.
struct ServerTrustDecisionTests {
    private static let pinned = String(repeating: "A1", count: 32)
    private static let other = String(repeating: "B2", count: 32)

    @Test func aHostWithoutAPinIsLeftToTheSystem() {
        #expect(
            ServerTrust.verdict(pins: [], fingerprint: Self.other, systemTrusts: true)
                == ServerTrust.Verdict(action: .performDefaultHandling, remembersCertificate: false))
        // iOS turns it away by itself; the certificate is kept so that the listener can be shown it.
        #expect(
            ServerTrust.verdict(pins: [], fingerprint: Self.other, systemTrusts: false)
                == ServerTrust.Verdict(action: .performDefaultHandling, remembersCertificate: true))
        // Nothing is ever accepted without a pin, readable certificate or not.
        #expect(ServerTrust.verdict(pins: [], fingerprint: nil, systemTrusts: false).action == .performDefaultHandling)
    }

    @Test func thePinnedCertificateIsLetThroughWithoutAskingTheSystem() {
        var asked = false
        func systemTrusts() -> Bool {
            asked = true
            return false
        }
        let verdict = ServerTrust.verdict(
            pins: [Self.pinned, Self.other], fingerprint: Self.pinned, systemTrusts: systemTrusts()
        )
        #expect(verdict == ServerTrust.Verdict(action: .useCredential, remembersCertificate: false))
        #expect(!asked)
    }

    @Test func aPinnedHostThatMovedToACertificateTheSystemTrustsIsLeftToTheSystem() {
        #expect(
            ServerTrust.verdict(pins: [Self.pinned], fingerprint: Self.other, systemTrusts: true)
                == ServerTrust.Verdict(action: .performDefaultHandling, remembersCertificate: false))
    }

    @Test func aPinnedHostPresentingAnotherUntrustedCertificateIsRefused() {
        #expect(
            ServerTrust.verdict(pins: [Self.pinned], fingerprint: Self.other, systemTrusts: false)
                == ServerTrust.Verdict(action: .cancel, remembersCertificate: true))
        // A certificate that can't be read matches no pin.
        #expect(ServerTrust.verdict(pins: [Self.pinned], fingerprint: nil, systemTrusts: false).action == .cancel)
    }
}

struct ServerTrustRegistryTests {
    private let trusted = ServerCertificate(der: Data("trusted".utf8), subject: "music.example")
    private let replacement = ServerCertificate(der: Data("replacement".utf8), subject: "music.example")

    @Test func aCertificateTurnedAwayIsRememberedForItsHostUntilTheHostIsLetThrough() {
        let trust = ServerTrust()
        // No pin and iOS says no: left to iOS, which fails the connection, and kept for the sign-in screen.
        let first = trust.verdict(forHost: "Music.Example", presenting: trusted, systemTrusts: false)
        #expect(first == ServerTrust.Verdict(action: .performDefaultHandling, remembersCertificate: true))
        #expect(trust.untrustedCertificate(forHost: "music.example") == trusted)
        #expect(trust.untrustedCertificate(forHost: "other.example") == nil)

        // The listener trusts it: the same certificate is let through and no longer counts as turned away.
        let owner = UUID()
        trust.setPins(ServerTrustPins(host: "music.example", certificate: trusted), for: owner)
        let pinned = trust.verdict(forHost: "music.example", presenting: trusted, systemTrusts: false)
        #expect(pinned.action == .useCredential)
        #expect(trust.untrustedCertificate(forHost: "music.example") == nil)

        // The server presents another one: refused, and kept as the certificate that changed.
        let changed = trust.verdict(forHost: "music.example", presenting: replacement, systemTrusts: false)
        #expect(changed == ServerTrust.Verdict(action: .cancel, remembersCertificate: true))
        #expect(trust.untrustedCertificate(forHost: "music.example") == replacement)

        // The server moves to a certificate iOS trusts: iOS decides, and nothing is left to show.
        let moved = trust.verdict(forHost: "music.example", presenting: replacement, systemTrusts: true)
        #expect(moved.action == .performDefaultHandling)
        #expect(trust.untrustedCertificate(forHost: "music.example") == nil)
    }

    @Test func aPinCountsForItsHostAloneWhateverThePort() {
        let trust = ServerTrust()
        trust.setPins(ServerTrustPins(host: "music.example", certificate: trusted), for: UUID())
        #expect(trust.fingerprints(forHost: "MUSIC.example.") == [trusted.fingerprint])
        // Another host presenting the very same certificate has no pin: a redirect there is iOS's to judge.
        #expect(trust.fingerprints(forHost: "cdn.example").isEmpty)
        #expect(trust.fingerprints(forHost: "sub.music.example").isEmpty)
        let elsewhere = trust.verdict(forHost: "cdn.example", presenting: trusted, systemTrusts: false)
        #expect(elsewhere.action == .performDefaultHandling)
    }

    @Test func eachOwnerTrustsForItselfAndLeavesWithItsOwnPins() {
        let trust = ServerTrust()
        let account = UUID()
        let signIn = UUID()
        trust.setPins(ServerTrustPins(host: "music.example", certificate: trusted), for: account)
        trust.setPins(ServerTrustPins(host: "music.example", certificate: replacement), for: signIn)
        #expect(trust.fingerprints(forHost: "music.example") == [trusted.fingerprint, replacement.fingerprint])

        // The sign-in attempt ends: what the account trusts stays.
        trust.removePins(for: signIn)
        #expect(trust.fingerprints(forHost: "music.example") == [trusted.fingerprint])
        // No pins at all is the same as leaving.
        trust.setPins(ServerTrustPins(), for: account)
        #expect(trust.fingerprints(forHost: "music.example").isEmpty)
    }

    @Test func aTurnedAwayCertificateCanBeForgottenBeforeAskingAgain() {
        let trust = ServerTrust()
        _ = trust.verdict(forHost: "music.example", presenting: trusted, systemTrusts: false)
        trust.forgetUntrustedCertificate(forHost: "MUSIC.example")
        #expect(trust.untrustedCertificate(forHost: "music.example") == nil)
    }
}

struct ServerCertificateTests {
    // The SHA-256 of no bytes at all.
    private static let emptyDigest = "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855"

    @Test func aFingerprintIsTheSHA256OfTheCertificatesBytesInUppercaseHex() {
        #expect(ServerCertificate(der: Data()).fingerprint == Self.emptyDigest)
        #expect(ServerCertificate(der: Data("a".utf8)).fingerprint != Self.emptyDigest)
    }

    @Test(arguments: [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "E3:B0:C4:42:98:FC:1C:14:9A:FB:F4:C8:99:6F:B9:24:27:AE:41:E4:64:9B:93:4C:A4:95:99:1B:78:52:B8:55",
        " E3 B0 C4 42 98 FC 1C 14 9A FB F4 C8 99 6F B9 24 27 AE 41 E4 64 9B 93 4C A4 95 99 1B 78 52 B8 55\n",
    ])
    func aFingerprintIsReadInAnyUsualSpelling(text: String) {
        #expect(ServerCertificate(fingerprint: text)?.fingerprint == Self.emptyDigest)
    }

    @Test(arguments: [
        "", "E3B0", "not a fingerprint",
        // One digit short, one too many, and a letter that is no hex digit.
        "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B85",
        "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B8550",
        "G3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855",
    ])
    func whatIsNotASHA256FingerprintIsNoCertificate(text: String) {
        #expect(ServerCertificate(fingerprint: text) == nil)
        #expect(ServerCertificate.normalizedFingerprint(text) == nil)
    }

    @Test func theFingerprintIsShownInPairsThatReadBackAsTheSameFingerprint() throws {
        let certificate = try #require(ServerCertificate(fingerprint: Self.emptyDigest))
        let shown = certificate.groupedFingerprint
        #expect(shown.hasPrefix("E3 B0 C4 42 "))
        #expect(shown.hasSuffix(" B8 55"))
        #expect(shown.split(separator: " ").count == 32)
        #expect(shown.split(separator: " ").allSatisfy { $0.count == 2 })
        #expect(ServerCertificate.normalizedFingerprint(shown) == Self.emptyDigest)
    }

    @Test func aSavedCertificateIsCheckedAgainWhenRead() throws {
        let expires = Date(timeIntervalSince1970: 1_900_000_000)
        let certificate = ServerCertificate(der: Data("saved".utf8), subject: " music.example ", expires: expires)
        #expect(certificate.subject == "music.example")
        let read = try JSONDecoder().decode(ServerCertificate.self, from: JSONEncoder().encode(certificate))
        #expect(read == certificate)
        #expect(read.expires == expires)

        // Stored data can never pin something that isn't a fingerprint, and a spelling with colons is tidied.
        let invalid = Data(#"{"fingerprint":"trust-everything","subject":""}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(ServerCertificate.self, from: invalid) }
        let spelled = Data(
            #"{"fingerprint":"\#(ServerCertificate(der: Data()).groupedFingerprint.lowercased())"}"#.utf8)
        #expect(try JSONDecoder().decode(ServerCertificate.self, from: spelled).fingerprint == Self.emptyDigest)
    }
}

struct ServerTrustHostTests {
    @Test func aHostIsKeptInLowercaseWithoutBracketsOrATrailingDot() {
        #expect(ServerTrust.hostKey("Music.Example.") == "music.example")
        #expect(ServerTrust.hostKey(" 192.168.1.20 ") == "192.168.1.20")
        #expect(ServerTrust.hostKey("[FD00::1]") == "fd00::1")
        #expect(ServerTrust.hostKey("") == nil)
        #expect(ServerTrust.hostKey(".") == nil)
    }

    @Test(arguments: [
        ("https://music.example/jellyfin", "https://MUSIC.Example:8443/Audio/song/stream"),
        ("https://music.example", "http://music.example.:8096/other"),
        ("https://192.168.1.20:8920", "https://192.168.1.20/web"),
    ])
    func addressesAtTheSameHostShareAKeyAsRedirectsGoByIt(first: String, second: String) throws {
        let first = try #require(URL(string: first))
        let second = try #require(URL(string: second))
        #expect(RedirectHeaders.isSameHost(first, second))
        #expect(ServerTrust.hostKey(for: first) != nil)
        #expect(ServerTrust.hostKey(for: first) == ServerTrust.hostKey(for: second))
    }

    @Test(arguments: [
        ("https://music.example", "https://music.example.evil.test"),
        ("https://music.example", "https://sub.music.example"),
        ("https://music.example", "https://example"),
    ])
    func addressesAtAnotherHostDoNot(first: String, second: String) throws {
        let first = try #require(URL(string: first))
        let second = try #require(URL(string: second))
        #expect(!RedirectHeaders.isSameHost(first, second))
        #expect(ServerTrust.hostKey(for: first) != ServerTrust.hostKey(for: second))
    }

    @Test func anAddressWithoutAHostHasNoKey() throws {
        let address = try #require(URL(string: "file:///jellyfin"))
        #expect(ServerTrust.hostKey(for: address) == nil)
    }
}

struct ServerTrustPinsTests {
    private let home = ServerCertificate(der: Data("home".utf8), subject: "nas.local")
    private let away = ServerCertificate(der: Data("away".utf8), subject: "music.example")

    @Test func oneCertificateIsTrustedForEachHost() {
        var pins = ServerTrustPins(host: "NAS.local.", certificate: home)
        #expect(!pins.isEmpty)
        #expect(pins.hosts == ["nas.local"])
        #expect(pins.certificate(forHost: "nas.LOCAL") == home)
        #expect(pins.certificate(forHost: "music.example") == nil)

        // Trusting another certificate for the host replaces the one it had.
        pins.trust(away, forHost: "nas.local")
        #expect(pins.certificate(forHost: "nas.local") == away)
        pins.stopTrusting(host: "Nas.Local")
        #expect(pins.isEmpty)
        #expect(ServerTrustPins(host: "", certificate: home).isEmpty)
    }

    @Test func pinsAreJoinedHostByHostAndLimitedToAnAccountsAddresses() throws {
        let known = ServerTrustPins(host: "nas.local", certificate: home)
        let merged = known.merging(ServerTrustPins(host: "music.example", certificate: away))
        #expect(merged.hosts == ["music.example", "nas.local"])
        // Where both name a host, the later trust is the one kept.
        let replaced = known.merging(ServerTrustPins(host: "nas.local", certificate: away))
        #expect(replaced.certificate(forHost: "nas.local") == away)
        #expect(merged.merging(ServerTrustPins()) == merged)

        let address = try #require(URL(string: "https://Music.Example:8443/jellyfin"))
        #expect(merged.limited(to: [address]) == ServerTrustPins(host: "music.example", certificate: away))
        #expect(merged.limited(to: []).isEmpty)
    }

    @Test func savedPinsRoundTripWithTheirHostsWrittenOneWay() throws {
        var pins = ServerTrustPins(host: "nas.local", certificate: home)
        pins.trust(away, forHost: "music.example")
        #expect(try JSONDecoder().decode(ServerTrustPins.self, from: JSONEncoder().encode(pins)) == pins)

        let saved = Data(#"{"NAS.Local.":{"fingerprint":"\#(home.fingerprint)","subject":"nas.local"}}"#.utf8)
        #expect(try JSONDecoder().decode(ServerTrustPins.self, from: saved).certificate(forHost: "nas.local") == home)
    }

    @Test func theKeychainPayloadRoundTripsAndUnreadableOnesTrustNothing() throws {
        let pins = ServerTrustPins(host: "music.example", certificate: away)
        #expect(try StoredServerTrust.decode(StoredServerTrust.encode(pins)) == pins)
        #expect(StoredServerTrust.decode(nil).isEmpty)
        #expect(StoredServerTrust.decode("an access token").isEmpty)
        // Headers saved for the account are not pins.
        #expect(try StoredServerTrust.decode(StoredCustomHeaders.encode(CustomHeaders())).isEmpty)
        let accountId = UUID()
        // Apart from the account's token, its native Subsonic credentials and its custom headers.
        #expect(StoredServerTrust.storageID(for: accountId) != accountId)
        #expect(StoredServerTrust.storageID(for: accountId) != StoredSubsonicCredentials.storageID(for: accountId))
        #expect(StoredServerTrust.storageID(for: accountId) != StoredCustomHeaders.storageID(for: accountId))
        #expect(StoredServerTrust.storageID(for: accountId) == StoredServerTrust.storageID(for: accountId))
    }
}

@MainActor
struct AccountServerTrustTests {
    private static let certificate = ServerCertificate(
        der: Data("self-signed".utf8), subject: "Music", expires: Date(timeIntervalSince1970: 1_900_000_000)
    )

    @Test func aCertificateTrustedAtSignInIsKeptWithTheAccountAndForgottenAtSignOut() async throws {
        let fixture = try Fixture()
        defer { withExtendedLifetime(fixture.server) {} }
        let first = fixture.manager()
        let account = try await first.addAccount(
            server: fixture.summary, result: fixture.result, trustedCertificates: fixture.pins(Self.certificate)
        )

        #expect(first.trustedCertificates(for: account.id) == fixture.pins(Self.certificate))
        // The sessions are told, so the server is let through from the next connection on.
        #expect(fixture.trust.fingerprints(forHost: fixture.host) == [Self.certificate.fingerprint])
        // Beside the token, under a key of its own, with only a mark in the database.
        #expect(try fixture.tokens.token(for: account.id) == "test-token")
        let stored = try fixture.tokens.token(for: StoredServerTrust.storageID(for: account.id))
        #expect(StoredServerTrust.decode(stored) == fixture.pins(Self.certificate))
        #expect(try fixture.database.setting(Bool.self, forKey: "serverTrust.\(account.id.uuidString)") == true)

        // The next launch reads the pin back before it asks the server anything.
        let relaunched = Fixture(relaunching: fixture)
        let restored = relaunched.manager()
        #expect(relaunched.trust.fingerprints(forHost: fixture.host).isEmpty)
        await restored.load()
        #expect(restored.trustedCertificates(for: account.id) == fixture.pins(Self.certificate))
        #expect(relaunched.trust.fingerprints(forHost: fixture.host) == [Self.certificate.fingerprint])

        // Signing in again without trusting anything keeps what the account trusts.
        _ = try await restored.addAccount(server: fixture.summary, result: fixture.result)
        #expect(restored.trustedCertificates(for: account.id) == fixture.pins(Self.certificate))

        // Removing the account removes the pin, from the Keychain and from the sessions.
        #expect(await restored.signOut(account.id))
        #expect(restored.trustedCertificates(for: account.id).isEmpty)
        #expect(relaunched.trust.fingerprints(forHost: fixture.host).isEmpty)
        #expect(try fixture.tokens.token(for: StoredServerTrust.storageID(for: account.id)) == nil)
        #expect(try fixture.tokens.token(for: account.id) == nil)
        #expect(try fixture.database.setting(Bool.self, forKey: "serverTrust.\(account.id.uuidString)") == nil)
    }

    @Test func anAccountThatTrustedNothingKeepsNothing() async throws {
        let fixture = try Fixture()
        defer { withExtendedLifetime(fixture.server) {} }
        let manager = fixture.manager()
        let account = try await manager.addAccount(server: fixture.summary, result: fixture.result)
        #expect(manager.trustedCertificates(for: account.id).isEmpty)
        #expect(fixture.trust.fingerprints(forHost: fixture.host).isEmpty)
        #expect(try fixture.tokens.token(for: StoredServerTrust.storageID(for: account.id)) == nil)
        #expect(try fixture.database.setting(Bool.self, forKey: "serverTrust.\(account.id.uuidString)") == nil)
    }

    @Test func trustingANewCertificateOrNoneOnTheAccountPageRebuildsTheConnection() async throws {
        let fixture = try Fixture()
        defer { withExtendedLifetime(fixture.server) {} }
        let manager = fixture.manager()
        let account = try await manager.addAccount(
            server: fixture.summary, result: fixture.result, trustedCertificates: fixture.pins(Self.certificate)
        )
        let previous = try #require(manager.currentConnection)

        // The server's certificate changed and the listener trusts the new one.
        let replacement = ServerCertificate(der: Data("replacement".utf8), subject: "Music")
        try await manager.setTrustedCertificates(fixture.pins(replacement), for: account.id)
        #expect(manager.trustedCertificates(for: account.id) == fixture.pins(replacement))
        #expect(fixture.trust.fingerprints(forHost: fixture.host) == [replacement.fingerprint])
        // Reads and prepared streams made under the old trust are told apart from the ones made under the new.
        let current = try #require(manager.currentConnection)
        #expect(current.credentialGeneration != previous.credentialGeneration)
        let stored = try fixture.tokens.token(for: StoredServerTrust.storageID(for: account.id))
        #expect(StoredServerTrust.decode(stored) == fixture.pins(replacement))

        // The listener stops trusting it: nothing is kept, and the sessions let the server through no longer.
        try await manager.setTrustedCertificates(ServerTrustPins(), for: account.id)
        #expect(manager.trustedCertificates(for: account.id).isEmpty)
        #expect(fixture.trust.fingerprints(forHost: fixture.host).isEmpty)
        #expect(try fixture.tokens.token(for: StoredServerTrust.storageID(for: account.id)) == nil)
        #expect(try fixture.database.setting(Bool.self, forKey: "serverTrust.\(account.id.uuidString)") == nil)
    }

    @Test func anotherAccountAtTheSameServerKeepsTheTrustForItself() async throws {
        let fixture = try Fixture()
        defer { withExtendedLifetime(fixture.server) {} }
        let manager = fixture.manager()
        let first = try await manager.addAccount(
            server: fixture.summary, result: fixture.result, trustedCertificates: fixture.pins(Self.certificate)
        )
        // The second sign-in was let through by the first account's pin, so the listener was asked nothing.
        let second = try await manager.addAccount(
            server: fixture.summary,
            result: SignInResult(serverId: "server", userId: "second", userName: "Second", accessToken: "second-token")
        )
        #expect(second.id != first.id)
        #expect(manager.trustedCertificates(for: second.id) == fixture.pins(Self.certificate))

        #expect(await manager.signOut(first.id))
        #expect(manager.trustedCertificates(for: second.id) == fixture.pins(Self.certificate))
        #expect(fixture.trust.fingerprints(forHost: fixture.host) == [Self.certificate.fingerprint])
    }

    @Test func trustCountsOnlyForTheHostsOfTheAccountsAddresses() async throws {
        let fixture = try Fixture()
        defer { withExtendedLifetime(fixture.server) {} }
        let manager = fixture.manager()
        var pins = fixture.pins(Self.certificate)
        pins.trust(Self.certificate, forHost: "elsewhere.example")
        let account = try await manager.addAccount(
            server: fixture.summary, result: fixture.result, trustedCertificates: pins
        )
        #expect(manager.trustedCertificates(for: account.id) == fixture.pins(Self.certificate))
        #expect(fixture.trust.fingerprints(forHost: "elsewhere.example").isEmpty)
    }

    @Test func aSubsonicAccountKeepsItsTrustedCertificateToo() async throws {
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let signed = query.contains { $0.name == "t" }
            let body: String
            switch url.lastPathComponent {
            case "ping.view":
                body =
                    signed
                    ? #"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.54.4","openSubsonic":true}}"#
                    : #"{"subsonic-response":{"status":"failed","version":"1.16.1","type":"navidrome","serverVersion":"0.54.4","openSubsonic":true,"error":{"code":40,"message":"Wrong username or password"}}}"#
            case "getOpenSubsonicExtensions.view":
                body = #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[]}}"#
            default:
                return (
                    try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)),
                    Data()
                )
            }
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                ))
            return (response, Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let trust = ServerTrust()
        let tokens = InMemoryTokenStore()
        let identity = ClientIdentity(version: "1", deviceName: "Tests", deviceId: "device")
        let database = try AppDatabase.makeInMemory()
        let manager = AccountManager(
            database: database, tokens: tokens, identity: identity,
            auth: JellyfinAuthClient(identity: identity, session: server.session),
            probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session),
            subsonicTransport: SubsonicSessionTransport(
                session: server.session, securityPolicy: TransportSecurityPolicy()),
            serverTrust: trust
        )
        let host = try #require(ServerTrust.hostKey(for: server.address))
        let pins = ServerTrustPins(host: host, certificate: Self.certificate)
        let detected = try await ServerProbe(session: server.session).detect(at: server.address)
        #expect(detected.kind == .subsonic)

        let account = try await manager.signIn(
            server: detected, username: "listener", password: "fixture-password", trustedCertificates: pins
        )
        #expect(manager.serverKind(for: account.id) == .subsonic)
        #expect(manager.trustedCertificates(for: account.id) == pins)
        #expect(trust.fingerprints(forHost: host) == [Self.certificate.fingerprint])
        #expect(try StoredServerTrust.decode(tokens.token(for: StoredServerTrust.storageID(for: account.id))) == pins)

        #expect(await manager.signOut(account.id))
        #expect(trust.fingerprints(forHost: host).isEmpty)
        #expect(try tokens.token(for: StoredServerTrust.storageID(for: account.id)) == nil)
    }

    private struct Fixture {
        let server: ServerTestSession
        let database: AppDatabase
        let tokens: InMemoryTokenStore
        /// Each launch has its own registry, as the app's one starts empty.
        let trust = ServerTrust()
        let identity = ClientIdentity(version: "1", deviceName: "Tests", deviceId: "device")
        let summary: ServerSummary
        let host: String
        let result = SignInResult(
            serverId: "server", userId: "listener", userName: "Listener", accessToken: "test-token")

        init() throws {
            server = ServerTestSession { request in
                let url = try #require(request.url)
                let isProbe = url.path(percentEncoded: false) == "/System/Info/Public"
                let response = try #require(
                    HTTPURLResponse(
                        url: url, statusCode: isProbe ? 200 : 404, httpVersion: nil, headerFields: nil
                    ))
                return (response, isProbe ? Data(#"{"Id":"server","ServerName":"Music"}"#.utf8) : Data())
            }
            database = try AppDatabase.makeInMemory()
            tokens = InMemoryTokenStore()
            summary = ServerSummary(id: "server", name: "Music", version: nil, address: server.address)
            host = try #require(ServerTrust.hostKey(for: server.address))
        }

        /// The same server, database and Keychain after the app was closed and opened again.
        init(relaunching earlier: Fixture) {
            server = earlier.server
            database = earlier.database
            tokens = earlier.tokens
            summary = earlier.summary
            host = earlier.host
        }

        func pins(_ certificate: ServerCertificate) -> ServerTrustPins {
            ServerTrustPins(host: host, certificate: certificate)
        }

        @MainActor func manager() -> AccountManager {
            AccountManager(
                database: database, tokens: tokens, identity: identity,
                auth: JellyfinAuthClient(identity: identity, session: server.session),
                probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session),
                serverTrust: trust
            )
        }
    }
}
