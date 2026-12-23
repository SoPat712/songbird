import Foundation
import OpenAPIURLSession
import Persistence
import SongbirdModels
import Testing

@testable import ServerKit

@MainActor
@Suite(.patientLimit)
struct AccountIssueTests {
    @Test func aRefusedReadTheServerConfirmsMarksTheSignInAsExpired() async throws {
        let replies = IssueReplies(account: 401)
        let fixture = try IssueFixture(replies: replies)
        defer { withExtendedLifetime(fixture) {} }
        await fixture.manager.load()
        #expect(fixture.manager.currentIssue == nil)

        try await fixture.readAnAlbum()
        while fixture.manager.currentIssue == nil { try await Task.sleep(for: .milliseconds(5)) }

        #expect(fixture.manager.currentIssue == .signInExpired)
        // The server itself is there, so nothing else about the account changes.
        #expect(fixture.manager.currentReachability == .reachable)
        #expect(fixture.manager.currentConnection != nil)
        #expect(await replies.accountRequests == 1)

        // The server takes the sign-in again: the next check of the server clears the mark.
        await replies.setAccount(200)
        await fixture.manager.refresh(fixture.account)
        await fixture.manager.finishSignInCheck(for: fixture.account.id)
        #expect(fixture.manager.currentIssue == nil)
    }

    @Test func aSingleRefusedRouteSaysNothingAboutTheSignIn() async throws {
        let replies = IssueReplies(account: 200)
        let fixture = try IssueFixture(replies: replies)
        defer { withExtendedLifetime(fixture) {} }
        await fixture.manager.load()

        try await fixture.readAnAlbum()
        while await replies.accountRequests == 0 { try await Task.sleep(for: .milliseconds(5)) }
        await fixture.manager.finishSignInCheck(for: fixture.account.id)
        #expect(fixture.manager.currentIssue == nil)

        // The same route answering 401 again doesn't ask about the sign-in again.
        try await fixture.readAnAlbum()
        await fixture.manager.finishSignInCheck(for: fixture.account.id)
        #expect(await replies.accountRequests == 1)
    }

    /// A proxy in front of the server that wants its own headers answers everything with 401.
    @Test func aProxyThatRefusesEverythingIsNotAnExpiredSignIn() async throws {
        let replies = IssueReplies(account: 401)
        let fixture = try IssueFixture(replies: replies)
        defer { withExtendedLifetime(fixture) {} }
        await fixture.manager.load()
        await replies.refuseEverything()

        try await fixture.readAnAlbum()
        while await replies.publicRefusals == 0 { try await Task.sleep(for: .milliseconds(5)) }
        await fixture.manager.finishSignInCheck(for: fixture.account.id)
        #expect(fixture.manager.currentIssue == nil)
    }

    @Test func signingInAgainClearsTheMark() async throws {
        let replies = IssueReplies(account: 401)
        let fixture = try IssueFixture(replies: replies)
        defer { withExtendedLifetime(fixture) {} }
        await fixture.manager.load()
        try await fixture.readAnAlbum()
        while fixture.manager.currentIssue == nil { try await Task.sleep(for: .milliseconds(5)) }

        await replies.setAccount(200)
        let saved = try await fixture.manager.addAccount(
            server: ServerSummary(id: "server-1", name: "Home", version: "10.10.7", address: fixture.server.address),
            result: SignInResult(serverId: "server-1", userId: "user-1", userName: "Listener", accessToken: "new"))

        #expect(saved.id == fixture.account.id)
        #expect(fixture.manager.currentIssue == nil)
    }

    @Test func aServerOlderThanSongbirdNeedsIsMarkedUntilItIsUpdated() async throws {
        let replies = IssueReplies(account: 200, version: "10.8.13")
        let fixture = try IssueFixture(replies: replies)
        defer { withExtendedLifetime(fixture) {} }
        await fixture.manager.load()
        #expect(fixture.manager.currentIssue == .serverTooOld(version: "10.8.13"))
        #expect(fixture.manager.currentIssue?.message.contains("10.9") == true)

        await replies.setVersion("10.11.0")
        await fixture.manager.refresh(fixture.account)
        #expect(fixture.manager.currentIssue == nil)
    }

    @Test func laterChecksOfAServerThatDidNotAnswerWaitLonger() {
        #expect((0...4).map { AccountManager.probeLimit(afterMisses: $0) } == [4, 8, 15, 15, 15])
    }

