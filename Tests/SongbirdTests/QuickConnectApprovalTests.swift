import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct QuickConnectApprovalTests {
    @Test func approvingSendsTheCodeAsTheSignedInListener() async throws {
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            return try approvalReply(request, 200, "true")
        }
        defer { withExtendedLifetime(server) {} }
        let connection = JellyfinConnection(
            baseURL: server.address.appending(path: "music"), authorization: #"MediaBrowser Token="listener-token""#,
            deviceId: "phone", userId: "listener", isAllstarr: false,
            customHeaders: CustomHeaders([
                CustomHeader(name: "CF-Access-Client-Id", value: "example.access"),
                CustomHeader(name: "Authorization", value: "the proxy's"),
            ]))
        try await QuickConnectApproval(connection: connection, session: server.session).approve("012345")

        let request = try #require(requests.withLock { $0 }.first)
        #expect(requests.withLock { $0.count } == 1)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/music/QuickConnect/Authorize")
        #expect(request.url?.query() == "code=012345")
        #expect(request.value(forHTTPHeaderField: "Authorization") == #"MediaBrowser Token="listener-token""#)
        #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Id") == "example.access")
        #expect(request.httpBody == nil)
    }

    @Test(arguments: [("true", true), ("false", false)])
    func theServerSaysWhetherQuickConnectIsOn(body: String, isOn: Bool) async throws {
        let server = ServerTestSession { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path() == "/QuickConnect/Enabled")
            return try approvalReply(request, 200, body)
        }
        defer { withExtendedLifetime(server) {} }
        #expect(try await approval(on: server).isEnabled() == isOn)
    }

    /// Jellyfin answers 404 for a code no device waits with, whether it was mistyped or ran out.
    @Test(arguments: [
        (404, "", QuickConnectApprovalError.wrongCode), (200, "false", .wrongCode),
        // A proxy's own page is no approval, although it comes with a 200.
        (200, "<html></html>", .serverProblem), (400, "", .serverProblem), (500, "", .serverProblem),
        (503, "", .serverProblem),
    ])
    func anApprovalThatFailsSaysWhy(status: Int, body: String, expected: QuickConnectApprovalError) async throws {
        let count = Mutex(0)
        let server = ServerTestSession { request in
            count.withLock { $0 += 1 }
            return try approvalReply(request, status, body)
        }
        defer { withExtendedLifetime(server) {} }
        await #expect(throws: expected) { try await approval(on: server).approve("123456") }
        // An approval is never sent twice, not even to a busy server.
        #expect(count.withLock { $0 } == 1)
    }

    @Test(arguments: [401, 403])
    func aRefusalMeansQuickConnectIsOffUnlessTheServerSaysItIsOn(status: Int) async throws {
        for (isOn, expected) in [(false, QuickConnectApprovalError.turnedOff), (true, .accountRefused)] {
            let server = ServerTestSession { request in
                request.url?.path() == "/QuickConnect/Enabled"
                    ? try approvalReply(request, 200, isOn ? "true" : "false") : try approvalReply(request, status, "")
            }
            defer { withExtendedLifetime(server) {} }
            await #expect(throws: expected) { try await approval(on: server).approve("123456") }
        }
    }

    /// The account manager finds out whether the sign-in itself is no good.
    @Test func aRefusedApprovalIsPassedOnToTheAccount() async throws {
        let refusals = Mutex(0)
        let server = ServerTestSession { request in
            request.url?.path() == "/QuickConnect/Enabled"
                ? try approvalReply(request, 200, "true") : try approvalReply(request, 401, "")
        }
        defer { withExtendedLifetime(server) {} }
        let watch = SignInWatch { refusals.withLock { $0 += 1 } }
        await #expect(throws: QuickConnectApprovalError.accountRefused) {
            try await approval(on: server, watch: watch).approve("123456")
        }
        #expect(refusals.withLock { $0 } == 1)
    }

    @Test(arguments: [
        (URLError.Code.notConnectedToInternet, QuickConnectApprovalError.unreachable), (.timedOut, .unreachable),
        (.cannotConnectToHost, .unreachable), (.serverCertificateUntrusted, .serverProblem),
    ])
    func aLostConnectionIsNotTheCodesFault(code: URLError.Code, expected: QuickConnectApprovalError) async throws {
        let server = ServerTestSession { _ in throw URLError(code) }
        defer { withExtendedLifetime(server) {} }
        await #expect(throws: expected) { try await approval(on: server).approve("123456") }
    }

    @Test func everyFailureHasItsOwnWords() {
        let errors: [QuickConnectApprovalError] = [
            .wrongCode, .turnedOff, .accountRefused, .unreachable, .serverProblem,
        ]
        #expect(Set(errors.map(\.localizedDescription)).count == errors.count)
        #expect(
            QuickConnectApprovalError.wrongCode.localizedDescription
                == "That code is wrong or has expired. Check it on the other device and try again.")
        #expect(
            QuickConnectApprovalError.turnedOff.localizedDescription == "Quick Connect is turned off on this server.")
    }

    @Test(
        arguments: [
            ("123456", "123456"), ("123 456", "123456"), ("123-456", "123456"), (" 12–34 56\n", "123456"),
            ("Your code is 012 345.", "012345"), ("1234567", "123456"), ("12a", "12"), ("", ""), ("code", ""),
            ("١٢٣٤٥٦", "123456"), ("１２３ ４５６", "123456"), ("½²", ""),
        ])
    func onlyACodesDigitsStay(typed: String, code: String) {
        #expect(QuickConnectCode.cleaned(typed) == code)
    }

    @Test func aCodeIsCompleteAtSixDigits() {
        #expect(!QuickConnectCode.isComplete(""))
        #expect(!QuickConnectCode.isComplete("12345"))
        #expect(QuickConnectCode.isComplete("000000"))
    }

    @Test(arguments: [
        ("12345", "123456", true), ("", "123456", true), ("123455", "123456", true), ("1234", "12345", false),
        ("123456", "12345", false),
        // A digit too many, and the spaces of a pasted code: the field is only tidied.
        ("1234567", "123456", false), ("123 456", "123456", false),
    ])
    func onlyTheLastDigitOfANewCodeCompletesIt(before: String, code: String, completes: Bool) {
        #expect(QuickConnectCode.isCompleted(by: code, after: before) == completes)
    }

    private func approval(on server: ServerTestSession, watch: SignInWatch? = nil) -> QuickConnectApproval {
        QuickConnectApproval(
            connection: JellyfinConnection(
                baseURL: server.address, authorization: "authorization", deviceId: "phone", userId: "listener",
                isAllstarr: false, signInWatch: watch),
            session: server.session)
    }
}

private func approvalReply(_ request: URLRequest, _ status: Int, _ body: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]))
    return (response, Data(body.utf8))
}