    /// An account saved as allstarr because a proxy refused the first look, which allstarr has never answered.
    @Test(arguments: [(403, "<html>Forbidden</html>", false), (401, #"{"code":"unauthorized","error":"No."}"#, true)])
    func onlyAllstarrsOwnRefusalKeepsAnAccountAllstarr(status: Int, body: String, staysAllstarr: Bool) async throws {
        let replies = IssueReplies(account: 200, session: (status, body))
        let fixture = try IssueFixture(replies: replies, isAllstarr: true)
        defer { withExtendedLifetime(fixture) {} }
        await fixture.manager.load()
        #expect(fixture.manager.currentAccount?.isAllstarr == staysAllstarr)
        #expect(fixture.manager.currentServerKind == (staysAllstarr ? .allstarr : .jellyfin))
    }

    @Test func signingOutEndsTheSessionOnTheServerToo() async throws {
        let replies = IssueReplies(account: 200)
        let fixture = try IssueFixture(replies: replies)
        defer { withExtendedLifetime(fixture) {} }
        await fixture.manager.load()
        for _ in 0..<5 where fixture.manager.currentConnection == nil { await fixture.manager.refresh(fixture.account) }
        fixture.manager.serverSignOutDelay = .zero

        #expect(await fixture.manager.signOut(fixture.account.id))
        await fixture.manager.serverSignOut?.value

        let logouts = await replies.logouts
        #expect(logouts.count == 1)
        #expect(logouts.first?.httpMethod == "POST")
        #expect(logouts.first?.value(forHTTPHeaderField: "Authorization")?.contains("old") == true)
        #expect(fixture.manager.accounts.isEmpty)
    }

    /// Without a server to tell, the phone is signed out all the same.
    @Test func aServerThatCannotBeReachedDoesNotHoldUpSigningOut() async throws {
        let replies = IssueReplies(account: 401)
        let fixture = try IssueFixture(replies: replies)
        defer { withExtendedLifetime(fixture) {} }
        await replies.refuseEverything()
        await fixture.manager.load()

        #expect(await fixture.manager.signOut(fixture.account.id))
        #expect(fixture.manager.serverSignOut == nil)
        #expect(await replies.logouts.isEmpty)
        #expect(fixture.manager.accounts.isEmpty)
    }
}

@MainActor
private final class IssueFixture {
    let server: ServerTestSession
    let account: Account
    let manager: AccountManager

    init(replies: IssueReplies, isAllstarr: Bool = false) throws {
        server = ServerTestSession { try await replies.response(to: $0) }
        let database = try AppDatabase.makeInMemory()
        account = try database.save(
            Account(
                serverId: "server-1", serverName: "Home", userId: "user-1", userName: "Listener",
                addresses: [server.address], isAllstarr: isAllstarr))
        let tokens = InMemoryTokenStore()
        try tokens.setToken("old", for: account.id)
        let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "test-device")
        manager = AccountManager(
            database: database, tokens: tokens, identity: identity,
            auth: JellyfinAuthClient(identity: identity, session: server.session),
            probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session),
            listenerSession: server.session
        )
    }

    func readAnAlbum() async throws {
        // A look at the server has four seconds, which a Mac that pauses the tests can use up.
        for _ in 0..<5 where manager.currentConnection == nil { await manager.refresh(account) }
        let connection = try #require(manager.currentConnection)
        let library = JellyfinLibrary(
            connection: connection, transport: URLSessionTransport(configuration: .init(session: server.session)))
        await #expect(throws: (any Error).self) { try await library.album(id: "album-1") }
    }
}

private actor IssueReplies {
    private(set) var accountRequests = 0
    private(set) var publicRefusals = 0
    private(set) var logouts: [URLRequest] = []
    private var account: Int
    private var version: String
    private let session: (status: Int, body: String)
    private var refusesEverything = false

    init(account: Int, version: String = "10.10.7", session: (Int, String) = (404, "")) {
        self.account = account
        self.version = version
        self.session = session
    }

    func setAccount(_ status: Int) { account = status }
    func setVersion(_ version: String) { self.version = version }
    func refuseEverything() { refusesEverything = true }

    func response(to request: URLRequest) throws -> (HTTPURLResponse, Data) {
        switch request.url?.path {
        case "/System/Info/Public":
            if refusesEverything {
                publicRefusals += 1
                return try reply(request, 401, "")
            }
            return try reply(
                request, 200,
                #"{"Id":"server-1","ServerName":"Home","Version":"\#(version)","ProductName":"Jellyfin Server"}"#)
        case "/allstarr/v1/session": return try reply(request, session.status, session.body)
        case "/Sessions/Logout":
            logouts.append(request)
            return try reply(request, 204, "")
        case "/Users/Me":
            accountRequests += 1
            return try reply(request, account, #"{"Id":"user-1"}"#)
        default: return try reply(request, 401, "")
        }
    }

    private func reply(_ request: URLRequest, _ status: Int, _ body: String) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]))
        return (response, Data(body.utf8))
    }
}
